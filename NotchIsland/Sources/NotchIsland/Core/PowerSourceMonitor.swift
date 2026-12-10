import Foundation
import IOKit.ps
import Observation

/// Stato della batteria interna, aggiornato solo dalle notifiche IOKit Power Sources (nessun polling).
@MainActor
@Observable
final class PowerSourceMonitor {
    struct Snapshot: Equatable, Sendable {
        var hasBattery: Bool
        var level: Double
        var isCharging: Bool
        var isOnExternalPower: Bool
        var minutesToEmpty: Int?
        var minutesToFull: Int?

        static let unavailable = Snapshot(
            hasBattery: false,
            level: 1,
            isCharging: false,
            isOnExternalPower: true,
            minutesToEmpty: nil,
            minutesToFull: nil
        )
    }

    private(set) var snapshot: Snapshot = .unavailable

    /// Chiamato a ogni cambio reale di stato (livello, ricarica, alimentatore), con stato precedente e nuovo.
    @ObservationIgnored var onChange: (@MainActor (_ previous: Snapshot, _ current: Snapshot) -> Void)?

    @ObservationIgnored private var runLoopSource: CFRunLoopSource?

    func start() {
        guard runLoopSource == nil else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOPowerSourceCallbackType = { pointer in
            guard let pointer else { return }
            let monitor = Unmanaged<PowerSourceMonitor>.fromOpaque(pointer).takeUnretainedValue()
            MainActor.assumeIsolated {
                monitor.refresh(notifyTransitions: true)
            }
        }
        guard let source = IOPSNotificationCreateRunLoopSource(callback, context)?.takeRetainedValue() else {
            refresh(notifyTransitions: false)
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        runLoopSource = source
        refresh(notifyTransitions: false)
    }

    func stop() {
        guard let source = runLoopSource else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        runLoopSource = nil
    }

    private func refresh(notifyTransitions: Bool) {
        let next = Self.readSnapshot()
        let previous = snapshot
        guard next != previous else { return }
        snapshot = next
        if notifyTransitions {
            onChange?(previous, next)
        }
    }

    private static func readSnapshot() -> Snapshot {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return .unavailable }

        let providing = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        let onAC = providing == kIOPSACPowerValue

        for source in list {
            guard let unmanaged = IOPSGetPowerSourceDescription(info, source),
                  let description = unmanaged.takeUnretainedValue() as? [String: Any],
                  (description[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType
            else { continue }

            let current = description[kIOPSCurrentCapacityKey] as? Int ?? 0
            let maximum = max(description[kIOPSMaxCapacityKey] as? Int ?? 100, 1)
            let charging = description[kIOPSIsChargingKey] as? Bool ?? false
            let toEmpty = description[kIOPSTimeToEmptyKey] as? Int
            let toFull = description[kIOPSTimeToFullChargeKey] as? Int

            return Snapshot(
                hasBattery: true,
                level: min(max(Double(current) / Double(maximum), 0), 1),
                isCharging: charging,
                isOnExternalPower: onAC,
                minutesToEmpty: toEmpty.flatMap { $0 > 0 ? $0 : nil },
                minutesToFull: toFull.flatMap { $0 > 0 ? $0 : nil }
            )
        }
        return Snapshot(
            hasBattery: false,
            level: 1,
            isCharging: false,
            isOnExternalPower: onAC || list.isEmpty,
            minutesToEmpty: nil,
            minutesToFull: nil
        )
    }
}
