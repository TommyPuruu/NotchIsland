import Foundation
import Observation

/// La batteria non è mai fissa nell'isola: compare come animazione temporanea (3,5 s) solo per
/// Risparmio energetico on/off, collegamento/scollegamento dell'alimentatore e discesa sotto soglia.
/// Tutto event-driven: `NSProcessInfoPowerStateDidChange` e `IOPSNotificationCreateRunLoopSource`.
@MainActor
final class BatteryAlertController {
    private let model: NotchViewModel
    private let preferences: NotchPreferences
    private let power: PowerSourceMonitor
    private let system: SystemActivityMonitor
    private var isRunning = false
    private var lastLowPowerMode: Bool
    /// Evita avvisi ripetuti finché il livello non risale sopra soglia (o si collega l'alimentatore).
    private var hasAlertedLowLevel = false


    init(model: NotchViewModel, preferences: NotchPreferences, power: PowerSourceMonitor, system: SystemActivityMonitor) {
        self.model = model
        self.preferences = preferences
        self.power = power
        self.system = system
        lastLowPowerMode = system.isLowPowerModeEnabled
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        power.onChange = { [weak self] previous, current in
            self?.powerSourceChanged(from: previous, to: current)
        }
        observeLowPowerMode()
    }

    func stop() {
        isRunning = false
        power.onChange = nil
    }

    private func observeLowPowerMode() {
        guard isRunning else { return }
        withObservationTracking {
            _ = system.isLowPowerModeEnabled
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.lowPowerModeChanged()
                self.observeLowPowerMode()
            }
        }
    }

    private func lowPowerModeChanged() {
        let enabled = system.isLowPowerModeEnabled
        guard enabled != lastLowPowerMode else { return }
        lastLowPowerMode = enabled
        guard preferences.batteryAlertLowPowerMode else { return }
        show(enabled ? .lowPowerModeOn : .lowPowerModeOff)
    }

    private func powerSourceChanged(from previous: PowerSourceMonitor.Snapshot, to current: PowerSourceMonitor.Snapshot) {
        guard current.hasBattery else { return }

        if current.isOnExternalPower != previous.isOnExternalPower {
            if current.isOnExternalPower { hasAlertedLowLevel = false }
            if preferences.batteryAlertPowerSource {
                show(current.isOnExternalPower ? .pluggedIn : .unplugged)
            }
            return
        }

        let threshold = preferences.batteryLowThreshold / 100
        if current.level >= threshold {
            hasAlertedLowLevel = false
        } else if previous.level >= threshold, !current.isOnExternalPower, !hasAlertedLowLevel {
            hasAlertedLowLevel = true
            guard preferences.batteryAlertLowLevel else { return }
            show(.lowLevel)
            if preferences.batteryAlertSendsNotification {
                UserAlerts.shared.post(
                    title: "Batteria scarica",
                    body: "Livello al \(Int((current.level * 100).rounded()))%. Collega l'alimentatore.",
                    sound: false
                )
            }
        }
    }

    private func show(_ event: BatteryEvent) {
        guard preferences.batteryAlertsEnabled else { return }
        let duration = Duration.milliseconds(Int(preferences.batteryAlertDuration * 1000))
        model.showHUD(kind: .battery(event), level: power.snapshot.level, duration: duration)
    }
}
