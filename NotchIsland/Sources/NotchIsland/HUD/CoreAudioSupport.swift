import AudioToolbox
import CoreAudio
import Foundation
import Observation

// MARK: - Helper CoreAudio

enum CoreAudioHAL {
    static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func has(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        return AudioObjectHasProperty(object, &address)
    }

    static func isSettable(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(object, &address, &settable) == noErr && settable.boolValue
    }

    static func get<T>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, fallback: T) -> T {
        var address = address
        var value = fallback
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer)
        }
        return status == noErr ? value : fallback
    }

    @discardableResult
    static func set<T>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, value: T) -> Bool {
        var address = address
        var value = value
        let size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectSetPropertyData(object, &address, 0, nil, size, pointer)
        }
        return status == noErr
    }

    static func defaultDevice(input: Bool) -> AudioObjectID {
        get(
            AudioObjectID(kAudioObjectSystemObject),
            address(input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice),
            fallback: AudioObjectID(kAudioObjectUnknown)
        )
    }

    static func deviceName(_ device: AudioObjectID) -> String? {
        stringProperty(device, kAudioObjectPropertyName)
    }

    static func deviceUID(_ device: AudioObjectID) -> String? {
        stringProperty(device, kAudioDevicePropertyDeviceUID)
    }

    private static func stringProperty(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &uid) { pointer in
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, pointer)
        }
        guard status == noErr, let uid else { return nil }
        return uid.takeRetainedValue() as String
    }
}

/// Registrazione di un listener CoreAudio rimovibile.
@MainActor
final class AudioPropertyListener {
    private let object: AudioObjectID
    private var address: AudioObjectPropertyAddress
    private let block: AudioObjectPropertyListenerBlock

    init?(object: AudioObjectID, address: AudioObjectPropertyAddress, handler: @escaping @MainActor () -> Void) {
        guard CoreAudioHAL.has(object, address) else { return nil }
        self.object = object
        self.address = address
        self.block = { _, _ in
            MainActor.assumeIsolated { handler() }
        }
        var mutable = address
        guard AudioObjectAddPropertyListenerBlock(object, &mutable, DispatchQueue.main, block) == noErr else { return nil }
    }

    func remove() {
        AudioObjectRemovePropertyListenerBlock(object, &address, DispatchQueue.main, block)
    }
}

// MARK: - Uscita audio (volume / mute)

@MainActor
@Observable
final class AudioOutputController {
    struct State: Equatable, Sendable {
        var volume: Float
        var isMuted: Bool
    }

    private(set) var deviceID = AudioObjectID(kAudioObjectUnknown)
    private(set) var state = State(volume: 0, isMuted: false)
    private(set) var supportsVolume = false
    /// Nome del dispositivo di uscita (es. "AirPods Pro di …").
    private(set) var outputName = ""
    private(set) var outputTransport: UInt32 = 0

    /// Simbolo SF del dispositivo di uscita, come nell'indicatore di sistema.
    var outputSymbol: String {
        let name = outputName.lowercased()
        if name.contains("airpods max") { return "airpodsmax" }
        if name.contains("airpods pro") { return "airpodspro" }
        if name.contains("airpods") { return "airpods" }
        if name.contains("beats") { return "beats.headphones" }
        switch outputTransport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "headphones"
        case kAudioDeviceTransportTypeAirPlay: return "airplayaudio"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "tv"
        case kAudioDeviceTransportTypeBuiltIn: return name.contains("head") || name.contains("cuffie") ? "headphones" : "laptopcomputer"
        default: return "hifispeaker.fill"
        }
    }

    var isBluetoothOutput: Bool {
        outputTransport == kAudioDeviceTransportTypeBluetooth || outputTransport == kAudioDeviceTransportTypeBluetoothLE
    }

    /// Cambio di volume/mute da qualsiasi sorgente (tasti, Centro di Controllo, altre app).
    @ObservationIgnored var onChange: (@MainActor (State) -> Void)?
    /// Cambio del dispositivo di uscita predefinito (es. AirPods collegati).
    @ObservationIgnored var onDeviceChange: (@MainActor () -> Void)?

    @ObservationIgnored private var systemListener: AudioPropertyListener?
    @ObservationIgnored private var deviceListeners: [AudioPropertyListener] = []

    private var volumeAddress: AudioObjectPropertyAddress {
        CoreAudioHAL.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioObjectPropertyScopeOutput)
    }

    func start() {
        guard systemListener == nil else { return }
        systemListener = AudioPropertyListener(
            object: AudioObjectID(kAudioObjectSystemObject),
            address: CoreAudioHAL.address(kAudioHardwarePropertyDefaultOutputDevice)
        ) { [weak self] in
            self?.attachToDefaultDevice()
            self?.onDeviceChange?()
        }
        attachToDefaultDevice()
    }

    func stop() {
        systemListener?.remove()
        systemListener = nil
        deviceListeners.forEach { $0.remove() }
        deviceListeners.removeAll()
    }

    /// Passo nella griglia di macOS (1/16, oppure 1/64 con ⌥⇧). Alzare il volume toglie il muto.
    /// Restituisce `changed == false` quando si è già al limite: il chiamante mostra il rimbalzo.
    func adjust(by step: Float) -> (state: State, changed: Bool) {
        let current = readState()
        if step > 0, current.isMuted {
            setMuted(false)
        }
        let grid = abs(step)
        let snapped = (current.volume / grid).rounded() * grid
        let target = min(max(snapped + step, 0), 1)
        let changed = abs(target - current.volume) > 0.0001 || (step > 0 && current.isMuted)
        if abs(target - current.volume) > 0.0001 {
            setVolume(target)
        }
        if target <= 0, step < 0 {
            setMuted(true)
        }
        return (readState(), changed)
    }

    func toggleMute() {
        setMuted(!readState().isMuted)
    }

    func setVolume(_ volume: Float) {
        CoreAudioHAL.set(deviceID, volumeAddress, value: Float32(min(max(volume, 0), 1)))
    }

    func setMuted(_ muted: Bool) {
        let address = CoreAudioHAL.address(kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput)
        CoreAudioHAL.set(deviceID, address, value: UInt32(muted ? 1 : 0))
    }

    private func attachToDefaultDevice() {
        deviceListeners.forEach { $0.remove() }
        deviceListeners.removeAll()

        deviceID = CoreAudioHAL.defaultDevice(input: false)
        outputName = CoreAudioHAL.deviceName(deviceID) ?? ""
        outputTransport = CoreAudioHAL.get(deviceID, CoreAudioHAL.address(kAudioDevicePropertyTransportType), fallback: UInt32(0))
        supportsVolume = CoreAudioHAL.isSettable(deviceID, volumeAddress)

        let selectors: [(AudioObjectPropertySelector, AudioObjectPropertyElement)] = [
            (kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyVolumeScalar, 1),
            (kAudioDevicePropertyVolumeScalar, 2),
            (kAudioDevicePropertyMute, kAudioObjectPropertyElementMain)
        ]
        for (selector, element) in selectors {
            let address = CoreAudioHAL.address(selector, scope: kAudioObjectPropertyScopeOutput, element: element)
            if let listener = AudioPropertyListener(object: deviceID, address: address, handler: { [weak self] in
                self?.deviceStateDidChange()
            }) {
                deviceListeners.append(listener)
            }
        }
        state = readState()
    }

    private func deviceStateDidChange() {
        let next = readState()
        // Più canali notificano lo stesso cambio: notifica una sola volta per valore distinto.
        guard next != state else { return }
        state = next
        onChange?(next)
    }

    private func readState() -> State {
        let volume: Float32 = CoreAudioHAL.get(deviceID, volumeAddress, fallback: 0)
        let muted: UInt32 = CoreAudioHAL.get(
            deviceID,
            CoreAudioHAL.address(kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput),
            fallback: 0
        )
        return State(volume: volume, isMuted: muted != 0)
    }
}

// MARK: - Microfono in uso

@MainActor
@Observable
final class MicrophoneActivityMonitor {
    private(set) var isInUse = false
    @ObservationIgnored var onChange: (@MainActor (Bool) -> Void)?

    @ObservationIgnored private var systemListener: AudioPropertyListener?
    @ObservationIgnored private var deviceListener: AudioPropertyListener?
    @ObservationIgnored private var deviceID = AudioObjectID(kAudioObjectUnknown)

    func start() {
        guard systemListener == nil else { return }
        systemListener = AudioPropertyListener(
            object: AudioObjectID(kAudioObjectSystemObject),
            address: CoreAudioHAL.address(kAudioHardwarePropertyDefaultInputDevice)
        ) { [weak self] in
            self?.attach()
        }
        attach()
    }

    func stop() {
        systemListener?.remove()
        deviceListener?.remove()
        systemListener = nil
        deviceListener = nil
    }

    private func attach() {
        deviceListener?.remove()
        deviceID = CoreAudioHAL.defaultDevice(input: true)
        deviceListener = AudioPropertyListener(
            object: deviceID,
            address: CoreAudioHAL.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
        ) { [weak self] in
            self?.refresh()
        }
        isInUse = read()
    }

    private func refresh() {
        let running = read()
        guard running != isInUse else { return }
        isInUse = running
        onChange?(running)
    }

    private func read() -> Bool {
        let value: UInt32 = CoreAudioHAL.get(
            deviceID,
            CoreAudioHAL.address(kAudioDevicePropertyDeviceIsRunningSomewhere),
            fallback: 0
        )
        return value != 0
    }
}
