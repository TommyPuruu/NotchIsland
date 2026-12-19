import SwiftUI

/// Servizi usati dalle viste dell'isola, condivisi da tutti i pannelli.
@MainActor
final class NotchContainerEnvironment {
    let nowPlaying: NowPlayingEngine
    let controls: SystemControls

    init(nowPlaying: NowPlayingEngine, controls: SystemControls) {
        self.nowPlaying = nowPlaying
        self.controls = controls
    }
}

/// Vista radice di ogni pannello. L'isola è disegnata in alto al centro: il pannello cambia
/// dimensione solo quando la forma è ferma (vedi `NotchPanelController`), quindi l'isola non si
/// sposta mai e non viene mai tagliata durante le animazioni.
struct NotchContainerView: View {
    let model: NotchViewModel
    let context: NotchPanelContext
    let preferences: NotchPreferences
    let system: SystemActivityMonitor
    let environment: NotchContainerEnvironment

    var body: some View {
        let geometry = context.geometry
        let reduced = system.prefersReducedEffects
        let layout = IslandLayoutResolver.layout(
            for: model.presentation,
            geometry: geometry,
            showsCompactInfo: model.isCompactInfoVisible,
            expandedContentSize: model.expandedContentSize
        )
        let morph = NotchSpring.morph(overshoot: preferences.overshoot, reduced: reduced, style: preferences.hudAnimation)
        let bubbles = model.presentation.phase == .compact ? model.bubbleActivities : []
        let bubbleSize = geometry.restingSize.height

        GeometryReader { proxy in
            let centerX = proxy.size.width / 2
            ZStack(alignment: .topLeading) {
                if !system.isRenderingSuspended {
                    IslandSurface(
                        model: model,
                        context: context,
                        preferences: preferences,
                        system: system,
                        environment: environment,
                        layout: layout,
                        geometry: geometry,
                        reducedEffects: reduced
                    )
                    // Al passaggio del cursore l'isola chiusa si ingrandisce appena, come un invito al clic.
                    .scaleEffect(hoverScale(layout: layout), anchor: .top)
                    .animation(.spring(response: 0.3, dampingFraction: 0.7), value: context.isPointerInside)
                    .modifier(IslandLimitStretch(
                        holdEdge: model.limitHoldEdge,
                        anchorEdge: model.lastPushedLimit,
                        width: layout.outerSize.width,
                        enabled: !reduced
                    ))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                    // Bolle in fila a destra dell'isola (quante ne consente "Attività visibili").
                    // Clic: scambia con la pillola. Trascinata nel notch: si chiude.
                    let islandRight = centerX + layout.outerSize.width / 2
                    let placed = Self.bubblePlacements(bubbles, geometry: geometry)
                    ForEach(placed, id: \.activity.id) { item in
                        DraggableBubble(
                            distanceToIsland: IslandLayoutResolver.bubbleGap + item.leading,
                            reducedEffects: reduced
                        ) {
                            SecondaryActivityBubble(
                                activity: item.activity,
                                diameter: bubbleSize,
                                width: item.width,
                                pixelWidth: 1 / geometry.backingScale,
                                isSuspended: system.isRenderingSuspended
                            ) {
                                model.focusActivity(id: item.activity.id)
                            } onStop: {
                                model.performActivityAction(id: item.activity.id)
                            }
                        } onDismiss: {
                            model.dismissActivity(id: item.activity.id)
                        }
                        .modifier(FadeInOnAppear(reduced: reduced))
                        .frame(width: item.width, height: bubbleSize)
                        .position(
                            x: islandRight + IslandLayoutResolver.bubbleGap + item.leading + item.width / 2,
                            y: bubbleSize / 2
                        )
                    }
                }
            }
        }
        .animation(morph, value: layout)
        .animation(morph, value: model.presentation.phase)
        .animation(morph, value: bubbles.map(\.id))
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
    }
}

extension NotchContainerView {
    struct BubblePlacement {
        let activity: LiveActivity
        /// Distanza dal bordo della prima bolla.
        let leading: CGFloat
        let width: CGFloat
    }

    static func bubblePlacements(_ bubbles: [LiveActivity], geometry: NotchGeometry) -> [BubblePlacement] {
        var x: CGFloat = 0
        return bubbles.map { activity in
            let width = IslandLayoutResolver.bubbleWidth(for: activity, geometry: geometry)
            defer { x += width + IslandLayoutResolver.bubbleGap }
            return BubblePlacement(activity: activity, leading: x, width: width)
        }
    }

    /// +6 pt in larghezza (circa) con il cursore sopra l'isola chiusa; mai a isola aperta o durante un HUD.
    func hoverScale(layout: IslandLayout) -> CGFloat {
        let phase = model.presentation.phase
        guard context.isPointerInside, phase == .compact || phase == .idle, layout.outerSize.width > 0,
              !system.prefersReducedEffects
        else { return 1 }
        return 1 + IslandLayoutResolver.hoverGrowth / layout.outerSize.width
    }
}

// MARK: - Superficie

private struct IslandSurface: View {
    let model: NotchViewModel
    let context: NotchPanelContext
    let preferences: NotchPreferences
    let system: SystemActivityMonitor
    let environment: NotchContainerEnvironment
    let layout: IslandLayout
    let geometry: NotchGeometry
    let reducedEffects: Bool

    var body: some View {
        let shape = IslandShape(
            topCurvature: layout.topCurvature,
            bottomRadius: layout.bottomRadius,
            smoothing: geometry.cornerSmoothing
        )
        let isOpen = model.presentation.isOpen

        IslandContent(
            model: model,
            preferences: preferences,
            system: system,
            environment: environment,
            geometry: geometry,
            reducedEffects: reducedEffects
        )
        // Misura animata fotogramma per fotogramma: forma, ritaglio, bordo e contenuto la vedono
        // identica, quindi il contenuto resta sempre centrato mentre l'isola cresce o si restringe
        // (con un `.frame` normale resterebbe ancorato a sinistra e verrebbe tagliato).
        .modifier(IslandFrame(width: layout.outerSize.width, height: layout.outerSize.height))
        .background(shape.fill(Color.black))
        .compositingGroup()
        .clipShape(shape)
        .overlay {
            // Niente bordo a isola aperta: sui lati lunghi si notava come una linea bianca.
            if model.presentation.phase != .idle && model.presentation.phase != .expanded {
                NotchHairline(
                    shape: shape,
                    pixelWidth: 1 / geometry.backingScale,
                    isHighlighted: context.isPointerInside
                )
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: context.isPointerInside)
        .contentShape(shape)
        .onTapGesture {
            if !isOpen {
                model.expand()
            }
        }
        // Tasto destro sull'isola: scorciatoia per le Impostazioni.
        .contextMenu {
            Button("Impostazioni…") {
                model.collapse()
                SettingsActivation.openFromAppKit()
            }
        }
    }
}

/// `.frame` la cui misura viene interpolata a ogni fotogramma: il layout interno è ricalcolato con
/// la misura intermedia invece di saltare subito a quella finale.
private struct IslandFrame: ViewModifier, Animatable {
    var width: CGFloat
    var height: CGFloat

    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(width, height) }
        set {
            width = newValue.first
            height = newValue.second
        }
    }

    func body(content: Content) -> some View {
        content.frame(width: max(width, 0), height: max(height, 0), alignment: .top)
    }
}

// MARK: - Contenuto per stato

private struct IslandContent: View {
    let model: NotchViewModel
    let preferences: NotchPreferences
    let system: SystemActivityMonitor
    let environment: NotchContainerEnvironment
    let geometry: NotchGeometry
    let reducedEffects: Bool

    // In questa gerarchia SwiftUI toglie subito le viste rimosse (la transizione di uscita non
    // parte): il contenuto dello stato appena lasciato (`model.fadingPhase`) resta quindi nel
    // ZStack con opacità animata a zero, altrimenti sparirebbe di colpo lasciando l'isola vuota.

    var body: some View {
        let phase = model.presentation.phase
        let fading = model.fadingPhase
        let fadeIn = FadeInOnAppear(reduced: reducedEffects)
        // Ogni livello ha la misura finale del proprio stato, che non cambia durante l'animazione: si
        // muove solo la forma che lo ritaglia, e icone e testi restano fermi e centrati sul notch.
        let fade = Animation.easeOut(duration: reducedEffects ? 0.1 : 0.18)
        ZStack(alignment: .top) {
            if phase == .compact || fading == .compact, let activity = model.currentActivity {
                CompactActivityView(
                    model: model,
                    activity: activity,
                    geometry: geometry,
                    preferences: preferences,
                    system: system,
                    environment: environment
                )
                .id(activity.id)
                .animation(fade) { $0.opacity(phase == .compact ? 1 : 0) }
                .modifier(LayerSize(size: bodySize(for: .compact)))
                .modifier(fadeIn)
            }
            if phase == .hud || fading == .hud, let payload = currentHUD ?? model.lastHUD {
                HUDContentView(
                    model: model,
                    payload: payload,
                    centerGap: geometry.obscuredCenterWidth,
                    preferences: preferences,
                    reducedEffects: reducedEffects,
                    controls: environment.controls
                )
                .animation(fade) { $0.opacity(phase == .hud ? 1 : 0) }
                .modifier(LayerSize(size: bodySize(for: .hud(payload))))
                .modifier(fadeIn)
            }
            if phase == .expanded || fading == .expanded {
                // In chiusura il contenuto si rimpicciolisce verso il notch mentre svanisce.
                ExpandedView(model: model, geometry: geometry, reducedEffects: reducedEffects, tabPosition: preferences.tabIndicatorPosition)
                    .modifier(LayerSize(size: bodySize(for: .expanded)))
                    .animation(fade) {
                        $0.opacity(phase == .expanded ? 1 : 0)
                            .scaleEffect(phase == .expanded || reducedEffects ? 1 : 0.92, anchor: .top)
                    }
                    .modifier(fadeIn)
            }
        }
        .foregroundStyle(.white)
    }

    private func bodySize(for presentation: NotchPresentation) -> CGSize {
        IslandLayoutResolver.layout(
            for: presentation,
            geometry: geometry,
            showsCompactInfo: model.isCompactInfoVisible,
            expandedContentSize: model.expandedContentSize
        ).bodySize
    }

    private var currentHUD: HUDPayload? {
        if case .hud(let payload) = model.presentation { return payload }
        return nil
    }
}

private struct LayerSize: ViewModifier {
    let size: CGSize

    func body(content: Content) -> some View {
        content.frame(width: size.width, height: size.height, alignment: .top)
    }
}

/// Comparsa in dissolvenza guidata dallo stato della vista: nelle viste dell'isola le transizioni
/// di inserimento/rimozione di SwiftUI non partono in modo affidabile, un'animazione di stato sì.
struct FadeInOnAppear: ViewModifier {
    let reduced: Bool
    @State private var isVisible = false

    func body(content: Content) -> some View {
        content
            .opacity(isVisible ? 1 : 0)
            .onAppear {
                withAnimation(.easeOut(duration: reduced ? 0.12 : 0.22).delay(reduced ? 0 : 0.05)) {
                    isVisible = true
                }
            }
    }
}

// MARK: - Compact / Live Activity

private struct CompactActivityView: View {
    let model: NotchViewModel
    let activity: LiveActivity
    let geometry: NotchGeometry
    let preferences: NotchPreferences
    let system: SystemActivityMonitor
    let environment: NotchContainerEnvironment

    private var isMedia: Bool { activity.id == NotchViewModel.mediaActivityID }
    private var wing: CGFloat { IslandLayoutResolver.compactWingWidth }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                leading
                    .frame(width: wing)
                Spacer(minLength: 0)
                trailing
                    .frame(width: wing)
            }
            .frame(height: geometry.restingSize.height)

            if isMedia, model.isCompactInfoVisible, let snapshot = environment.nowPlaying.snapshot {
                MarqueeText(
                    text: [snapshot.title, snapshot.album].filter { !$0.isEmpty }.joined(separator: " — "),
                    frameRate: system.microAnimationFrameRate,
                    isActive: !system.isRenderingSuspended
                )
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.8))
                .frame(height: IslandLayoutResolver.compactInfoHeight - 6)
                .padding(.horizontal, 12)
                .transition(.opacity.animation(.easeOut(duration: 0.15)))
            }
        }
        .font(.system(size: 11, weight: .semibold))
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// Copertina o simbolo, centrati nell'ala sinistra.
    @ViewBuilder
    private var leading: some View {
        if let artwork = activity.artwork {
            FlippingArtwork(
                artwork: artwork,
                size: 20,
                cornerRadius: 5,
                flipEnabled: preferences.spotifyFlipAnimationEnabled && !system.prefersReducedEffects
            )
            .onHover { hovering in
                if hovering, isMedia, preferences.spotifyHoverInfoEnabled {
                    model.setCompactInfoVisible(true)
                }
            }
        } else {
            Image(systemName: activity.symbol)
                .font(.system(size: 12, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(activity.tint)
                .contentTransition(.symbolEffect(.replace))
                // Suoneria in corso: l'icona del timer vibra finché non la si ferma.
                .symbolEffect(.wiggle, options: .repeating, isActive: activity.accessory == .stopButton)
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if isMedia, let companion = model.duoCompanion {
            // Duo: copertina a sinistra, prossimo evento a destra.
            CompactAccessory(activity: companion)
        } else if isMedia {
            WaveformPlayPauseControl(
                isPlaying: environment.nowPlaying.snapshot?.isPlaying ?? false,
                tint: environment.nowPlaying.artwork.map { Color(nsColor: $0.accent) } ?? .white,
                showsWaveform: preferences.liveWaveformsEnabled && !system.isLowPowerModeEnabled,
                frameRate: system.microAnimationFrameRate
            ) {
                environment.nowPlaying.perform(.togglePlayPause)
            }
        } else {
            CompactAccessory(activity: activity) {
                model.performActivityAction(id: activity.id)
            }
        }
    }
}

/// Pulsante tondo rosso con la X rossa (come per fermare un timer sull'iPhone).
struct StopRingButton: View {
    let size: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: size * 0.42, weight: .bold))
                .foregroundStyle(Color(red: 1, green: 0.27, blue: 0.23))
                .frame(width: size, height: size)
                .background(Circle().fill(Color(red: 1, green: 0.27, blue: 0.23).opacity(0.24)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Ferma la suoneria")
    }
}

/// Accessorio dell'ala destra: testo e tempi in 10–11 pt, ridotti se necessario per restare nell'ala.
private struct CompactAccessory: View {
    let activity: LiveActivity
    var onStop: (() -> Void)? = nil

    var body: some View {
        Group {
            switch activity.accessory {
            case .none:
                EmptyView()
            case .text(let text):
                Text(text)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(activity.tint)
            case .progress(let value):
                ZStack {
                    Circle().stroke(activity.tint.opacity(0.25), lineWidth: 2)
                    Circle()
                        .trim(from: 0, to: min(max(value, 0), 1))
                        .stroke(activity.tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 14, height: 14)
            case .symbol(let name):
                Image(systemName: name)
                    .foregroundStyle(activity.tint)
                    .contentTransition(.symbolEffect(.replace))
            case .waveform:
                Image(systemName: "waveform")
                    .foregroundStyle(activity.tint)
            case .countdown(let end):
                CountdownLabel(end: end)
                    .foregroundStyle(activity.tint)
            case .stopwatch(let start):
                Text(start, style: .timer)
                    .monospacedDigit()
                    .foregroundStyle(activity.tint)
                    .multilineTextAlignment(.center)
            case .stopButton:
                StopRingButton(size: 22) { onStop?() }
            }
        }
        .font(.system(size: 11, weight: .semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .padding(.horizontal, 3)
    }
}

/// Bolla della seconda attività, staccata a destra dell'isola come nella Dynamic Island.
/// Con un conto alla rovescia si allunga a capsula e mostra il tempo rimasto; il contorno si
/// svuota seguendo il tempo. Il tocco porta l'attività in primo piano nell'isola.
private struct SecondaryActivityBubble: View {
    let activity: LiveActivity
    let diameter: CGFloat
    let width: CGFloat
    let pixelWidth: CGFloat
    let isSuspended: Bool
    let onTap: () -> Void
    let onStop: () -> Void

    var body: some View {
        ZStack {
            Capsule().fill(Color.black)
            Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: pixelWidth)
            if let window = activity.progressWindow {
                // Un aggiornamento al secondo, e solo mentre la bolla è a schermo.
                TimelineView(.animation(minimumInterval: 1, paused: isSuspended)) { timeline in
                    let total = window.upperBound.timeIntervalSince(window.lowerBound)
                    let remaining = max(window.upperBound.timeIntervalSince(timeline.date), 0)
                    let fraction = total > 0 ? remaining / total : 0
                    ZStack {
                    ZStack {
                        CapsuleOutline()
                            .stroke(activity.tint.opacity(0.22), lineWidth: 2.5)
                        CapsuleOutline()
                            .trim(from: 0, to: fraction)
                            .stroke(activity.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .animation(.linear(duration: 1), value: fraction)
                    }
                    .padding(3)
                    HStack(spacing: IslandLayoutResolver.bubbleSpacing) {
                        Image(systemName: activity.symbol)
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: IslandLayoutResolver.bubbleSymbolWidth)
                        RollingTime(seconds: remaining, countsDown: true)
                            .font(.system(size: IslandLayoutResolver.bubbleFontSize, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .foregroundStyle(activity.tint)
                    }
                }
            } else if activity.accessory == .stopButton {
                StopRingButton(size: diameter - 6, action: onStop)
            } else {
                Image(systemName: activity.symbol)
                    .font(.system(size: diameter * 0.32, weight: .semibold))
                    .foregroundStyle(activity.tint)
                    .contentTransition(.symbolEffect(.replace))
            }
        }
        .frame(width: width, height: diameter)
        .contentShape(Capsule())
        .onTapGesture(perform: onTap)
        .help("Mostra nell'isola")
    }
}

/// Bolla trascinabile: portandola sopra l'isola e rilasciando si chiude (rimpicciolendosi dentro
/// il notch); rilasciata prima torna al suo posto con una molla. Il clic resta alla bolla.
private struct DraggableBubble<Content: View>: View {
    let distanceToIsland: CGFloat
    let reducedEffects: Bool
    @ViewBuilder let content: Content
    let onDismiss: () -> Void

    @State private var offset: CGFloat = 0
    @State private var isClosing = false

    var body: some View {
        // Avvicinandosi all'isola la bolla si rimpicciolisce, come "risucchiata" dal notch.
        let progress = min(max(-offset / max(distanceToIsland + 20, 1), 0), 1)
        content
            .scaleEffect(isClosing ? 0.2 : 1 - 0.25 * progress)
            .opacity(isClosing ? 0 : 1 - 0.3 * progress)
            .offset(x: offset)
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { value in
                        offset = min(value.translation.width, 12)
                    }
                    .onEnded { value in
                        if value.translation.width < -(distanceToIsland + 6) {
                            withAnimation(.smooth(duration: 0.25)) {
                                offset = -(distanceToIsland + 24)
                                isClosing = true
                            } completion: {
                                onDismiss()
                            }
                        } else {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) { offset = 0 }
                        }
                    }
            )
            .help("Clic: porta nell'isola · Trascina nel notch: chiudi")
    }
}

/// Contorno di una capsula che parte dal centro del bordo superiore e gira in senso orario:
/// accorciandolo con `trim` si svuota come l'anello di un timer.
struct CapsuleOutline: Shape {
    func path(in rect: CGRect) -> Path {
        let radius = min(rect.width, rect.height) / 2
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - radius, y: rect.minY))
        path.addArc(center: CGPoint(x: rect.maxX - radius, y: rect.midY), radius: radius,
                    startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
        path.addLine(to: CGPoint(x: rect.minX + radius, y: rect.maxY))
        path.addArc(center: CGPoint(x: rect.minX + radius, y: rect.midY), radius: radius,
                    startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
        path.closeSubpath()
        return path
    }
}

/// Tempo "m:ss" (o "h:mm:ss") con le cifre che scorrono come negli orologi Apple: la cifra
/// nuova cade dall'alto mentre la vecchia esce in basso (`numericText`).
struct RollingTime: View {
    let seconds: TimeInterval
    var countsDown = true
    var prefix = ""

    var body: some View {
        let whole = Int(seconds.rounded(countsDown ? .up : .down))
        Text(prefix + Self.format(whole))
            .monospacedDigit()
            .contentTransition(.numericText(countsDown: true))
            .animation(.snappy(duration: 0.32), value: whole)
    }

    static func format(_ total: Int) -> String {
        RollingTimeFormat.format(total)
    }
}

/// Conto alla rovescia che si aggiorna una volta al secondo, solo mentre è a schermo.
struct CountdownLabel: View {
    let end: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            RollingTime(seconds: max(end.timeIntervalSince(timeline.date), 0))
        }
    }
}

/// Waveform della riproduzione che in hover cede il posto, in dissolvenza incrociata, a Play / Pausa.
private struct WaveformPlayPauseControl: View {
    let isPlaying: Bool
    let tint: Color
    let showsWaveform: Bool
    let frameRate: Double
    let toggle: () -> Void

    @State private var isHovering = false

    var body: some View {
        ZStack {
            Group {
                if showsWaveform {
                    LiveWaveformView(tint: tint, barCount: 4, isPlaying: isPlaying, frameRate: frameRate)
                        .frame(width: 16, height: 12)
                } else {
                    // Risparmio energetico: icona statica, nessuna animazione continua.
                    Image(systemName: isPlaying ? "waveform" : "pause.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tint)
                }
            }
            .opacity(isHovering ? 0 : 1)

            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 12, weight: .bold))
                .contentTransition(.symbolEffect(.replace))
                .opacity(isHovering ? 1 : 0)
        }
        .frame(width: 24, height: 20)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .animation(.easeInOut(duration: 0.18), value: isHovering)
        .onTapGesture(perform: toggle)
        .help(isPlaying ? "Pausa" : "Riproduci")
    }
}

// MARK: - Copertina con flip 3D

/// Al cambio brano la copertina ruota sull'asse Y: a 90° (di taglio) si scambia l'immagine e la
/// rotazione si completa con la molla `spring(response: 0.38, dampingFraction: 0.82)`.
struct FlippingArtwork: View {
    let artwork: ArtworkImage?
    let size: CGFloat
    let cornerRadius: CGFloat
    let flipEnabled: Bool

    @State private var displayed: ArtworkImage?
    @State private var angle: Double = 0

    var body: some View {
        ArtworkTile(artwork: displayed ?? artwork, size: size, cornerRadius: cornerRadius)
            .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.55)
            .onAppear { displayed = artwork }
            .onChange(of: artwork?.id) { flip() }
    }

    private func flip() {
        guard flipEnabled, displayed != nil, artwork != nil else {
            displayed = artwork
            return
        }
        withAnimation(.easeIn(duration: 0.16)) {
            angle = 90
        } completion: {
            var swap = Transaction()
            swap.disablesAnimations = true
            withTransaction(swap) {
                displayed = artwork
                angle = -90
            }
            withAnimation(NotchSpring.artworkFlip) {
                angle = 0
            }
        }
    }
}

struct ArtworkTile: View {
    let artwork: ArtworkImage?
    let size: CGFloat
    let cornerRadius: CGFloat

    var body: some View {
        Group {
            if let artwork {
                Image(nsImage: artwork.image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.38, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.4))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.white.opacity(0.08))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

// MARK: - Testo scorrevole

/// Marquee continuo da destra verso sinistra. Si anima solo se il testo non entra nello spazio,
/// a 24–30 fps, e si ferma quando non è visibile.
struct MarqueeText: View {
    let text: String
    let frameRate: Double
    let isActive: Bool

    @State private var textWidth: CGFloat = 0

    private let gap: CGFloat = 36
    private let speed: Double = 26

    var body: some View {
        GeometryReader { proxy in
            let available = proxy.size.width
            let scrolls = textWidth > available
            TimelineView(.animation(minimumInterval: 1 / max(frameRate, 1), paused: !isActive || !scrolls)) { timeline in
                let cycle = Double(textWidth + gap)
                let offset = scrolls && cycle > 0
                    ? -CGFloat((timeline.date.timeIntervalSinceReferenceDate * speed).truncatingRemainder(dividingBy: cycle))
                    : 0
                HStack(spacing: gap) {
                    label
                    if scrolls { label }
                }
                .offset(x: offset)
                .frame(width: available, alignment: scrolls ? .leading : .center)
            }
        }
        .clipped()
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.06),
                    .init(color: .black, location: 0.94),
                    .init(color: .clear, location: 1)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
    }

    private var label: some View {
        Text(text)
            .lineLimit(1)
            .fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
    }
}

// MARK: - HUD

private struct HUDContentView: View {
    let model: NotchViewModel
    let payload: HUDPayload
    let centerGap: CGFloat
    let preferences: NotchPreferences
    let reducedEffects: Bool
    let controls: SystemControls

    private var fill: Color {
        if case .battery = payload.kind { return payload.tint }
        return NotchPalette.fill(preferences)
    }

    /// "Scala con il livello": l'icona cresce con il valore (0,8× → 1,1×).
    private var symbolScale: CGFloat {
        guard preferences.hudSymbolSizing == .scale, payload.kind.style == .level else { return 1 }
        return 0.8 + 0.3 * CGFloat(payload.isMuted ? 0 : payload.level)
    }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: payload.symbolName)
                    .font(.system(size: isBattery ? 15 : 13, weight: .semibold))
                    .symbolRenderingMode(isBattery ? .hierarchical : .monochrome)
                    .foregroundStyle(payload.isMuted ? .white.opacity(0.5) : payload.tint)
                    .contentTransition(.symbolEffect(.replace))
                    // Batteria: piccolo rimbalzo all'arrivo, come l'avviso di carica di iPhone.
                    .symbolEffect(.bounce.up, options: .nonRepeating, value: isBattery || payload.kind == .capsLock ? "\(payload.kind)\(payload.isActive)" : "")
                    .scaleEffect(symbolScale)
                    .animation(NotchSpring.level(reduced: reducedEffects), value: symbolScale)
                if !preferences.hudHideLabel, payload.kind.style != .status {
                    Text(payload.statusText)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if centerGap > 0 {
                Color.clear.frame(width: centerGap)
            }

            trailing
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 9)
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder
    private var trailing: some View {
        switch payload.kind.style {
        case .level:
            HStack(spacing: 5) {
                CompactLevelBar(
                    level: payload.isMuted ? 0 : payload.level,
                    tint: fill,
                    reducedEffects: reducedEffects,
                    onScrub: scrubHandler
                )
                .frame(width: barWidth, height: 12)
                if preferences.hudShowPercentage {
                    percent
                }
            }
        case .levelWithPercent:
            // Ala stretta: percentuale oppure, se nascosta, la barra.
            if isBatteryPercentHidden {
                CompactLevelBar(level: payload.level, tint: fill, reducedEffects: reducedEffects, onScrub: nil)
                    .frame(width: 22, height: 12)
            } else {
                Text(payload.percentText)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(fill)
            }
        case .status:
            // Come l'indicatore di privacy di macOS: pallino arancione se in uso, grigio se spento.
            Circle()
                .fill(statusDotColor)
                .frame(width: 7, height: 7)
                .help(payload.statusText)
        }
    }

    private var percent: some View {
        Text(payload.percentText)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .contentTransition(.numericText(countsDown: true))
            .animation(.snappy(duration: 0.25), value: payload.percentText)
            .foregroundStyle(.white.opacity(0.8))
    }

    private var statusDotColor: Color {
        guard payload.isActive, !payload.isMuted else { return .white.opacity(0.35) }
        return payload.kind == .capsLock ? HUDPayload.capsLockBlue : .orange
    }

    private var isBattery: Bool {
        if case .battery = payload.kind { return true }
        return false
    }

    /// Il volume ha ali più larghe e una barra lunga; gli altri livelli restano compatti.
    private var barWidth: CGFloat {
        guard IslandLayoutResolver.isWideLevel(payload.kind) else { return 24 }
        let available = IslandLayoutResolver.volumeWingWidth - 12
        return preferences.hudShowPercentage ? available - 31 : available
    }

    private var isBatteryPercentHidden: Bool {
        if case .battery = payload.kind { return preferences.hideBatteryPercentage }
        return false
    }

    /// Volume e luminosità si regolano trascinando direttamente la barra dell'HUD.
    private var scrubHandler: ((Double) -> Void)? {
        switch payload.kind {
        case .volume where controls.supportsVolume:
            return { value in
                controls.setVolume(value)
                model.extendHUD()
            }
        case .brightness where controls.supportsBrightness:
            return { value in
                controls.setBrightness(value)
                model.showHUD(kind: .brightness, level: value)
            }
        default:
            return nil
        }
    }
}

/// Colore dei riempimenti (barre, slider, avanzamento): bianco o accento di sistema.
enum NotchPalette {
    @MainActor
    static func fill(_ preferences: NotchPreferences) -> Color {
        preferences.useAccentColor || preferences.hudBarStyle == .accent ? Color.accentColor : .white
    }
}

/// Barra di livello sottile; se `onScrub` è presente diventa uno slider trascinabile.
struct CompactLevelBar: View {
    let level: Double
    let tint: Color
    let reducedEffects: Bool
    let onScrub: ((Double) -> Void)?

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18))
                Capsule()
                    .fill(tint)
                    .frame(width: max(4, proxy.size.width * min(max(level, 0), 1)))
                    .opacity(level > 0 ? 1 : 0)
            }
            .frame(height: 4)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { value in
                    onScrub?(min(max(value.location.x / max(proxy.size.width, 1), 0), 1))
                },
                including: onScrub == nil ? .none : .all
            )
        }
        .animation(NotchSpring.level(reduced: reducedEffects), value: level)
    }
}

/// Slider compatto con icona, usato per volume e luminosità nella vista espansa.
struct CompactSlider: View {
    let symbol: String
    let value: Double
    var tint: Color = .white
    let onChange: (Double) -> Void

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
                .frame(width: 12)
            CompactLevelBar(level: value, tint: tint, reducedEffects: false, onScrub: onChange)
                .frame(width: 64, height: 12)
        }
    }
}

// MARK: - Vista espansa (un widget alla volta)

/// Un solo widget, senza barra di tab: si passa al successivo con lo swipe giù o la rotella.
/// Il contenuto parte subito sotto il notch e ha la dimensione dichiarata dal widget.
///
/// Lo scorrimento tra widget è disegnato a mano (due viste e un avanzamento animato dal modello):
/// il nuovo widget sale dal basso mentre il precedente esce verso l'alto, entrambi visibili.
private struct ExpandedView: View {
    let model: NotchViewModel
    let geometry: NotchGeometry
    let reducedEffects: Bool
    let tabPosition: TabIndicatorPosition

    var body: some View {
        let slide = model.moduleSlide
        let outgoing = model.outgoingModuleID.flatMap { id in model.modules.first { $0.id == id } }
        ZStack(alignment: .top) {
            if let outgoing {
                let size = outgoing.contentSize()
                outgoing.content()
                    .id(outgoing.id)
                    .frame(width: size.width, height: size.height, alignment: .topLeading)
                    .offset(y: -slide * (size.height + 24))
                    .opacity(1 - slide)
            }
            if let module = model.selectedModule {
                let size = module.contentSize()
                module.content()
                    .id(module.id)
                    .frame(width: size.width, height: size.height, alignment: .topLeading)
                    .offset(y: outgoing == nil ? 0 : (1 - slide) * (size.height + 24))
                    .opacity(outgoing == nil ? 1 : slide)
                    .transition(.identity)
            } else {
                Text("Nessun widget attivo")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.top, IslandLayoutResolver.topInset(for: geometry))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: tabPosition == .right ? .topTrailing : .topLeading) {
            if model.modules.count > 1, tabPosition != .hidden {
                switch tabPosition {
                case .left, .right:
                    ModuleIndicatorColumn(model: model, reducedEffects: reducedEffects, axis: .vertical, slideEdge: tabPosition == .right ? 4 : -4)
                        .frame(width: IslandLayoutResolver.contentHorizontalPadding, height: model.expandedContentSize.height)
                        .padding(.top, IslandLayoutResolver.topInset(for: geometry))
                case .top:
                    // In alto, nella fascia accanto al notch fisico: con il notch le icone si dividono
                    // ai due lati (metà a sinistra, metà a destra), così nessuna finisce sotto la fotocamera.
                    let count = model.modules.count
                    let split = geometry.obscuredCenterWidth > 0 ? (count + 1) / 2 : count
                    let bandHeight = max(geometry.obscuredTopHeight, IslandLayoutResolver.topInset(for: geometry))
                    HStack(spacing: 0) {
                        ModuleIndicatorColumn(model: model, reducedEffects: reducedEffects, axis: .horizontal, slideEdge: -4, range: 0..<split)
                        Spacer(minLength: 0)
                        if split < count {
                            ModuleIndicatorColumn(model: model, reducedEffects: reducedEffects, axis: .horizontal, slideEdge: -4, range: split..<count)
                        }
                    }
                    .frame(height: bandHeight)
                    .padding(.horizontal, IslandLayoutResolver.contentHorizontalPadding - 2)
                case .hidden:
                    EmptyView()
                }
            }
        }
        .clipped()
    }
}

/// Icone dei widget (a sinistra, a destra o in alto, dalle preferenze), come gli indicatori di
/// pagina del Centro di Controllo di iPhone: grigie, quella attuale bianca e più grande.
/// Compaiono cambiando widget o passando il cursore sopra; un clic porta direttamente a quel widget.
private struct ModuleIndicatorColumn: View {
    let model: NotchViewModel
    let reducedEffects: Bool
    let axis: Axis
    /// Spostamento mentre sono nascoste (entrano scivolando dal bordo).
    let slideEdge: CGFloat
    /// Sottoinsieme delle icone (in alto sono divise ai due lati del notch).
    var range: Range<Int>? = nil

    var body: some View {
        let visible = model.isModuleIndicatorVisible
        let selected = model.selectedModule?.id
        let layout = axis == .vertical
            ? AnyLayout(VStackLayout(spacing: 9))
            : AnyLayout(HStackLayout(spacing: 4))
        let all = model.modules
        let shown = range.map { Array(all[$0.clamped(to: all.indices)]) } ?? all
        layout {
            ForEach(shown) { module in
                let isSelected = module.id == selected
                Image(systemName: module.systemImage)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white.opacity(isSelected ? 1 : 0.38))
                    .scaleEffect(isSelected ? 1.18 : 1)
                    .frame(width: axis == .vertical ? IslandLayoutResolver.contentHorizontalPadding : 16, height: 12)
                    .contentShape(Rectangle())
                    .onTapGesture { model.jumpToModule(id: module.id) }
                    .help(module.title)
            }
        }
        .opacity(visible ? 1 : 0)
        .offset(
            x: visible || reducedEffects || axis == .horizontal ? 0 : slideEdge,
            y: visible || reducedEffects || axis == .vertical ? 0 : slideEdge
        )
        .frame(maxWidth: axis == .vertical ? .infinity : nil, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { model.setHoveringModuleIndicator($0) }
        .animation(.spring(response: 0.3, dampingFraction: 0.86), value: selected)
        .animation(.easeOut(duration: 0.2), value: visible)
    }
}
