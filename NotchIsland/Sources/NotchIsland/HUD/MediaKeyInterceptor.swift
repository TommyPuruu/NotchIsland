import AppKit
import CoreGraphics

enum MediaKey: Sendable, Equatable {
    case volumeUp
    case volumeDown
    case mute
    case brightnessUp
    case brightnessDown
    case illuminationUp
    case illuminationDown
    case illuminationToggle

    /// Codici `NX_KEYTYPE_*` (IOKit/hidsystem/ev_keymap.h).
    init?(keyType: Int) {
        switch keyType {
        case 0: self = .volumeUp
        case 1: self = .volumeDown
        case 7: self = .mute
        case 2: self = .brightnessUp
        case 3: self = .brightnessDown
        case 21: self = .illuminationUp
        case 22: self = .illuminationDown
        case 23: self = .illuminationToggle
        default: return nil
        }
    }
}

struct MediaKeyPress: Sendable, Equatable {
    let key: MediaKey
    let isRepeat: Bool
    /// ⌥⇧ come in macOS: passi da 1/64 invece di 1/16.
    let isFineStep: Bool
}

/// `CGEventTap` attivo sugli eventi `NX_SYSDEFINED`: i tasti gestiti vengono consumati (niente OSD
/// di sistema), gli altri — inclusi play/pausa/avanti — passano invariati.
/// Richiede il permesso Accessibilità. Nessun timer: il tap si sveglia solo alla pressione di un tasto.
@MainActor
final class MediaKeyInterceptor {
    /// Restituisce `true` se il tasto è stato gestito e l'evento va soppresso.
    var handler: (@MainActor (MediaKeyPress) -> Bool)?
    /// Rilascio di un tasto gestito (fine della pressione prolungata).
    var releaseHandler: (@MainActor (MediaKey) -> Void)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var consumedKeys: [MediaKey: Bool] = [:]

    var isRunning: Bool { tap != nil }

    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        let systemDefined: UInt64 = 14
        let mask = CGEventMask(1 << systemDefined)
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let interceptor = Unmanaged<MediaKeyInterceptor>.fromOpaque(refcon).takeUnretainedValue()
            let consume = MainActor.assumeIsolated {
                interceptor.process(type: type, event: event)
            }
            return consume ? nil : Unmanaged.passUnretained(event)
        }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }

        let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        tap = port
        source = runLoopSource
        return true
    }

    func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        tap = nil
        source = nil
        consumedKeys.removeAll()
    }

    private func process(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return false
        }
        guard type.rawValue == 14,
              let nsEvent = NSEvent(cgEvent: event),
              nsEvent.subtype.rawValue == 8
        else { return false }

        let data1 = nsEvent.data1
        let keyType = (data1 & 0xFFFF_0000) >> 16
        let keyFlags = data1 & 0x0000_FFFF
        let isDown = ((keyFlags & 0xFF00) >> 8) == 0x0A
        let isRepeat = (keyFlags & 0x1) == 1
        guard let key = MediaKey(keyType: keyType) else { return false }

        // Il key-up segue sempre la decisione presa sul key-down corrispondente.
        guard isDown else {
            releaseHandler?(key)
            return consumedKeys.removeValue(forKey: key) ?? false
        }
        let modifiers = nsEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let press = MediaKeyPress(
            key: key,
            isRepeat: isRepeat,
            isFineStep: modifiers.contains(.option) && modifiers.contains(.shift)
        )
        let consumed = handler?(press) ?? false
        consumedKeys[key] = consumed
        return consumed
    }
}
