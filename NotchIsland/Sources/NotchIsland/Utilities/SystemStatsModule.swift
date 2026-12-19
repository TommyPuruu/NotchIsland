import AppKit
import SwiftUI

enum SystemStatsModule {
    @MainActor
    static func descriptor(engine: SystemStatsEngine, model: NotchViewModel, preferences: NotchPreferences) -> NotchModuleDescriptor {
        NotchModuleDescriptor(
            id: SystemStatsEngine.moduleID,
            title: "Prestazioni",
            systemImage: "gauge.with.dots.needle.50percent",
            contentSize: { NotchViewModel.defaultContentSize },
            content: { AnyView(SystemStatsView(engine: engine, model: model, preferences: preferences)) }
        )
    }
}

/// Quattro anelli (CPU, GPU, RAM, disco) e sotto temperatura e rete. Un clic apre Monitoraggio Attività.
private struct SystemStatsView: View {
    let engine: SystemStatsEngine
    let model: NotchViewModel
    let preferences: NotchPreferences

    var body: some View {
        let stats = engine.stats
        VStack(spacing: 10) {
            HStack(spacing: 0) {
                StatRing(title: "CPU", value: stats?.cpu, detail: "\(ProcessInfo.processInfo.processorCount) core", tint: .cyan)
                StatRing(title: "GPU", value: stats?.gpu, detail: "grafica", tint: .purple)
                StatRing(title: "RAM", value: stats?.memoryFraction, detail: stats.map { Self.memory($0.memoryUsed) } ?? "–", tint: .green)
                StatRing(title: "Disco", value: stats?.diskFraction, detail: stats.map { "\(Self.disk($0.diskFree)) liberi" } ?? "–", tint: .orange)
            }
            HStack(spacing: 10) {
                ThermalLabel(
                    state: stats?.thermal ?? .nominal,
                    temperature: stats?.temperature.map { preferences.temperatureUnit.format(celsius: $0) }
                )
                Spacer(minLength: 0)
                rate("arrow.down", stats?.download)
                rate("arrow.up", stats?.upload)
            }
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(.white.opacity(0.6))
            .padding(.horizontal, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") else { return }
            model.collapse()
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
        .help("Apri Monitoraggio Attività")
        .task { await engine.run() }
    }

    private func rate(_ symbol: String, _ bytesPerSecond: Double?) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 8, weight: .bold))
            Text(bytesPerSecond.map(Self.rate) ?? "–").monospacedDigit()
        }
    }

    private static func memory(_ bytes: UInt64) -> String {
        Int64(clamping: bytes).formatted(.byteCount(style: .memory, allowedUnits: .gb))
    }

    private static func disk(_ bytes: Int64) -> String {
        let gigabytes = Double(bytes) / 1_000_000_000
        return gigabytes >= 1000
            ? "\((gigabytes / 1000).formatted(.number.precision(.fractionLength(1)))) TB"
            : "\(Int(gigabytes)) GB"
    }

    private static func rate(_ bytes: Double) -> String {
        switch bytes {
        case ..<1000: "0 kB/s"
        case ..<1_000_000: "\(Int(bytes / 1000)) kB/s"
        default: "\((bytes / 1_000_000).formatted(.number.precision(.fractionLength(1)))) MB/s"
        }
    }
}

/// Anello con la percentuale al centro; oltre il 90% diventa rosso.
private struct StatRing: View {
    let title: String
    let value: Double?
    let detail: String
    let tint: Color

    var body: some View {
        let fraction = min(max(value ?? 0, 0), 1)
        let color = fraction >= 0.9 ? Color(red: 1, green: 0.27, blue: 0.23) : tint
        VStack(spacing: 1) {
            ZStack {
                RingGauge(fraction: fraction, color: color, lineWidth: 4.5)
                Text(value.map { "\(Int(($0 * 100).rounded()))%" } ?? "–")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
            .frame(width: 46, height: 46)
            .padding(.bottom, 4)
            Text(title)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
            Text(detail)
                .font(.system(size: 9, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.5))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// Anello disegnato con Core Animation: il riempimento è animato dal compositore di sistema, quindi
/// a ogni aggiornamento l'app ridisegna una volta sola invece che per mezzo secondo di fila.
private struct RingGauge: NSViewRepresentable {
    let fraction: Double
    let color: Color
    let lineWidth: CGFloat

    func makeNSView(context: Context) -> RingGaugeView { RingGaugeView(lineWidth: lineWidth) }

    func updateNSView(_ view: RingGaugeView, context: Context) {
        view.update(fraction: fraction, color: NSColor(color))
    }
}

private final class RingGaugeView: NSView {
    private let track = CAShapeLayer()
    private let fill = CAShapeLayer()
    private var fraction: Double = 0

    init(lineWidth: CGFloat) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        for shape in [track, fill] {
            shape.fillColor = nil
            shape.lineWidth = lineWidth
            shape.lineCap = .round
            layer?.addSublayer(shape)
        }
        fill.strokeEnd = 0
        fill.isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("RingGaugeView non supporta NSCoding")
    }

    /// I clic vanno al widget, che apre Monitoraggio Attività.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        // Parte dall'alto e gira in senso orario.
        let path = CGMutablePath()
        path.addArc(
            center: CGPoint(x: bounds.midX, y: bounds.midY),
            radius: min(bounds.width, bounds.height) / 2,
            startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true
        )
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in [track, fill] {
            shape.frame = bounds
            shape.path = path
        }
        CATransaction.commit()
    }

    func update(fraction next: Double, color: NSColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        track.strokeColor = color.withAlphaComponent(0.2).cgColor
        fill.strokeColor = color.cgColor
        if next != fraction {
            let animation = CABasicAnimation(keyPath: "strokeEnd")
            animation.fromValue = fill.presentation()?.strokeEnd ?? fill.strokeEnd
            animation.toValue = next
            animation.duration = 0.45
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            fill.add(animation, forKey: "fill")
            fill.strokeEnd = next
            fill.isHidden = next < 0.004
            fraction = next
        }
        CATransaction.commit()
    }
}

private struct ThermalLabel: View {
    let state: ProcessInfo.ThermalState
    let temperature: String?

    var body: some View {
        let (symbol, text, tint): (String, String, Color) = switch state {
        case .nominal: ("thermometer.low", temperature == nil ? "Temperatura normale" : "Normale", .white.opacity(0.6))
        case .fair: ("thermometer.medium", "Leggermente caldo", .yellow)
        case .serious: ("thermometer.high", "Caldo", .orange)
        case .critical: ("thermometer.high", "Molto caldo", .red)
        @unknown default: ("thermometer.medium", "–", .white.opacity(0.6))
        }
        HStack(spacing: 3) {
            Image(systemName: symbol)
            Text([temperature, text].compactMap { $0 }.joined(separator: " · ")).monospacedDigit()
        }
        .foregroundStyle(tint)
        .help("Punto più caldo del chip")
    }
}
