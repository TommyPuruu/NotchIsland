import AppKit
import Observation

/// Stato energetico e di sessione del sistema, interamente event-driven (nessun polling).
///
/// - Risparmio energetico → effetti ridotti, niente waveform, animazioni più brevi.
/// - Schermi in stop → rendering sospeso, pannelli nascosti, monitor del puntatore rimossi.
/// - Sessione bloccata → nessun effetto hover (la Fase 4 aggiunge l'overlay Lock Screen).
@MainActor
@Observable
final class SystemActivityMonitor {
    private(set) var isLowPowerModeEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled
    private(set) var areScreensAsleep = false
    private(set) var isSessionLocked = false
    private(set) var prefersReducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    @ObservationIgnored private var tokens: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    /// Schermi spenti o sessione bloccata: nessun lavoro di rendering (0 fps / 0% GPU), pannelli nascosti.
    var isRenderingSuspended: Bool { areScreensAsleep || isSessionLocked }

    /// Effetti costosi (blur progressivo, glow sfocati, rimbalzi) disattivati.
    var prefersReducedEffects: Bool { isLowPowerModeEnabled || prefersReducedMotion }

    /// Frame rate delle micro-animazioni non critiche (waveform, marquee): mai ProMotion a 120 fps.
    var microAnimationFrameRate: Double { isLowPowerModeEnabled ? 24 : 30 }

    func start() {
        guard tokens.isEmpty else { return }
        let local = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()

        observe(local, .NSProcessInfoPowerStateDidChange) {
            $0.isLowPowerModeEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.areScreensAsleep = true }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.areScreensAsleep = false }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.isSessionLocked = true }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.isSessionLocked = false }
        observe(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.isSessionLocked = true }
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.isSessionLocked = false }
        observe(workspace, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification) {
            $0.prefersReducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }
    }

    func stop() {
        for entry in tokens {
            entry.center.removeObserver(entry.token)
        }
        tokens.removeAll()
    }

    private func observe(
        _ center: NotificationCenter,
        _ name: Notification.Name,
        update: @escaping @MainActor @Sendable (SystemActivityMonitor) -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                update(self)
            }
        }
        tokens.append((center, token))
    }
}
