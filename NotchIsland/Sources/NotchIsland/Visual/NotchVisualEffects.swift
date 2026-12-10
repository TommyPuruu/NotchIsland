import AppKit
import Observation
import SwiftUI

// MARK: - Forma dell'isola (notch ↔ pillola)

/// Forma unica che si trasforma con continuità dal notch fisico alla pillola Dynamic Island.
///
/// `topCurvature` ha segno:
/// - `> 0` → "orecchie" concave che raccordano il corpo al bordo superiore dello schermo (notch);
///   il `rect` include le orecchie, il corpo è rientrato di `topCurvature` per lato.
/// - `< 0` → angoli superiori convessi (pillola flottante).
/// - `0`   → angolo vivo: il passaggio tra i due regimi è geometricamente continuo e animabile.
///
/// Tutti gli angoli usano curve di Bézier cubiche "continue" (squircle): la tangente è continua e
/// la curvatura cresce gradualmente, eliminando lo stacco visivo tra hardware e pixel.
struct IslandShape: Shape {
    var topCurvature: CGFloat
    var bottomRadius: CGFloat
    var smoothing: CGFloat = 0.6
    /// Per il contorno luminoso: omette il bordo superiore attaccato allo schermo.
    var opensTopEdge = false

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topCurvature, bottomRadius) }
        set {
            topCurvature = newValue.first
            bottomRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard rect.width > 0, rect.height > 0 else { return path }

        let extensionFactor = 1 + 0.28 * smoothing
        let k = ContinuousCorner.handleFactor(smoothing: smoothing)

        let flare = min(max(topCurvature, 0) * extensionFactor, rect.width / 4, rect.height / 2)
        let bodyMinX = rect.minX + flare
        let bodyMaxX = rect.maxX - flare
        let bodyWidth = bodyMaxX - bodyMinX
        let convexTop = min(max(-topCurvature, 0) * extensionFactor, bodyWidth / 2, rect.height / 2)
        let bottom = max(0, min(bottomRadius * extensionFactor, bodyWidth / 2, rect.height - max(flare, convexTop)))

        let topLeft = CGPoint(x: rect.minX, y: rect.minY)
        let topRight = CGPoint(x: rect.maxX, y: rect.minY)
        let bodyTopRight = CGPoint(x: bodyMaxX, y: rect.minY)
        let bodyTopLeft = CGPoint(x: bodyMinX, y: rect.minY)
        let bottomRight = CGPoint(x: bodyMaxX, y: rect.maxY)
        let bottomLeft = CGPoint(x: bodyMinX, y: rect.maxY)

        // Bordo superiore + angolo/orecchio destro
        if flare > 0 {
            if opensTopEdge {
                path.move(to: topRight)
            } else {
                path.move(to: topLeft)
                path.addLine(to: topRight)
            }
            ContinuousCorner.add(
                to: &path,
                from: topRight,
                vertex: bodyTopRight,
                to: CGPoint(x: bodyMaxX, y: rect.minY + flare),
                k: k
            )
        } else {
            let start = CGPoint(x: bodyMinX + convexTop, y: rect.minY)
            path.move(to: start)
            path.addLine(to: CGPoint(x: bodyMaxX - convexTop, y: rect.minY))
            ContinuousCorner.add(
                to: &path,
                from: CGPoint(x: bodyMaxX - convexTop, y: rect.minY),
                vertex: bodyTopRight,
                to: CGPoint(x: bodyMaxX, y: rect.minY + convexTop),
                k: k
            )
        }

        // Lato destro + angolo inferiore destro
        path.addLine(to: CGPoint(x: bodyMaxX, y: rect.maxY - bottom))
        ContinuousCorner.add(
            to: &path,
            from: CGPoint(x: bodyMaxX, y: rect.maxY - bottom),
            vertex: bottomRight,
            to: CGPoint(x: bodyMaxX - bottom, y: rect.maxY),
            k: k
        )

        // Bordo inferiore + angolo inferiore sinistro
        path.addLine(to: CGPoint(x: bodyMinX + bottom, y: rect.maxY))
        ContinuousCorner.add(
            to: &path,
            from: CGPoint(x: bodyMinX + bottom, y: rect.maxY),
            vertex: bottomLeft,
            to: CGPoint(x: bodyMinX, y: rect.maxY - bottom),
            k: k
        )

        // Lato sinistro + angolo/orecchio sinistro
        if flare > 0 {
            path.addLine(to: CGPoint(x: bodyMinX, y: rect.minY + flare))
            ContinuousCorner.add(
                to: &path,
                from: CGPoint(x: bodyMinX, y: rect.minY + flare),
                vertex: bodyTopLeft,
                to: topLeft,
                k: k
            )
            if !opensTopEdge {
                path.closeSubpath()
            }
        } else {
            path.addLine(to: CGPoint(x: bodyMinX, y: rect.minY + convexTop))
            ContinuousCorner.add(
                to: &path,
                from: CGPoint(x: bodyMinX, y: rect.minY + convexTop),
                vertex: bodyTopLeft,
                to: CGPoint(x: bodyMinX + convexTop, y: rect.minY),
                k: k
            )
            path.closeSubpath()
        }
        return path
    }
}

enum ContinuousCorner {
    /// 0.5523 approssima un arco di cerchio; valori più alti tendono a una superellisse (squircle).
    static func handleFactor(smoothing: CGFloat) -> CGFloat {
        0.5523 + (0.74 - 0.5523) * min(max(smoothing, 0), 1)
    }

    /// Aggiunge un raccordo cubico da `start` a `end` attorno al vertice vivo `vertex`.
    static func add(to path: inout Path, from start: CGPoint, vertex: CGPoint, to end: CGPoint, k: CGFloat) {
        let control1 = CGPoint(x: start.x + (vertex.x - start.x) * k, y: start.y + (vertex.y - start.y) * k)
        let control2 = CGPoint(x: end.x + (vertex.x - end.x) * k, y: end.y + (vertex.y - end.y) * k)
        path.addCurve(to: end, control1: control1, control2: control2)
    }
}

// MARK: - Molle e dissolvenze

enum NotchSpring {
    /// Molla principale della cornice. `overshoot` 0 = smorzamento critico, 1 = rimbalzo marcato.
    /// Con effetti ridotti (Risparmio energetico / Riduci movimento) diventa una curva breve senza oscillazioni.
    static func morph(overshoot: Double, reduced: Bool, style: HUDAnimation = .smooth) -> Animation? {
        switch style {
        case .instant: return nil
        case .fast: return .snappy(duration: 0.18)
        case .smooth: break
        }
        if reduced {
            return .easeOut(duration: 0.2)
        }
        let clamped = min(max(overshoot, 0), 1)
        let stiffness = 300.0
        let dampingRatio = 1.0 - 0.55 * clamped
        return .interpolatingSpring(
            mass: 1,
            stiffness: stiffness,
            damping: 2 * dampingRatio * stiffness.squareRoot(),
            initialVelocity: 0
        )
    }

    /// Dissolvenza del contenuto, volutamente più breve della molla della cornice: in chiusura il
    /// contenuto è già trasparente prima che la forma si restringa, quindi nessun residuo ("ghosting")
    /// resta visibile fuori dai bordi durante il resize del pannello.
    static func contentFade(reduced: Bool) -> Animation {
        .easeOut(duration: reduced ? 0.1 : 0.14)
    }

    static func level(reduced: Bool) -> Animation {
        reduced ? .linear(duration: 0.1) : .spring(response: 0.22, dampingFraction: 0.84)
    }

    /// Curva del flip 3D della copertina (stile Apple).
    static let artworkFlip = Animation.spring(response: 0.38, dampingFraction: 0.82)
}

/// Transizione di uscita rapida per i contenuti dell'isola: niente blur che persiste durante la molla.
extension AnyTransition {
    static func islandContent(reduced: Bool) -> AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: reduced ? 0.12 : 0.22).delay(reduced ? 0 : 0.06)),
            removal: .opacity.animation(NotchSpring.contentFade(reduced: reduced))
        )
    }
}

/// Effetto elastico ai limiti (come la Dynamic Island di iPhone): premendo ancora a volume o
/// luminosità 0% l'isola si allunga verso sinistra, al 100% verso destra. Si allunga una volta
/// sola e resta così finché il tasto è premuto; al rilascio torna a posto, senza rimbalzi.
/// Solo in orizzontale: accorciando l'altezza si scoprirebbe il notch fisico.
struct IslandLimitStretch: ViewModifier {
    let holdEdge: HUDPayload.LimitEdge?
    let anchorEdge: HUDPayload.LimitEdge
    let width: CGFloat
    let enabled: Bool

    func body(content: Content) -> some View {
        let isStretched = enabled && holdEdge != nil && width > 0
        let scale = isStretched ? 1 + IslandLayoutResolver.limitStretch / width : 1
        content
            .scaleEffect(x: scale, y: 1, anchor: anchorEdge == .lower ? .trailing : .leading)
            // Curve "smooth" di Apple, senza rimbalzo: si allunga con calma e torna morbida.
            .animation(isStretched ? .smooth(duration: 0.45) : .smooth(duration: 0.5), value: isStretched)
    }
}

// MARK: - Materiali

/// `NSVisualEffectView` che sfoca ciò che sta dietro la finestra.
struct VisualEffectBlur: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        view.isEmphasized = false
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != material {
            nsView.material = material
        }
    }
}

// MARK: - Bordo nativo

/// Bordo hairline da 1 px fisico, bianco al 12% (20% sotto il cursore). Il bordo superiore attaccato
/// allo schermo è omesso in modalità notch. Nessun bagliore né ombra colorata.
struct NotchHairline: View {
    let shape: IslandShape
    let pixelWidth: CGFloat
    let isHighlighted: Bool

    var body: some View {
        var open = shape
        open.opensTopEdge = true
        return open
            .stroke(Color.white.opacity(isHighlighted ? 0.2 : 0.12), lineWidth: pixelWidth)
            .allowsHitTesting(false)
    }
}
