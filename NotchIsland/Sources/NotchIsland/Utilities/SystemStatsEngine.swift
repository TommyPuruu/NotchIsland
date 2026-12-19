import Darwin
import Foundation
import IOKit
import Observation

/// Una lettura dello stato del Mac.
struct SystemStats: Equatable, Sendable {
    var cpu: Double
    /// `nil` se il driver grafico non pubblica l'utilizzo.
    var gpu: Double?
    var memoryUsed: UInt64
    var memoryTotal: UInt64
    var diskFree: Int64
    var diskTotal: Int64
    /// Byte al secondo.
    var download: Double
    var upload: Double
    /// Stato termico dichiarato da macOS (nessuna lettura dei sensori).
    var thermal: ProcessInfo.ThermalState
    /// Punto più caldo del chip in °C; `nil` se i sensori non sono leggibili.
    var temperature: Double?

    var memoryFraction: Double { memoryTotal > 0 ? Double(memoryUsed) / Double(memoryTotal) : 0 }
    var diskFraction: Double { diskTotal > 0 ? 1 - Double(diskFree) / Double(diskTotal) : 0 }
}

/// Legge i contatori del kernel: nessun processo esterno, nessun permesso, nessun privilegio.
/// È un attore, quindi le letture (pochi microsecondi) avvengono fuori dal thread principale.
actor SystemStatsSampler {
    private struct Traffic {
        var received: UInt32
        var sent: UInt32
    }

    private let host = mach_host_self()
    private let accelerator = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
    private let pageSize: UInt64

    private var previousTicks: (busy: UInt32, total: UInt32)?
    private var previousTraffic: [String: Traffic] = [:]
    private var previousTrafficTime: ContinuousClock.Instant?
    /// Aperto alla prima lettura, quindi mai se il widget non viene usato.
    private lazy var chip = ChipTemperature()
    private var temperature: Double?
    private var samplesSinceTemperature = 0

    private var disk: (free: Int64, total: Int64, readAt: ContinuousClock.Instant)?

    init() {
        var size: vm_size_t = 0
        pageSize = host_page_size(host, &size) == KERN_SUCCESS ? UInt64(size) : 16384
    }

    deinit {
        if accelerator != 0 { IOObjectRelease(accelerator) }
    }

    /// Dimentica i contatori precedenti: alla riapertura i valori partono da una finestra nuova e
    /// non da una media di tutto il tempo in cui il widget era chiuso.
    func reset() {
        previousTicks = nil
        previousTraffic.removeAll()
        previousTrafficTime = nil
        samplesSinceTemperature = 0
        _ = readCPU()
        _ = readTraffic()
    }

    func sample() -> SystemStats {
        let traffic = readTraffic()
        let disk = readDisk()
        return SystemStats(
            cpu: readCPU(),
            gpu: readGPU(),
            memoryUsed: readMemory(),
            memoryTotal: ProcessInfo.processInfo.physicalMemory,
            diskFree: disk.free,
            diskTotal: disk.total,
            download: traffic.down,
            upload: traffic.up,
            thermal: ProcessInfo.processInfo.thermalState,
            temperature: readTemperature()
        )
    }

    private func readCPU() -> Double {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        // user, system, idle, nice: contatori a 32 bit che ripartono da zero, da sottrarre con `&-`.
        let busy = info.cpu_ticks.0 &+ info.cpu_ticks.1 &+ info.cpu_ticks.3
        let total = busy &+ info.cpu_ticks.2
        defer { previousTicks = (busy, total) }
        guard let previousTicks else { return 0 }
        let elapsed = total &- previousTicks.total
        return elapsed > 0 ? min(Double(busy &- previousTicks.busy) / Double(elapsed), 1) : 0
    }

    /// È la lettura più costosa (una ventina di sensori): una ogni tre aggiornamenti, circa 6 secondi.
    private func readTemperature() -> Double? {
        if samplesSinceTemperature == 0 { temperature = chip?.read() }
        samplesSinceTemperature = (samplesSinceTemperature + 1) % 3
        return temperature
    }

    private func readGPU() -> Double? {
        guard accelerator != 0,
              let statistics = IORegistryEntryCreateCFProperty(
                  accelerator, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0
              )?.takeRetainedValue() as? [String: Any],
              let percent = (statistics["Device Utilization %"] as? NSNumber)?.doubleValue
        else { return nil }
        return min(max(percent / 100, 0), 1)
    }

    /// "Memoria utilizzata" come in Monitoraggio Attività: app + cablata + compressa.
    private func readMemory() -> UInt64 {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let internalPages = UInt64(info.internal_page_count)
        let app = internalPages - min(UInt64(info.purgeable_count), internalPages)
        return (app + UInt64(info.wire_count) + UInt64(info.compressor_page_count)) * pageSize
    }

    /// Lo spazio libero cambia lentamente e chiederlo costa di più: si rilegge al massimo ogni minuto.
    private func readDisk() -> (free: Int64, total: Int64) {
        if let disk, disk.readAt.duration(to: .now) < .seconds(60) {
            return (disk.free, disk.total)
        }
        let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]
        )
        let free = values?.volumeAvailableCapacityForImportantUsage ?? 0
        let total = Int64(values?.volumeTotalCapacity ?? 0)
        disk = (free, total, .now)
        return (free, total)
    }

    /// Traffico delle interfacce fisiche (Wi-Fi, Ethernet): solo quanti byte, mai quali.
    private func readTraffic() -> (down: Double, up: Double) {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return (0, 0) }
        defer { freeifaddrs(list) }

        let now = ContinuousClock.now
        let seconds = previousTrafficTime.map { Double($0.duration(to: now).components.seconds)
            + Double($0.duration(to: now).components.attoseconds) / 1e18 } ?? 0
        var down = 0.0
        var up = 0.0
        var cursor = list
        while let entry = cursor?.pointee {
            cursor = entry.ifa_next
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK),
                  let data = entry.ifa_data?.assumingMemoryBound(to: if_data.self).pointee
            else { continue }
            let name = String(cString: entry.ifa_name)
            guard name.hasPrefix("en") else { continue }
            if let previous = previousTraffic[name] {
                down += Double(data.ifi_ibytes &- previous.received)
                up += Double(data.ifi_obytes &- previous.sent)
            }
            previousTraffic[name] = Traffic(received: data.ifi_ibytes, sent: data.ifi_obytes)
        }
        previousTrafficTime = now
        return seconds > 0 ? (down / seconds, up / seconds) : (0, 0)
    }
}

/// Aggiorna le statistiche **solo** mentre il widget è sullo schermo: a isola chiusa, su un altro
/// widget o a schermo bloccato non esiste alcun timer e il consumo è zero.
@MainActor
@Observable
final class SystemStatsEngine {
    static let moduleID = "utility.stats"

    private(set) var stats: SystemStats?
    /// Letture fatte dall'avvio (verifica nei test che a widget chiuso non ne avvengano).
    @ObservationIgnored private(set) var sampleCount = 0
    @ObservationIgnored private let sampler = SystemStatsSampler()
    @ObservationIgnored private let system: SystemActivityMonitor

    init(system: SystemActivityMonitor) {
        self.system = system
    }

    /// Vive quanto la vista (`.task`): SwiftUI la annulla appena il widget sparisce.
    func run() async {
        await sampler.reset()
        // Prima lettura quasi subito (CPU e rete si misurano tra due istanti), poi ogni 2 secondi.
        var pause = Duration.milliseconds(300)
        while !Task.isCancelled {
            try? await Task.sleep(for: pause, tolerance: pause / 5)
            guard !Task.isCancelled else { return }
            let next = await sampler.sample()
            guard !Task.isCancelled else { return }
            sampleCount += 1
            if next != stats { stats = next }
            pause = system.isLowPowerModeEnabled ? .seconds(5) : .seconds(2)
        }
    }
}
