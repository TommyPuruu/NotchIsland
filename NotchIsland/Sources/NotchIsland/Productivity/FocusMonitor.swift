import AppKit
import Darwin
import Observation
import SwiftUI

struct FocusModeInfo: Equatable, Sendable {
    let identifier: String
    let name: String
    let symbol: String
    let tint: Color
}

/// Modalità Full Immersion attiva. macOS non espone un'API pubblica con nome e icona del Focus:
/// si leggono i file di stato di `~/Library/DoNotDisturb/DB` (richiedono Accesso completo al disco)
/// e se ne osserva la cartella con un `DispatchSource` (nessun polling).
@MainActor
@Observable
final class FocusMonitor {
    static let activityID = "focus.current"

    private(set) var current: FocusModeInfo?
    /// `false` se mancano i permessi per leggere lo stato (Accesso completo al disco).
    private(set) var isReadable = true

    @ObservationIgnored private let model: NotchViewModel
    @ObservationIgnored private let preferences: NotchPreferences
    @ObservationIgnored private var source: DispatchSourceFileSystemObject?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?

    private static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/DoNotDisturb/DB", isDirectory: true)

    init(model: NotchViewModel, preferences: NotchPreferences) {
        self.model = model
        self.preferences = preferences
    }

    func start() {
        guard source == nil else { return }
        let descriptor = open(Self.directory.path, O_EVTONLY)
        if descriptor >= 0 {
            let watcher = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor,
                eventMask: [.write, .extend, .rename, .link],
                queue: .main
            )
            watcher.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.scheduleReload() }
            }
            watcher.setCancelHandler {
                close(descriptor)
            }
            watcher.resume()
            source = watcher
        }
        reload()
    }

    func stop() {
        source?.cancel()
        source = nil
        reloadTask?.cancel()
    }

    func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    /// I file vengono riscritti a raffiche: un breve raggruppamento evita letture multiple.
    private func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            self?.reload()
        }
    }

    func reload() {
        let assertions = Self.directory.appendingPathComponent("Assertions.json")
        let configurations = Self.directory.appendingPathComponent("ModeConfigurations.json")
        guard let assertionData = try? Data(contentsOf: assertions) else {
            isReadable = FileManager.default.isReadableFile(atPath: assertions.path)
                || !FileManager.default.fileExists(atPath: Self.directory.path)
            current = nil
            publish()
            return
        }
        isReadable = true
        let modeID = Self.activeModeIdentifier(in: assertionData)
        current = modeID.map { id in
            Self.describe(id, configurations: try? Data(contentsOf: configurations))
        }
        publish()
    }

    private func publish() {
        guard preferences.focusIndicatorEnabled, let current else {
            model.removeActivity(id: Self.activityID)
            return
        }
        model.upsert(LiveActivity(
            id: Self.activityID,
            kind: .focus,
            symbol: current.symbol,
            tint: current.tint,
            accessory: .none,
            priority: 8
        ))
    }

    // MARK: Parsing

    private static func activeModeIdentifier(in data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["data"] as? [[String: Any]]
        else { return nil }
        for entry in entries {
            guard let records = entry["storeAssertionRecords"] as? [[String: Any]] else { continue }
            for record in records {
                if let details = record["assertionDetails"] as? [String: Any],
                   let identifier = details["assertionDetailsModeIdentifier"] as? String {
                    return identifier
                }
            }
        }
        return nil
    }

    private static func describe(_ identifier: String, configurations: Data?) -> FocusModeInfo {
        var name = identifier.contains("default") ? "Non disturbare" : "Full Immersion"
        var symbol = identifier.contains("default") ? "moon.fill" : "circle.circle.fill"
        var tintName = "systemIndigoColor"

        if let configurations,
           let root = try? JSONSerialization.jsonObject(with: configurations) as? [String: Any],
           let entries = root["data"] as? [[String: Any]] {
            for entry in entries {
                guard let modes = entry["modeConfigurations"] as? [String: Any],
                      let configuration = modes[identifier] as? [String: Any],
                      let mode = configuration["mode"] as? [String: Any]
                else { continue }
                name = mode["name"] as? String ?? name
                symbol = mode["symbolImageName"] as? String ?? symbol
                tintName = mode["tintColorName"] as? String ?? tintName
            }
        }
        if NSImage(systemSymbolName: symbol, accessibilityDescription: nil) == nil {
            symbol = "moon.fill"
        }
        return FocusModeInfo(identifier: identifier, name: name, symbol: symbol, tint: color(named: tintName))
    }

    private static func color(named name: String) -> Color {
        switch name {
        case "systemBlueColor": .blue
        case "systemRedColor": .red
        case "systemOrangeColor": .orange
        case "systemYellowColor": .yellow
        case "systemGreenColor": .green
        case "systemMintColor": .mint
        case "systemTealColor": .teal
        case "systemCyanColor": .cyan
        case "systemPurpleColor": .purple
        case "systemPinkColor": .pink
        case "systemBrownColor": .brown
        case "systemGrayColor": .gray
        default: .indigo
        }
    }
}
