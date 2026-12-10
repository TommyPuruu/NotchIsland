import AppKit
import CoreGraphics
import Darwin

/// Luminosità del display integrato tramite DisplayServices (framework privato usato dall'OSD di sistema).
/// Se il simbolo non è disponibile i tasti vengono lasciati passare al sistema.
@MainActor
final class DisplayBrightnessController {
    private typealias GetBrightness = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightness = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private let getBrightness: GetBrightness?
    private let setBrightness: SetBrightness?

    init() {
        let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
        getBrightness = handle.flatMap { dlsym($0, "DisplayServicesGetBrightness") }
            .map { unsafeBitCast($0, to: GetBrightness.self) }
        setBrightness = handle.flatMap { dlsym($0, "DisplayServicesSetBrightness") }
            .map { unsafeBitCast($0, to: SetBrightness.self) }
    }

    var isAvailable: Bool { getBrightness != nil && setBrightness != nil && targetDisplay() != nil }

    /// Display integrato (gli esterni richiedono DDC/CI, non supportato da DisplayServices).
    func targetDisplay() -> CGDirectDisplayID? {
        NSScreen.screens.first(where: \.isBuiltIn)?.displayID
    }

    func level() -> Float? {
        guard let getBrightness, let display = targetDisplay() else { return nil }
        var value: Float = 0
        return getBrightness(display, &value) == 0 ? value : nil
    }

    func setLevel(_ value: Float) {
        guard let setBrightness, let display = targetDisplay() else { return }
        _ = setBrightness(display, min(max(value, 0), 1))
    }

    /// Restituisce `nil` se la luminosità non è controllabile (il tasto va lasciato al sistema).
    /// Il valore restituito è quello impostato: rileggerlo subito darebbe ancora il vecchio livello,
    /// perché il sistema applica la luminosità in modo asincrono.
    func adjust(by step: Float) -> (level: Float, changed: Bool)? {
        guard let setBrightness, let display = targetDisplay(), let current = level() else { return nil }
        let grid = abs(step)
        let target = min(max((current / grid).rounded() * grid + step, 0), 1)
        let changed = abs(target - current) > 0.0001
        if changed {
            _ = setBrightness(display, target)
        }
        return (changed ? target : current, changed)
    }

    // MARK: Notifiche di cambio

    private typealias RegisterForChanges = @convention(c) (CGDirectDisplayID, UnsafeRawPointer?, CFNotificationCallback) -> Int32
    private typealias UnregisterForChanges = @convention(c) (CGDirectDisplayID, UnsafeRawPointer?) -> Int32

    /// Chiamato a ogni cambio di luminosità del display integrato, qualunque sia l'origine (tasti,
    /// Centro di Controllo, altre app). Sui Mac in cui i tasti luminosità non passano dagli eventi
    /// di sistema è l'unico modo per sapere che la luminosità è cambiata.
    var onChange: (@MainActor (Float) -> Void)?
    private var observedDisplay: CGDirectDisplayID?

    func startObservingChanges() {
        guard observedDisplay == nil, let display = targetDisplay() else { return }
        let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
        guard let symbol = handle.flatMap({ dlsym($0, "DisplayServicesRegisterForBrightnessChangeNotifications") }) else { return }
        let register = unsafeBitCast(symbol, to: RegisterForChanges.self)
        let observer = UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque())
        if register(display, observer, Self.changeCallback) == 0 {
            observedDisplay = display
        }
    }

    func stopObservingChanges() {
        guard let display = observedDisplay else { return }
        observedDisplay = nil
        let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
        if let symbol = handle.flatMap({ dlsym($0, "DisplayServicesUnregisterForBrightnessChangeNotifications") }) {
            let unregister = unsafeBitCast(symbol, to: UnregisterForChanges.self)
            _ = unregister(display, UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque()))
        }
    }

    /// La callback può arrivare su qualsiasi thread: si legge il valore e si salta sul main thread.
    private static let changeCallback: CFNotificationCallback = { _, observer, _, _, userInfo in
        guard let observer,
              let info = userInfo as NSDictionary?,
              let value = (info["value"] as? NSNumber)?.floatValue
        else { return }
        let address = UInt(bitPattern: observer)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let pointer = UnsafeRawPointer(bitPattern: address) else { return }
                let controller = Unmanaged<DisplayBrightnessController>.fromOpaque(pointer).takeUnretainedValue()
                controller.onChange?(value)
            }
        }
    }
}

/// Retroilluminazione tastiera tramite `KeyboardBrightnessClient` (CoreBrightness).
@MainActor
final class KeyboardBacklightController {
    private typealias GetLevel = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias SetLevel = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool

    private let client: NSObject?
    private let keyboardID: UInt64
    private var levelBeforeToggle: Float = 0.5

    private let getSelector = NSSelectorFromString("brightnessForKeyboard:")
    private let setSelector = NSSelectorFromString("setBrightness:forKeyboard:")

    init() {
        _ = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY)
        guard let type = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else {
            client = nil
            keyboardID = 0
            return
        }
        let instance = type.init()
        let idsSelector = NSSelectorFromString("copyKeyboardBacklightIDs")
        if instance.responds(to: idsSelector),
           let ids = instance.perform(idsSelector)?.takeRetainedValue() as? [NSNumber],
           let first = ids.first {
            keyboardID = first.uint64Value
        } else {
            keyboardID = 1
        }
        client = instance
    }

    var isAvailable: Bool {
        guard let client else { return false }
        return client.responds(to: getSelector) && client.responds(to: setSelector)
    }

    func level() -> Float? {
        guard isAvailable, let client else { return nil }
        let function = unsafeBitCast(client.method(for: getSelector), to: GetLevel.self)
        return function(client, getSelector, keyboardID)
    }

    @discardableResult
    func setLevel(_ value: Float) -> Bool {
        guard isAvailable, let client else { return false }
        let function = unsafeBitCast(client.method(for: setSelector), to: SetLevel.self)
        return function(client, setSelector, min(max(value, 0), 1), keyboardID)
    }

    func adjust(by step: Float) -> (level: Float, changed: Bool)? {
        guard let current = level() else { return nil }
        let grid = abs(step)
        let target = min(max((current / grid).rounded() * grid + step, 0), 1)
        let changed = abs(target - current) > 0.0001
        if changed {
            setLevel(target)
        }
        return (target, changed)
    }

    func toggle() -> Float? {
        guard let current = level() else { return nil }
        if current > 0 {
            levelBeforeToggle = current
            setLevel(0)
            return 0
        }
        setLevel(levelBeforeToggle)
        return levelBeforeToggle
    }
}
