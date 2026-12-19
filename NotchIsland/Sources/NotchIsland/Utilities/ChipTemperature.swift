import Darwin
import Foundation

/// Temperatura del chip dai sensori interni dei Mac Apple Silicon.
///
/// macOS non offre un'API pubblica: si usano le funzioni private di IOKit (le stesse dei monitor di
/// sistema), caricate a runtime. Non servono permessi né password; se mancano, o su un Mac senza
/// questi sensori, `read()` restituisce `nil` e il widget mostra solo lo stato termico.
final class ChipTemperature {
    private typealias CreateClient = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias SetMatching = @convention(c) (CFTypeRef, CFDictionary) -> Int32
    private typealias CopyServices = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias CopyProperty = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEvent = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
    private typealias FloatValue = @convention(c) (CFTypeRef, Int32) -> Double

    private static let temperatureEvent: Int64 = 15

    private let client: CFTypeRef
    private let sensors: [CFTypeRef]
    private let copyEvent: CopyEvent
    private let floatValue: FloatValue

    init?() {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else { return nil }
        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: type) }
        }
        guard let create = symbol("IOHIDEventSystemClientCreate", as: CreateClient.self),
              let setMatching = symbol("IOHIDEventSystemClientSetMatching", as: SetMatching.self),
              let copyServices = symbol("IOHIDEventSystemClientCopyServices", as: CopyServices.self),
              let copyProperty = symbol("IOHIDServiceClientCopyProperty", as: CopyProperty.self),
              let copyEvent = symbol("IOHIDServiceClientCopyEvent", as: CopyEvent.self),
              let floatValue = symbol("IOHIDEventGetFloatValue", as: FloatValue.self),
              let client = create(nil)?.takeRetainedValue()
        else { return nil }
        // Pagina 0xff00, uso 5: i sensori di temperatura Apple.
        _ = setMatching(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        let services = (copyServices(client)?.takeRetainedValue() as? [AnyObject]) ?? []
        // "tdie" = punti del chip; gli altri sono batteria, memoria e circuiti di alimentazione.
        sensors = services.filter { service in
            (copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String)?.contains("tdie") == true
        }
        guard !sensors.isEmpty else { return nil }
        self.client = client
        self.copyEvent = copyEvent
        self.floatValue = floatValue
    }

    /// Punto più caldo del chip, in gradi Celsius.
    func read() -> Double? {
        sensors.compactMap { sensor -> Double? in
            guard let event = copyEvent(sensor, Self.temperatureEvent, 0, 0)?.takeRetainedValue() else { return nil }
            let celsius = floatValue(event, Int32(Self.temperatureEvent << 16))
            return (1...130).contains(celsius) ? celsius : nil
        }.max()
    }
}
