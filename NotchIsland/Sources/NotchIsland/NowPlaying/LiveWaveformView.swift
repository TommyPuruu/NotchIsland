import AppKit
import QuartzCore
import SwiftUI

/// Waveform di riproduzione: un'animazione semplice, uguale per ogni sorgente (nessun ascolto
/// dell'audio del Mac). Le barre sono `CALayer` con animazioni Core Animation: una volta avviate le
/// esegue il render server di sistema, quindi l'app non lavora fotogramma per fotogramma.
/// Limitate a 30 fps (24 in Risparmio energetico); in pausa le animazioni vengono rimosse.
struct LiveWaveformView: NSViewRepresentable {
    let tint: Color
    var barCount = 4
    var isPlaying = true
    var frameRate: Double = 30

    func makeNSView(context: Context) -> WaveformBarsView {
        WaveformBarsView(barCount: barCount)
    }

    func updateNSView(_ view: WaveformBarsView, context: Context) {
        view.update(color: NSColor(tint), isPlaying: isPlaying, frameRate: Float(frameRate))
    }
}

final class WaveformBarsView: NSView {
    private let bars: [CALayer]
    private var isPlaying = false
    private var frameRate: Float = 30

    /// Durata e ampiezza diverse per barra: insieme danno un movimento irregolare e naturale.
    private static let durations: [CFTimeInterval] = [0.42, 0.31, 0.47, 0.36, 0.4, 0.33]
    private static let peaks: [CGFloat] = [1.0, 0.75, 0.9, 0.65, 0.85, 0.7]
    private static let restingScale: CGFloat = 0.22

    init(barCount: Int) {
        bars = (0..<max(barCount, 1)).map { _ in CALayer() }
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        for bar in bars {
            bar.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            bar.transform = CATransform3DMakeScale(1, Self.restingScale, 1)
            layer?.addSublayer(bar)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("WaveformBarsView non supporta NSCoding")
    }

    override func layout() {
        super.layout()
        let count = CGFloat(bars.count)
        let spacing = max(bounds.width / (count * 3), 1)
        let width = (bounds.width - spacing * (count - 1)) / count
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in bars.enumerated() {
            bar.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height)
            bar.position = CGPoint(x: CGFloat(index) * (width + spacing) + width / 2, y: bounds.midY)
            bar.cornerRadius = width / 2
        }
        CATransaction.commit()
    }

    func update(color: NSColor, isPlaying: Bool, frameRate: Float) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bars.forEach { $0.backgroundColor = color.cgColor }
        CATransaction.commit()

        guard isPlaying != self.isPlaying || frameRate != self.frameRate else { return }
        self.isPlaying = isPlaying
        self.frameRate = frameRate
        isPlaying ? start() : stop()
    }

    private func start() {
        for (index, bar) in bars.enumerated() {
            let animation = CABasicAnimation(keyPath: "transform.scale.y")
            animation.fromValue = Self.restingScale + 0.08
            animation.toValue = Self.peaks[index % Self.peaks.count]
            animation.duration = Self.durations[index % Self.durations.count]
            animation.autoreverses = true
            animation.repeatCount = .infinity
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            animation.beginTime = CACurrentMediaTime() - Double(index) * 0.13
            animation.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: frameRate, preferred: frameRate)
            bar.add(animation, forKey: "level")
        }
    }

    /// In pausa le barre tornano basse con una breve transizione e non resta alcuna animazione attiva.
    private func stop() {
        for bar in bars {
            let current = bar.presentation()?.value(forKeyPath: "transform.scale.y") as? CGFloat ?? Self.restingScale
            bar.removeAnimation(forKey: "level")
            let settle = CABasicAnimation(keyPath: "transform.scale.y")
            settle.fromValue = current
            settle.toValue = Self.restingScale
            settle.duration = 0.25
            settle.timingFunction = CAMediaTimingFunction(name: .easeOut)
            bar.add(settle, forKey: "settle")
        }
    }
}
