import CoreBluetooth
import CoreMediaIO
import Foundation
import IOBluetooth
import Observation

// MARK: - Fotocamera in uso (CoreMediaIO)

@MainActor
@Observable
final class CameraActivityMonitor {
    private(set) var isInUse = false
    @ObservationIgnored var onChange: (@MainActor (Bool) -> Void)?

    private struct Registration {
        let object: CMIOObjectID
        var address: CMIOObjectPropertyAddress
        let block: CMIOObjectPropertyListenerBlock
    }

    @ObservationIgnored private var registrations: [Registration] = []

    private static let systemObject = CMIOObjectID(kCMIOObjectSystemObject)

    private static func address(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(selector),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
    }

    func start() {
        guard registrations.isEmpty else { return }
        rebuild()
    }

    func stop() {
        for registration in registrations {
            var address = registration.address
            CMIOObjectRemovePropertyListenerBlock(registration.object, &address, DispatchQueue.main, registration.block)
        }
        registrations.removeAll()
    }

    private func rebuild() {
        stop()
        // Lista dispositivi: si ricostruisce quando una webcam viene collegata o scollegata.
        listen(object: Self.systemObject, selector: Int(kCMIOHardwarePropertyDevices)) { [weak self] in
            self?.rebuild()
        }
        for device in devices() {
            listen(object: device, selector: Int(kCMIODevicePropertyDeviceIsRunningSomewhere)) { [weak self] in
                self?.refresh()
            }
        }
        isInUse = devices().contains(where: isRunning)
    }

    private func listen(object: CMIOObjectID, selector: Int, handler: @escaping @MainActor () -> Void) {
        var address = Self.address(selector)
        let block: CMIOObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { handler() }
        }
        if CMIOObjectAddPropertyListenerBlock(object, &address, DispatchQueue.main, block) == noErr {
            registrations.append(Registration(object: object, address: address, block: block))
        }
    }

    private func refresh() {
        let running = devices().contains(where: isRunning)
        guard running != isInUse else { return }
        isInUse = running
        onChange?(running)
    }

    private func devices() -> [CMIOObjectID] {
        var address = Self.address(Int(kCMIOHardwarePropertyDevices))
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(Self.systemObject, &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<CMIOObjectID>.size
        var ids = [CMIOObjectID](repeating: 0, count: count)
        var used: UInt32 = 0
        let status = ids.withUnsafeMutableBufferPointer { buffer in
            CMIOObjectGetPropertyData(Self.systemObject, &address, 0, nil, size, &used, buffer.baseAddress)
        }
        return status == noErr ? ids : []
    }

    private func isRunning(_ device: CMIOObjectID) -> Bool {
        var address = Self.address(Int(kCMIODevicePropertyDeviceIsRunningSomewhere))
        var value: UInt32 = 0
        var used: UInt32 = 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        guard CMIOObjectGetPropertyData(device, &address, 0, nil, size, &used, &value) == noErr else { return false }
        return value != 0
    }
}

// MARK: - Batteria accessori Bluetooth

/// Alla connessione di un dispositivo legge la batteria esposta da IOBluetooth (AirPods, Beats,
/// accessori Apple). Event-driven: nessuna scansione periodica.
///
/// IOBluetooth blocca il thread chiamante finché l'utente non risponde al consenso Bluetooth:
/// la registrazione avviene solo con permesso già concesso, la richiesta passa da CoreBluetooth
/// (asincrona, non blocca il main thread).
@MainActor
final class BluetoothBatteryMonitor: NSObject, CBCentralManagerDelegate {
    var onBatteryReport: (@MainActor (_ deviceName: String, _ level: Double) -> Void)?

    private var connectNotification: IOBluetoothUserNotification?
    private var pendingReads: [String: Task<Void, Never>] = [:]
    private var authorizationManager: CBCentralManager?
    private var isStarted = false

    static var isAuthorized: Bool { CBManager.authorization == .allowedAlways }

    func start() {
        isStarted = true
        registerIfAuthorized()
    }

    /// Mostra il prompt di sistema senza bloccare; alla risposta positiva avvia il monitoraggio.
    func requestAuthorization() {
        guard CBManager.authorization == .notDetermined, authorizationManager == nil else {
            registerIfAuthorized()
            return
        }
        authorizationManager = CBCentralManager(delegate: self, queue: nil, options: [
            CBCentralManagerOptionShowPowerAlertKey: false
        ])
    }

    func stop() {
        isStarted = false
        connectNotification?.unregister()
        connectNotification = nil
        pendingReads.values.forEach { $0.cancel() }
        pendingReads.removeAll()
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            self.authorizationManager = nil
            self.registerIfAuthorized()
        }
    }

    private func registerIfAuthorized() {
        guard isStarted, Self.isAuthorized, connectNotification == nil else { return }
        connectNotification = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(deviceConnected(_:device:))
        )
    }

    /// IOBluetooth consegna la notifica da una coda di CoreBluetooth, non dal main thread: il metodo
    /// è `nonisolated`, copia solo l'indirizzo (`Sendable`) e salta sul main actor.
    @objc nonisolated private func deviceConnected(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        guard let address = device.addressString else { return }
        Task { @MainActor [weak self] in
            self?.scheduleBatteryRead(address: address)
        }
    }

    private func scheduleBatteryRead(address: String) {
        pendingReads[address]?.cancel()
        // I livelli di batteria arrivano qualche istante dopo la connessione: una sola lettura ritardata.
        pendingReads[address] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled, let self else { return }
            self.pendingReads[address] = nil
            guard let device = IOBluetoothDevice(addressString: address),
                  let level = Self.batteryLevel(of: device)
            else { return }
            self.onBatteryReport?(device.name ?? "Accessorio Bluetooth", level)
        }
    }

    private static func batteryLevel(of device: IOBluetoothDevice) -> Double? {
        func percent(_ key: String) -> Int? {
            guard device.responds(to: NSSelectorFromString(key)),
                  let number = device.value(forKey: key) as? NSNumber,
                  number.intValue > 0
            else { return nil }
            return number.intValue
        }
        if let combined = percent("batteryPercentCombined") ?? percent("batteryPercentSingle") {
            return Double(combined) / 100
        }
        let buds = [percent("batteryPercentLeft"), percent("batteryPercentRight")].compactMap { $0 }
        return buds.min().map { Double($0) / 100 }
    }
}
