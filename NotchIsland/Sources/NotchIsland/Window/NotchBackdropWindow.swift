import AppKit
import QuartzCore

/// Ombra ampia e morbida attorno all'isola aperta, per staccarla da ciò che c'è sotto (nessuna
/// sfocatura).
///
/// È una finestra separata, sotto il pannello dell'isola, che ignora il mouse: i clic passano
/// sempre alle app sottostanti. Esiste a schermo solo mentre l'isola è aperta; l'ombra è un unico
/// layer disegnato dal compositore, quindi l'app non lavora fotogramma per fotogramma.
@MainActor
final class NotchBackdropWindow {
    /// Spazio attorno all'isola coperto dall'effetto.
    static let margin: CGFloat = 80

    private let window: NSPanel
    private let shadowLayer = CALayer()
    private var isShown = false

    init() {
        window = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.animationBehavior = .none
        window.alphaValue = 0

        let root = NSView()
        root.wantsLayer = true
        shadowLayer.shadowColor = NSColor.black.cgColor
        shadowLayer.shadowOpacity = 0.5
        shadowLayer.shadowRadius = 30
        shadowLayer.shadowOffset = CGSize(width: 0, height: -8)
        root.layer?.addSublayer(shadowLayer)
        window.contentView = root
    }

    /// Mostra (o aggiorna) l'effetto attorno a `islandFrame`, in coordinate dello schermo.
    func show(around islandFrame: CGRect, on screen: CGRect, below panel: NSWindow, level: NSWindow.Level, bottomRadius: CGFloat) {
        var frame = islandFrame.insetBy(dx: -Self.margin, dy: -Self.margin)
        frame.size.height = min(frame.maxY, screen.maxY) - frame.minY
        frame = frame.integral

        if window.level != level { window.level = level }
        window.collectionBehavior = panel.collectionBehavior
        window.sharingType = panel.sharingType
        if window.frame != frame {
            window.setFrame(frame, display: false)
        }
        layoutLayers(island: islandFrame, in: frame, bottomRadius: bottomRadius)

        window.order(.below, relativeTo: panel.windowNumber)
        guard !isShown else { return }
        isShown = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.32
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = 1
        }
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            window.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isShown else { return }
                self.window.orderOut(nil)
            }
        }
    }

    func close() {
        window.orderOut(nil)
    }

    private func layoutLayers(island: CGRect, in frame: CGRect, bottomRadius: CGFloat) {
        // Il bordo superiore dell'isola è attaccato allo schermo: la forma dell'ombra sale oltre il
        // bordo, così si vede solo ai lati e sotto.
        let local = CGRect(
            x: island.minX - frame.minX,
            y: island.minY - frame.minY,
            width: island.width,
            height: island.height + 40
        )
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shadowLayer.frame = CGRect(origin: .zero, size: frame.size)
        shadowLayer.shadowPath = CGPath(
            roundedRect: local.insetBy(dx: 2, dy: 0),
            cornerWidth: bottomRadius,
            cornerHeight: bottomRadius,
            transform: nil
        )
        CATransaction.commit()
    }
}
