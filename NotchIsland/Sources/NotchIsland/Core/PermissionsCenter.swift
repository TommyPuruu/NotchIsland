import AppKit
import ApplicationServices
import Observation

/// Stato dei permessi TCC necessari ai motori HUD e Now Playing.
@MainActor
@Observable
final class PermissionsCenter {
    enum AutomationStatus: Equatable, Sendable {
        case granted
        case denied
        case notDetermined
        case appNotRunning
    }

    struct AutomationTarget: Identifiable, Sendable {
        let bundleID: String
        let name: String
        var id: String { bundleID }
    }

    static let automationTargets: [AutomationTarget] = [
        AutomationTarget(bundleID: "com.spotify.client", name: "Spotify"),
        AutomationTarget(bundleID: "com.apple.Music", name: "Musica"),
        AutomationTarget(bundleID: "com.apple.Safari", name: "Safari"),
        AutomationTarget(bundleID: "com.google.Chrome", name: "Google Chrome")
    ]

    private(set) var isAccessibilityTrusted = AXIsProcessTrusted()
    private(set) var automation: [String: AutomationStatus] = [:]

    /// Impostato dal coordinatore HUD: avvia la richiesta di consenso Bluetooth non bloccante.
    @ObservationIgnored var onRequestBluetooth: (@MainActor () -> Void)?

    @ObservationIgnored private var token: NSObjectProtocol?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    func start() {
        guard token == nil else { return }
        // macOS pubblica questa notifica quando cambia la lista Accessibilità; il valore di
        // AXIsProcessTrusted() si aggiorna qualche istante dopo, da qui il breve ritardo una tantum.
        token = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.accessibility.api"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleAccessibilityRefresh()
            }
        }
    }

    func stop() {
        if let token {
            DistributedNotificationCenter.default().removeObserver(token)
        }
        token = nil
        refreshTask?.cancel()
    }

    func refreshAccessibility() {
        let trusted = AXIsProcessTrusted()
        if trusted != isAccessibilityTrusted {
            isAccessibilityTrusted = trusted
        }
    }

    /// Mostra il prompt di sistema (solo la prima volta) e aggiunge l'app alla lista Accessibilità.
    func requestAccessibility() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        isAccessibilityTrusted = AXIsProcessTrustedWithOptions(options)
    }

    func openAccessibilitySettings() {
        openPrivacyPane("Privacy_Accessibility")
    }

    func openAutomationSettings() {
        openPrivacyPane("Privacy_Automation")
    }

    func openBluetoothSettings() {
        openPrivacyPane("Privacy_Bluetooth")
    }

    /// Verifica (e opzionalmente chiede) il permesso di inviare Apple Events a un'app.
    /// `AEDeterminePermissionToAutomateTarget` può bloccare in attesa dell'utente: gira fuori dal main thread.
    func checkAutomation(for bundleID: String, askIfNeeded: Bool) async {
        let isRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        guard isRunning else {
            automation[bundleID] = .appNotRunning
            return
        }
        let status = await Self.determineAutomationPermission(bundleID: bundleID, askIfNeeded: askIfNeeded)

        switch Int(status) {
        case Int(noErr): automation[bundleID] = .granted
        case Int(errAEEventNotPermitted): automation[bundleID] = .denied
        case Int(procNotFound): automation[bundleID] = .appNotRunning
        default: automation[bundleID] = .notDetermined
        }
    }

    /// La chiamata può bloccare a lungo (attesa del consenso): gira su una coda dedicata e non sul
    /// pool cooperativo di Swift Concurrency, che ha un thread per core.
    nonisolated private static let automationQueue = DispatchQueue(label: "app.notchisland.automation-check", qos: .utility)

    nonisolated private static func determineAutomationPermission(bundleID: String, askIfNeeded: Bool) async -> OSStatus {
        await withCheckedContinuation { continuation in
            automationQueue.async {
                let descriptor = NSAppleEventDescriptor(bundleIdentifier: bundleID)
                guard let address = descriptor.aeDesc else {
                    continuation.resume(returning: OSStatus(procNotFound))
                    return
                }
                continuation.resume(returning: AEDeterminePermissionToAutomateTarget(address, typeWildCard, typeWildCard, askIfNeeded))
            }
        }
    }

    private func scheduleAccessibilityRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.refreshAccessibility()
        }
    }

    private func openPrivacyPane(_ anchor: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else { return }
        NSWorkspace.shared.open(url)
    }
}
