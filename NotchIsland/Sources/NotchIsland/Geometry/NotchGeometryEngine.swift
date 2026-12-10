import AppKit
import CoreGraphics

// MARK: - Profili hardware

enum IslandMode: String, Sendable, Equatable {
    /// L'isola si fonde con il notch fisico (bordo superiore attaccato, "orecchie" concave).
    case hardwareNotch
    /// Pillola flottante staccata dal bordo (display esterni o modalità forzata).
    case floatingPill
}

/// Profilo di raccordo del notch. Le dimensioni vengono sempre misurate a runtime
/// (`safeAreaInsets` + aree ausiliarie); il profilo fornisce le curvature che le API non espongono.
struct NotchHardwareProfile: Sendable, Equatable {
    let identifier: String
    let displayName: String
    /// Diagonale del pannello in mm (da `CGDisplayScreenSize`) usata per riconoscere il modello.
    let panelDiagonalMillimeters: CGFloat
    let nominalNotchSize: CGSize
    /// Raggio delle "orecchie" concave che raccordano il notch al bordo superiore dello schermo.
    let topFlareRadius: CGFloat
    /// Raggio degli angoli inferiori convessi del notch.
    let bottomCornerRadius: CGFloat
    /// 0 = arco circolare, 1 = squircle molto continuo.
    let cornerSmoothing: CGFloat

    /// Profilo predefinito: MacBook Air 13" M5 (pannello Liquid Retina 13,6").
    static let macBookAirM5Inch13 = NotchHardwareProfile(
        identifier: "macbookair-m5-13",
        displayName: "MacBook Air 13\" (M5)",
        panelDiagonalMillimeters: 345.4,
        nominalNotchSize: CGSize(width: 185, height: 32),
        topFlareRadius: 6,
        bottomCornerRadius: 9.5,
        cornerSmoothing: 0.62
    )

    static let macBookAirM5Inch15 = NotchHardwareProfile(
        identifier: "macbookair-m5-15",
        displayName: "MacBook Air 15\" (M5)",
        panelDiagonalMillimeters: 388.6,
        nominalNotchSize: CGSize(width: 185, height: 32),
        topFlareRadius: 6,
        bottomCornerRadius: 9.5,
        cornerSmoothing: 0.62
    )

    static let macBookPro14 = NotchHardwareProfile(
        identifier: "macbookpro-14",
        displayName: "MacBook Pro 14\"",
        panelDiagonalMillimeters: 360.7,
        nominalNotchSize: CGSize(width: 185, height: 32),
        topFlareRadius: 6,
        bottomCornerRadius: 10,
        cornerSmoothing: 0.6
    )

    static let macBookPro16 = NotchHardwareProfile(
        identifier: "macbookpro-16",
        displayName: "MacBook Pro 16\"",
        panelDiagonalMillimeters: 411.5,
        nominalNotchSize: CGSize(width: 185, height: 32),
        topFlareRadius: 6,
        bottomCornerRadius: 10.5,
        cornerSmoothing: 0.6
    )

    /// Pillola Dynamic Island (display esterni / modalità forzata).
    static let floatingPill = NotchHardwareProfile(
        identifier: "dynamic-island-pill",
        displayName: "Dynamic Island (pillola)",
        panelDiagonalMillimeters: 0,
        nominalNotchSize: CGSize(width: 112, height: 30),
        topFlareRadius: 0,
        bottomCornerRadius: 15,
        cornerSmoothing: 0.6
    )

    static let notchedCatalog: [NotchHardwareProfile] = [
        .macBookAirM5Inch13, .macBookAirM5Inch15, .macBookPro14, .macBookPro16
    ]
}

// MARK: - Geometria per display

/// Geometria risolta per un singolo display (coordinate globali AppKit, origine in basso a sinistra).
/// Il pannello coincide con il frame dell'isola: nessuna tela trasparente attorno che intercetti i click.
struct NotchGeometry: Sendable, Equatable {
    let displayID: CGDirectDisplayID
    let mode: IslandMode
    let profile: NotchHardwareProfile
    let screenFrame: CGRect
    let backingScale: CGFloat
    let menuBarHeight: CGFloat
    let hardwareNotchSize: CGSize?
    /// Corpo dell'isola a riposo (senza le orecchie).
    let restingSize: CGSize
    /// Distanza tra il bordo superiore dello schermo e il bordo superiore dell'isola.
    let topInset: CGFloat
    /// Curvatura superiore con segno: > 0 orecchie concave (notch), < 0 angoli convessi (pillola).
    let restingTopCurvature: CGFloat
    let restingBottomRadius: CGFloat

    var cornerSmoothing: CGFloat { profile.cornerSmoothing }

    /// Altezza coperta dall'hardware nella parte alta dell'isola (nessun contenuto può starci).
    var obscuredTopHeight: CGFloat { mode == .hardwareNotch ? restingSize.height : 0 }

    /// Larghezza centrale coperta dalla fotocamera: i contenuti compatti vanno sulle "ali".
    var obscuredCenterWidth: CGFloat {
        guard mode == .hardwareNotch else { return 0 }
        return max(restingSize.width, hardwareNotchSize?.width ?? 0)
    }

    func pixelAligned(_ value: CGFloat) -> CGFloat {
        (value * backingScale).rounded() / backingScale
    }

    /// Frame dell'isola (orecchie incluse) sullo schermo, centrato sotto il bordo superiore.
    func islandScreenFrame(for layout: IslandLayout) -> CGRect {
        let outer = layout.outerSize
        return CGRect(
            x: pixelAligned(screenFrame.midX - outer.width / 2),
            y: screenFrame.maxY - topInset - outer.height,
            width: outer.width,
            height: outer.height
        )
    }
}

// MARK: - Layout per stato

struct IslandLayout: Equatable, Sendable {
    var bodySize: CGSize
    var topCurvature: CGFloat
    var bottomRadius: CGFloat

    var flareWidth: CGFloat { max(topCurvature, 0) }

    var outerSize: CGSize {
        CGSize(width: bodySize.width + 2 * flareWidth, height: bodySize.height)
    }

    /// Unione di due layout: il pannello deve contenere sia la forma di partenza sia quella di arrivo.
    func union(_ other: IslandLayout) -> CGSize {
        CGSize(width: max(outerSize.width, other.outerSize.width), height: max(outerSize.height, other.outerSize.height))
    }
}

enum IslandLayoutResolver {
    /// Ali della pillola compatta: lo stretto necessario per copertina, waveform o un tempo.
    /// Uguali per tutte le attività, così la pillola non cambia larghezza passando dall'una all'altra.
    static let compactWingWidth: CGFloat = 38
    /// L'HUD usa le stesse ali della pillola compatta: stessa larghezza in ogni stato a riposo.
    static let hudWingWidth: CGFloat = compactWingWidth
    /// Eccezione: volume e luminosità si allargano per una barra leggibile.
    static let volumeWingWidth: CGFloat = 84

    static func isWideLevel(_ kind: HUDKind) -> Bool {
        kind == .volume || kind == .brightness
    }
    /// Crescita in larghezza dell'isola chiusa con il cursore sopra (in punti, divisa sui due lati).
    static let hoverGrowth: CGFloat = 12

    /// Allungamento massimo dell'isola quando si spinge oltre 0% o 100% (effetto elastico).
    static let limitStretch: CGFloat = 9
    /// Bolla della seconda attività, staccata a destra dell'isola.
    static let bubbleGap: CGFloat = 6
    /// Bolla con conto alla rovescia: capsula larga quanto serve a icona + tempo, misurata sul tempo
    /// più lungo che mostrerà (la durata totale), così non cambia misura mentre scorre e il testo
    /// non viene mai rimpicciolito.
    static let bubbleFontSize: CGFloat = 11
    static let bubbleSymbolWidth: CGFloat = 11
    static let bubbleSpacing: CGFloat = 4
    static let bubblePadding: CGFloat = 10

    static func bubbleWidth(for activity: LiveActivity, geometry: NotchGeometry) -> CGFloat {
        guard let window = activity.progressWindow else { return geometry.restingSize.height }
        let total = Int(window.upperBound.timeIntervalSince(window.lowerBound).rounded(.up))
        return countdownBubbleWidth(template: RollingTimeFormat.template(for: total))
    }

    static func maximumBubbleWidth(geometry: NotchGeometry) -> CGFloat {
        max(geometry.restingSize.height, countdownBubbleWidth(template: "000:00:00"))
    }

    static func countdownBubbleWidth(template: String) -> CGFloat {
        let font = NSFont.monospacedDigitSystemFont(ofSize: bubbleFontSize, weight: .semibold)
        let text = (template as NSString).size(withAttributes: [.font: font]).width
        return (2 * bubblePadding + bubbleSymbolWidth + bubbleSpacing + text).rounded(.up)
    }
    static let compactInfoHeight: CGFloat = 24
    static let openBottomRadius: CGFloat = 24
    /// Margini del contenuto espanso: orizzontale, sotto il notch e in basso.
    /// 24 pt: lascia alla colonna delle icone dei widget un po' d'aria verso il bordo e il contenuto.
    static let contentHorizontalPadding: CGFloat = 24
    static let contentBottomPadding: CGFloat = 24

    /// Spazio sopra il contenuto espanso: l'altezza del notch fisico (più un respiro) o un margine.
    static func topInset(for geometry: NotchGeometry) -> CGFloat {
        // Il contenuto parte subito sotto il notch fisico (+2 pt), senza una fascia vuota.
        geometry.obscuredTopHeight > 0 ? geometry.obscuredTopHeight + 2 : 14
    }

    static func layout(
        for presentation: NotchPresentation,
        geometry: NotchGeometry,
        showsCompactInfo: Bool,
        expandedContentSize: CGSize
    ) -> IslandLayout {
        let base = geometry.restingSize
        let isPill = geometry.mode == .floatingPill
        // Con la larghezza del notch calibrata più stretta del notch fisico, gli HUD restano comunque
        // larghi quanto la fotocamera più le ali: slider e percentuale non finiscono sotto il notch.
        let contentBase = CGSize(width: max(base.width, geometry.hardwareNotchSize?.width ?? 0), height: base.height)

        var size: CGSize
        var bottom: CGFloat
        switch presentation {
        case .idle:
            size = base
            bottom = geometry.restingBottomRadius
        case .compact:
            // La pillola compatta segue la calibrazione (a filo del notch): icone e waveform stanno ai
            // bordi delle ali, lontano dalla fotocamera. Solo gli HUD usano la larghezza piena.
            size = CGSize(width: base.width + 2 * compactWingWidth, height: base.height)
            bottom = geometry.restingBottomRadius
            if showsCompactInfo {
                size.height += compactInfoHeight
                bottom = isPill ? min(geometry.restingBottomRadius, 16) : 14
            }
        case .hud(let payload):
            let wing = isWideLevel(payload.kind) ? volumeWingWidth : hudWingWidth
            size = CGSize(width: contentBase.width + 2 * wing, height: base.height)
            bottom = geometry.restingBottomRadius
        case .expanded:
            // Ogni widget ha la sua dimensione: la scheda musica è stretta, il calendario largo.
            size = CGSize(
                width: max(base.width + 100, expandedContentSize.width + 2 * contentHorizontalPadding),
                height: topInset(for: geometry) + expandedContentSize.height + contentBottomPadding
            )
            bottom = openBottomRadius
        }

        bottom = min(bottom, size.height / 2)
        let top: CGFloat = isPill ? -bottom : geometry.restingTopCurvature

        return IslandLayout(
            bodySize: CGSize(width: geometry.pixelAligned(size.width), height: geometry.pixelAligned(size.height)),
            topCurvature: top,
            bottomRadius: bottom
        )
    }
}

// MARK: - Motore

@MainActor
final class NotchGeometryEngine {
    /// Calcola la geometria completa per uno schermo applicando preferenze e calibrazione manuale.
    func geometry(for screen: NSScreen, preferences: NotchPreferences) -> NotchGeometry {
        let scale = max(screen.backingScaleFactor, 1)
        let align: (CGFloat) -> CGFloat = { ($0 * scale).rounded() / scale }
        let measured = measureHardwareNotch(on: screen)
        let menuBarHeight = max(screen.frame.maxY - screen.visibleFrame.maxY, 0)
        let forcePill = preferences.presentationStyle == .alwaysPill

        // Notch simulato: sui display senza notch si disegna comunque un'isola attaccata al bordo.
        let simulated: CGSize? = measured == nil && preferences.forceSimulatedNotch && !forcePill
            ? CGSize(width: 185, height: menuBarHeight > 0 ? menuBarHeight : 32)
            : nil

        if let measured = measured ?? simulated, !forcePill {
            let profile = simulated == nil ? resolveProfile(for: screen) : .macBookAirM5Inch13
            let size = CGSize(
                width: align(max(measured.width + preferences.notchWidthAdjustment, 60)),
                height: align(max(measured.height + preferences.notchHeightAdjustment, 18))
            )
            return NotchGeometry(
                displayID: screen.displayID,
                mode: .hardwareNotch,
                profile: profile,
                screenFrame: screen.frame,
                backingScale: scale,
                menuBarHeight: menuBarHeight,
                hardwareNotchSize: measured,
                restingSize: size,
                topInset: 0,
                restingTopCurvature: profile.topFlareRadius,
                restingBottomRadius: profile.bottomCornerRadius
            )
        }

        let pill = NotchHardwareProfile.floatingPill
        let size = CGSize(width: align(pill.nominalNotchSize.width), height: align(pill.nominalNotchSize.height))
        let radius = preferences.pillCornerRadius > 0
            ? min(CGFloat(preferences.pillCornerRadius), size.height / 2)
            : size.height / 2
        // Sui Mac con notch la pillola forzata scende sotto la fotocamera, altrimenti resterebbe coperta.
        let topInset = align((measured?.height ?? 0) + CGFloat(preferences.pillTopMargin))

        return NotchGeometry(
            displayID: screen.displayID,
            mode: .floatingPill,
            profile: pill,
            screenFrame: screen.frame,
            backingScale: scale,
            menuBarHeight: menuBarHeight,
            hardwareNotchSize: measured,
            restingSize: size,
            topInset: topInset,
            restingTopCurvature: -radius,
            restingBottomRadius: radius
        )
    }

    /// Dimensioni del notch fisico in punti, ricavate da safe area e aree ausiliarie della barra dei menu.
    func measureHardwareNotch(on screen: NSScreen) -> CGSize? {
        let height = screen.safeAreaInsets.top
        guard height > 0,
              let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea
        else { return nil }

        var width = right.minX - left.maxX
        if width <= 0 {
            width = screen.frame.width - left.width - right.width
        }
        guard width > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    /// Riconosce il modello dalla diagonale fisica del pannello; se non corrisponde a nessun profilo
    /// noto (±12 mm) usa il profilo di riferimento MacBook Air M5.
    func resolveProfile(for screen: NSScreen) -> NotchHardwareProfile {
        let physical = CGDisplayScreenSize(screen.displayID)
        let diagonal = hypot(physical.width, physical.height)
        guard diagonal > 0 else { return .macBookAirM5Inch13 }

        let best = NotchHardwareProfile.notchedCatalog.min {
            abs($0.panelDiagonalMillimeters - diagonal) < abs($1.panelDiagonalMillimeters - diagonal)
        }
        guard let best, abs(best.panelDiagonalMillimeters - diagonal) <= 12 else {
            return .macBookAirM5Inch13
        }
        return best
    }

    func targetScreens(for strategy: DisplayStrategy) -> [NSScreen] {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return [] }
        switch strategy {
        case .followActiveWindow:
            // `NSScreen.main` è lo schermo con la finestra attiva: cambia quando si attiva un'app
            // su un altro display, senza bisogno di tracciare il cursore.
            return [NSScreen.main ?? screens[0]]
        case .builtInDisplay:
            return [screens.first(where: \.isBuiltIn) ?? screens[0]]
        case .mainDisplay:
            return [screens[0]]
        case .allDisplays:
            return screens
        }
    }

    static func screen(containing point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.containsInclusive(point) }
    }
}

// MARK: - Estensioni

extension NSScreen {
    var displayID: CGDirectDisplayID {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return (deviceDescription[key] as? NSNumber)?.uint32Value ?? 0
    }

    var isBuiltIn: Bool {
        CGDisplayIsBuiltin(displayID) != 0
    }
}

extension CGRect {
    /// Come `contains`, ma include i bordi massimi (il cursore sul bordo superiore ha y == maxY).
    func containsInclusive(_ point: CGPoint) -> Bool {
        point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
    }
}

/// Formato dei tempi "m:ss" / "h:mm:ss" condiviso da testo e misura della bolla.
enum RollingTimeFormat {
    static func format(_ total: Int) -> String {
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }

    /// Stessa lunghezza del tempo, con tutte le cifre a "0" (le cifre hanno larghezza fissa).
    static func template(for total: Int) -> String {
        String(format(total).map { $0.isNumber ? "0" : $0 })
    }
}
