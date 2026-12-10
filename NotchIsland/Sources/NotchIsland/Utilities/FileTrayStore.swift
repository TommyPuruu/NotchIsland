import AppKit
import Observation
import SwiftUI

/// Area di parcheggio temporanea: i file restano dove sono (si memorizzano i riferimenti), così
/// possono essere trascinati tra spazi e app senza duplicarli.
@MainActor
@Observable
final class FileTrayStore {
    static let moduleID = "utility.tray"
    static let activityID = "utility.tray"
    static let jobActivityID = "utility.converter"
    private static let storageKey = "notch.trayItems"

    struct Item: Identifiable, Equatable {
        let id: UUID
        let url: URL
        let addedAt: Date

        var name: String { url.lastPathComponent }
    }

    struct Job: Identifiable, Equatable {
        enum State: Equatable {
            case running
            case finished
            case failed(String)
        }

        let id: UUID
        let title: String
        var progress: Double?
        var state: State
    }

    private(set) var items: [Item] = []
    private(set) var selection: Set<UUID> = []
    private(set) var jobs: [Job] = []

    @ObservationIgnored private let model: NotchViewModel
    @ObservationIgnored private let preferences: NotchPreferences
    @ObservationIgnored private var jobCleanup: [UUID: Task<Void, Never>] = [:]

    init(model: NotchViewModel, preferences: NotchPreferences) {
        self.model = model
        self.preferences = preferences
        restore()
    }

    // MARK: Elementi

    /// Elementi su cui agiscono le azioni: la selezione, oppure tutto se non c'è selezione.
    var targetItems: [Item] {
        selection.isEmpty ? items : items.filter { selection.contains($0.id) }
    }

    var targetPDFs: [URL] { targetItems.map(\.url).filter(FormatConverter.isPDF) }

    func add(_ urls: [URL]) {
        let existing = Set(items.map { $0.url.standardizedFileURL })
        let fresh = urls
            .map(\.standardizedFileURL)
            .filter { !existing.contains($0) && FileManager.default.fileExists(atPath: $0.path) }
            .map { Item(id: UUID(), url: $0, addedAt: .now) }
        guard !fresh.isEmpty else { return }
        items.append(contentsOf: fresh)
        persist()
        publish()
    }

    func toggleSelection(_ id: UUID) {
        if selection.contains(id) {
            selection.remove(id)
        } else {
            selection.insert(id)
        }
    }

    func clearSelection() {
        selection.removeAll()
    }

    func remove(_ ids: Set<UUID>) {
        items.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        persist()
        publish()
    }

    func removeTargets() {
        remove(Set(targetItems.map(\.id)))
    }

    func clear() {
        items.removeAll()
        selection.removeAll()
        persist()
        publish()
    }

    func open(_ item: Item) {
        NSWorkspace.shared.open(item.url)
    }

    func revealInFinder(_ items: [Item]) {
        NSWorkspace.shared.activateFileViewerSelecting(items.map(\.url))
    }

    // MARK: Condivisione

    func sendViaAirDrop() {
        let urls = targetItems.map(\.url)
        guard !urls.isEmpty, let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) else {
            return
        }
        service.perform(withItems: urls)
    }

    // MARK: Zip

    func compressTargets() {
        let urls = targetItems.map(\.url)
        guard !urls.isEmpty else { return }
        let destination = preferences.converterDestinationURL
        runJob(title: urls.count == 1 ? "Comprimo \(urls[0].lastPathComponent)" : "Comprimo \(urls.count) elementi") { _ in
            try await Self.zip(urls, destination: destination)
        }
    }

    /// `/usr/bin/zip` su una cartella di appoggio con link simbolici: archivia file da cartelle diverse
    /// mantenendo nomi semplici nell'archivio (zip segue i link e salva i file reali).
    nonisolated private static func zip(_ urls: [URL], destination: URL?) async throws -> URL {
        let fileManager = FileManager.default
        let staging = fileManager.temporaryDirectory.appendingPathComponent("NotchIsland-zip-\(UUID().uuidString)")
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: staging) }

        var names = Set<String>()
        for url in urls {
            var name = url.lastPathComponent
            var counter = 2
            while names.contains(name) {
                name = "\(url.deletingPathExtension().lastPathComponent) \(counter).\(url.pathExtension)"
                counter += 1
            }
            names.insert(name)
            try fileManager.createSymbolicLink(at: staging.appendingPathComponent(name), withDestinationURL: url)
        }

        let baseName = urls.count == 1 ? urls[0].deletingPathExtension().lastPathComponent : "Archivio"
        let output = FormatConverter.uniqueURL(
            in: FormatConverter.outputFolder(for: urls[0], preferred: destination),
            name: baseName,
            ext: "zip"
        )

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = staging
        process.arguments = ["-r", "-q", output.path] + names.sorted()
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ConversionError.exportFailed("zip (codice \(process.terminationStatus))")
        }
        return output
    }

    // MARK: Conversione

    func convert(_ item: Item, to target: ConversionTarget) {
        let destination = preferences.converterDestinationURL
        let source = item.url
        runJob(title: "\(item.name) → \(target.title)") { progress in
            try await FormatConverter.convert(source, to: target, destination: destination, progress: progress)
        }
    }

    func mergeTargetPDFs() {
        let pdfs = targetPDFs
        guard pdfs.count >= 2 else { return }
        let destination = preferences.converterDestinationURL
        runJob(title: "Unisco \(pdfs.count) PDF") { _ in
            try await FormatConverter.mergePDFs(pdfs, destination: destination)
        }
    }

    private func runJob(
        title: String,
        work: @escaping @Sendable (@escaping @Sendable (Double) -> Void) async throws -> URL
    ) {
        let id = UUID()
        jobs.append(Job(id: id, title: title, progress: nil, state: .running))
        publish()

        let reporter: @Sendable (Double) -> Void = { [weak self] value in
            Task { @MainActor in
                self?.updateJob(id) { $0.progress = value }
            }
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let output = try await work(reporter)
                await self?.jobFinished(id, output: output, title: title)
            } catch {
                await self?.jobFailed(id, message: error.localizedDescription)
            }
        }
    }

    private func jobFinished(_ id: UUID, output: URL, title: String) {
        updateJob(id) {
            $0.state = .finished
            $0.progress = 1
        }
        add([output])
        UserAlerts.shared.post(title: "Completato", body: output.lastPathComponent, sound: false)
        scheduleJobRemoval(id, after: .seconds(3))
    }

    private func jobFailed(_ id: UUID, message: String) {
        updateJob(id) { $0.state = .failed(message) }
        scheduleJobRemoval(id, after: .seconds(6))
    }

    private func updateJob(_ id: UUID, _ change: (inout Job) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[index])
        publish()
    }

    private func scheduleJobRemoval(_ id: UUID, after delay: Duration) {
        jobCleanup[id]?.cancel()
        jobCleanup[id] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.jobs.removeAll { $0.id == id }
            self.jobCleanup[id] = nil
            self.publish()
        }
    }

    // MARK: Live Activities e persistenza

    private func publish() {
        if let running = jobs.first(where: { $0.state == .running }) {
            model.upsert(LiveActivity(
                id: Self.jobActivityID,
                kind: .transfer,
                symbol: "arrow.triangle.2.circlepath",
                tint: .cyan,
                accessory: running.progress.map { .progress($0) } ?? .symbol("ellipsis"),
                priority: 40
            ))
        } else if jobs.contains(where: { if case .failed = $0.state { true } else { false } }) {
            model.upsert(LiveActivity(
                id: Self.jobActivityID,
                kind: .transfer,
                symbol: "exclamationmark.triangle.fill",
                tint: .red,
                accessory: .text("Errore"),
                priority: 40
            ))
        } else if jobs.contains(where: { $0.state == .finished }) {
            model.upsert(LiveActivity(
                id: Self.jobActivityID,
                kind: .transfer,
                symbol: "checkmark.circle.fill",
                tint: .green,
                accessory: .text("Fatto"),
                priority: 40
            ))
        } else {
            model.removeActivity(id: Self.jobActivityID)
        }

        if items.isEmpty {
            model.removeActivity(id: Self.activityID)
        } else {
            model.upsert(LiveActivity(
                id: Self.activityID,
                kind: .transfer,
                symbol: "tray.full.fill",
                tint: .cyan,
                accessory: .text("\(items.count)"),
                priority: 1
            ))
        }
    }

    private func persist() {
        let defaults = UserDefaults.standard
        if preferences.trayPersistsItems {
            defaults.set(items.map(\.url.path), forKey: Self.storageKey)
        } else {
            defaults.removeObject(forKey: Self.storageKey)
        }
    }

    private func restore() {
        guard preferences.trayPersistsItems,
              let paths = UserDefaults.standard.stringArray(forKey: Self.storageKey)
        else { return }
        items = paths
            .filter { FileManager.default.fileExists(atPath: $0) }
            .map { Item(id: UUID(), url: URL(fileURLWithPath: $0), addedAt: .now) }
        publish()
    }
}
