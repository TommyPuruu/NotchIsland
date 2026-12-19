import AppKit
import Darwin
import Observation
import OSLog
import SwiftUI
import WidgetKit

// MARK: - Spazio SkyLight sopra la Lock Screen

/// La schermata di blocco è uno spazio di sistema separato: una finestra normale, anche al livello
/// `CGShieldingWindowLevel`, resta sotto. Si crea quindi uno spazio SkyLight privato con
/// livello assoluto elevato e vi si sposta la finestra. Se i simboli non esistono si ricade sul
/// solo livello finestra (l'overlay sarà visibile sopra il salvaschermo ma non sulla Lock Screen).
@MainActor
final class LockScreenSpace {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias SpaceCreate = @convention(c) (Int32, Int32, Int32) -> UInt64
    private typealias SpaceDestroy = @convention(c) (Int32, UInt64) -> Int32
    private typealias SetAbsoluteLevel = @convention(c) (Int32, UInt64, Int32) -> Int32
    private typealias ShowSpaces = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindows = @convention(c) (Int32, UInt64, CFArray, Int32) -> Int32
    private typealias RemoveWindows = @convention(c) (Int32, CFArray, CFArray) -> Int32

    private let connection: Int32?
    private let create: SpaceCreate?
    private let destroy: SpaceDestroy?
    private let setLevel: SetAbsoluteLevel?
    private let show: ShowSpaces?
    private let add: AddWindows?
    private let remove: RemoveWindows?
    private var space: UInt64?

    init() {
        let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            handle.flatMap { dlsym($0, name) }.map { unsafeBitCast($0, to: type) }
        }
        connection = symbol("SLSMainConnectionID", as: MainConnection.self)?()
        create = symbol("SLSSpaceCreate", as: SpaceCreate.self)
        destroy = symbol("SLSSpaceDestroy", as: SpaceDestroy.self)
        setLevel = symbol("SLSSpaceSetAbsoluteLevel", as: SetAbsoluteLevel.self)
        show = symbol("SLSShowSpaces", as: ShowSpaces.self)
        add = symbol("SLSSpaceAddWindowsAndRemoveFromSpaces", as: AddWindows.self)
        remove = symbol("SLSRemoveWindowsFromSpaces", as: RemoveWindows.self)
    }

    var isAvailable: Bool {
        connection != nil && create != nil && setLevel != nil && show != nil && add != nil
    }

    func attach(_ window: NSWindow) {
        guard isAvailable, let connection, let create, let setLevel, let show, let add else { return }
        let space = self.space ?? create(connection, 1, 0)
        self.space = space
        _ = setLevel(connection, space, 400)
        _ = show(connection, [NSNumber(value: space)] as CFArray)
        _ = add(connection, space, [NSNumber(value: window.windowNumber)] as CFArray, 7)
    }

    func detach(_ window: NSWindow) {
        guard let connection, let space else { return }
        _ = remove?(connection, [NSNumber(value: window.windowNumber)] as CFArray, [NSNumber(value: space)] as CFArray)
    }

    func tearDown() {
        guard let connection, let space else { return }
        _ = destroy?(connection, space)
        self.space = nil
    }
}

// MARK: - Stato condiviso dalle viste

@MainActor
@Observable
final class LockScreenState {
    /// Allo sblocco il lucchetto si apre (con un piccolo rimbalzo)…
    var isUnlocking = false
    /// …poi la pillola si restringe fino al notch e lascia il posto all'isola.
    var isCollapsing = false
    /// I widget si nascondono dopo la "durata inattività" per non restare accesi sulla Lock Screen.
    var widgetsVisible = true
}

// MARK: - Controller

/// Sulla schermata di blocco: la pillola dell'isola con il lucchetto, attaccata al notch, e sotto
/// l'orologio di sistema i widget scelti. Non mostra mai notifiche, eventi o file.
@MainActor
final class LockScreenOverlayController {
    private let model: NotchViewModel
    private let preferences: NotchPreferences
    private let system: SystemActivityMonitor
    private let weather: WeatherEngine
    private let focus: FocusMonitor
    private let nowPlaying: NowPlayingEngine
    private let power: PowerSourceMonitor
    private let controls: SystemControls
    private let geometryEngine = NotchGeometryEngine()
    private let space = LockScreenSpace()
    private let state = LockScreenState()

    private var islandPanel: NSPanel?
    private var widgetsPanel: NSPanel?
    private var isShowing = false
    private var isRunning = false
    private var idleTask: Task<Void, Never>?
    private var unlockTask: Task<Void, Never>?

    static let widgetsSize = CGSize(width: 760, height: 274)
    /// Distanza del player dal bordo inferiore: appena sopra l'immagine del profilo della
    /// schermata di blocco.
    static let widgetsBottomInset: CGFloat = 250
    static let lockWingWidth: CGFloat = 40

    init(
        model: NotchViewModel,
        preferences: NotchPreferences,
        system: SystemActivityMonitor,
        weather: WeatherEngine,
        focus: FocusMonitor,
        nowPlaying: NowPlayingEngine,
        power: PowerSourceMonitor,
        controls: SystemControls
    ) {
        self.model = model
        self.preferences = preferences
        self.system = system
        self.weather = weather
        self.focus = focus
        self.nowPlaying = nowPlaying
        self.power = power
        self.controls = controls
    }

    private var layoutTokens: [(NotificationCenter, NSObjectProtocol)] = []

    func start() {
        isRunning = true
        rememberScreen()
        let pairs: [(NotificationCenter, Notification.Name)] = [
            (NotificationCenter.default, NSApplication.didChangeScreenParametersNotification),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.screensDidWakeNotification)
        ]
        for (center, name) in pairs {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleRelayout() }
            }
            layoutTokens.append((center, token))
        }
        observe()
    }

    /// Schermo riacceso o display cambiato mentre il Mac è bloccato: si ricontrolla la posizione.
    private func scheduleRelayout() {
        rememberScreen()
        guard isShowing, system.isSessionLocked, !system.areScreensAsleep, !state.isUnlocking else { return }
        startPlacement()
    }

    func stop() {
        isRunning = false
        placementTask?.cancel()
        for (center, token) in layoutTokens { center.removeObserver(token) }
        layoutTokens.removeAll()
        idleTask?.cancel()
        unlockTask?.cancel()
        hide()
        space.tearDown()
    }

    private func observe() {
        guard isRunning else { return }
        if system.areScreensAsleep { needsCarefulReveal = true }
        withObservationTracking {
            let shouldShow = preferences.lockScreenEnabled && system.isSessionLocked && !system.areScreensAsleep
            if shouldShow {
                show()
            } else if isShowing, !system.isSessionLocked, !system.areScreensAsleep {
                unlock()
            } else if system.isSessionLocked, system.areScreensAsleep {
                // Schermo spento ma Mac ancora bloccato: le finestre restano pronte (solo nascoste),
                // così alla riaccensione ricompaiono identiche, senza ricostruirle né animarle.
                suspend()
            } else if !shouldShow {
                hide()
            }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
    }

    private func show() {
        // Dopo una riaccensione lo schermo integrato può mancare per qualche istante: ci pensa il
        // controllo di posizione, che aspetta che torni.
        guard let placement = currentPlacement() ?? lastPlacement else { return }
        unlockTask?.cancel()
        // Stato iniziale senza animazioni: alla riaccensione dello schermo i widget devono
        // comparire già fermi al loro posto, non rifare dissolvenze o rimbalzi.
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            state.isUnlocking = false
            state.isCollapsing = false
            state.widgetsVisible = true
        }
        // L'isola resta a riposo sotto il lucchetto fino alla fine dell'animazione di sblocco.
        model.holdReveal()

        let island = islandPanel ?? makePanel(frame: placement.island, content: LockIslandView(
            state: state,
            layout: placement.layout,
            geometry: placement.geometry
        ))
        islandPanel = island
        let widgets = widgetsPanel ?? makePanel(frame: placement.widgets, content: LockScreenWidgetsView(
            state: state,
            preferences: preferences,
            weather: weather,
            focus: focus,
            nowPlaying: nowPlaying,
            power: power,
            controls: controls
        ))
        widgetsPanel = widgets

        for panel in [island, widgets] {
            if needsCarefulReveal { panel.alphaValue = 0 }
            panel.setFrame(panel === island ? placement.island : placement.widgets, display: true)
            panel.orderFrontRegardless()
            space.attach(panel)
        }
        isShowing = true
        if needsCarefulReveal {
            startPlacement()
        } else {
            setPanelsVisible(true, animated: false)
        }
        scheduleIdleHide()
    }

    // MARK: Posizione verificata
    //
    // Alla riaccensione dopo una pausa lunga macOS comunica le dimensioni dello schermo a più
    // riprese e può spostare le finestre per conto suo: la pillola si vedeva in basso e poi saltava
    // al suo posto. Ora resta trasparente finché la posizione *reale* (quella del window server, non
    // quella che AppKit crede di avere) non coincide con quella giusta, ed è di nuovo nascosta
    // all'istante se qualcosa la sposta nei secondi successivi.

    private struct Placement: Equatable {
        let geometry: NotchGeometry
        let layout: IslandLayout
        let island: CGRect
        let widgets: CGRect
    }

    /// Vero dopo uno spegnimento dello schermo: la prossima comparsa va verificata.
    private var needsCarefulReveal = false
    /// Posizione valida più recente, e misura dello schermo integrato vista a Mac sbloccato.
    private var lastPlacement: Placement?
    private var knownScreenFrame: CGRect?
    private var placementTask: Task<Void, Never>?
    private static let logger = Logger(subsystem: "app.notchisland.NotchIsland", category: "lockscreen")

    private func rememberScreen() {
        guard !system.isSessionLocked, !system.areScreensAsleep,
              let screen = NSScreen.screens.first(where: \.isBuiltIn), Self.isSettled(screen)
        else { return }
        knownScreenFrame = screen.frame
    }

    /// Le misure di AppKit coincidono con quelle del display: subito dopo il risveglio possono
    /// essere ancora quelle vecchie.
    private static func isSettled(_ screen: NSScreen) -> Bool {
        let display = CGDisplayBounds(screen.displayID)
        return display.width > 0 && abs(display.width - screen.frame.width) < 1 && abs(display.height - screen.frame.height) < 1
    }

    private func currentPlacement(allowsFallback: Bool = true) -> Placement? {
        // Solo sullo schermo integrato (quello con il notch), e solo se ha dimensioni valide.
        let builtIn = NSScreen.screens.first(where: \.isBuiltIn)
        guard let screen = builtIn ?? (allowsFallback ? NSScreen.main : nil),
              screen.frame.width > 0, screen.frame.height > 0
        else { return nil }
        let geometry = geometryEngine.geometry(for: screen, preferences: preferences)
        let layout = IslandLayout(
            bodySize: CGSize(width: geometry.restingSize.width + 2 * Self.lockWingWidth, height: geometry.restingSize.height),
            topCurvature: geometry.restingTopCurvature,
            bottomRadius: geometry.restingBottomRadius
        )
        let size = Self.widgetsSize
        return Placement(
            geometry: geometry,
            layout: layout,
            island: geometry.islandScreenFrame(for: layout),
            widgets: CGRect(
                x: (screen.frame.midX - size.width / 2).rounded(),
                y: screen.frame.minY + Self.widgetsBottomInset,
                width: size.width,
                height: size.height
            )
        )
    }

    /// Controlla (e corregge) la posizione per 3 secondi dopo una riaccensione, poi si ferma.
    private func startPlacement() {
        placementTask?.cancel()
        placementTask = Task { [weak self] in
            let clock = ContinuousClock()
            let start = clock.now
            var previous: Placement?
            var stableChecks = 0
            var isRevealed = (self?.islandPanel?.alphaValue ?? 0) > 0
            while !Task.isCancelled, let self, self.isShowing, !self.state.isUnlocking {
                let elapsed = start.duration(to: clock.now)
                let isLate = elapsed > .milliseconds(2500)
                let placement = self.currentPlacement(allowsFallback: self.knownScreenFrame == nil || isLate)
                let isPlaced = placement.map { self.apply($0) } ?? false
                stableChecks = isPlaced && placement == previous ? stableChecks + 1 : 0
                previous = placement

                if isRevealed, !isPlaced {
                    Self.logger.notice("pillola spostata dal sistema: nascosta e ricollocata")
                    self.setPanelsVisible(false, animated: false)
                    isRevealed = false
                } else if !isRevealed, let placement {
                    // Stesso schermo di prima del blocco: bastano due letture uguali. Misura mai
                    // vista: si aspetta che resti ferma più a lungo.
                    let isKnown = placement.geometry.screenFrame == self.knownScreenFrame
                    if stableChecks >= (isKnown ? 2 : 10) || isLate {
                        Self.logger.notice("pillola mostrata dopo \(elapsed.description, privacy: .public), in posizione: \(isPlaced, privacy: .public)")
                        self.setPanelsVisible(true, animated: true)
                        self.needsCarefulReveal = false
                        isRevealed = true
                    }
                }
                if isRevealed, elapsed > .seconds(3) { return }
                try? await Task.sleep(for: .milliseconds(isRevealed ? 100 : 40))
            }
        }
    }

    /// Porta le finestre al loro posto; vero se il window server conferma che ci sono già.
    private func apply(_ placement: Placement) -> Bool {
        guard let islandPanel, let widgetsPanel else { return false }
        lastPlacement = placement
        let screen = placement.geometry.screenFrame
        let display = CGDisplayBounds(placement.geometry.displayID)
        guard display.width > 0, abs(display.width - screen.width) < 1, abs(display.height - screen.height) < 1 else { return false }
        var isPlaced = true
        for (panel, frame) in [(islandPanel, placement.island), (widgetsPanel, placement.widgets)] {
            // Coordinate del window server: origine in alto a sinistra.
            let expected = CGPoint(x: display.minX + frame.minX - screen.minX, y: display.minY + screen.maxY - frame.maxY)
            let actual = Self.serverOrigin(of: panel)
            let isRight = actual.map { abs($0.x - expected.x) < 1.5 && abs($0.y - expected.y) < 1.5 } ?? true
            if isRight, abs(panel.frame.minX - frame.minX) < 1.5, abs(panel.frame.minY - frame.minY) < 1.5 { continue }
            isPlaced = false
            // Se AppKit crede che la finestra sia già lì, `setFrame` non farebbe nulla: la si sposta
            // di un punto e poi al posto giusto, così il comando arriva davvero.
            panel.setFrameOrigin(CGPoint(x: frame.minX, y: frame.minY - 1))
            panel.setFrame(frame, display: true)
        }
        return isPlaced
    }

    private static func serverOrigin(of panel: NSPanel) -> CGPoint? {
        guard let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(panel.windowNumber)) as? [[String: Any]],
              let bounds = list.first?[kCGWindowBounds as String] as? NSDictionary
        else { return nil }
        return CGRect(dictionaryRepresentation: bounds)?.origin
    }

    private func setPanelsVisible(_ visible: Bool, animated: Bool) {
        let panels = [islandPanel, widgetsPanel].compactMap { $0 }
        guard animated else {
            for panel in panels { panel.alphaValue = visible ? 1 : 0 }
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            for panel in panels { panel.animator().alphaValue = visible ? 1 : 0 }
        }
    }

    #if DEBUG
    /// Simula il difetto: la pillola finisce in basso come dopo una riaccensione.
    func debugMisplace() {
        islandPanel?.setFrameOrigin(CGPoint(x: 300, y: 300))
        startPlacement()
    }
    #endif

    private var previewTask: Task<Void, Never>?

    /// Anteprima dalle Impostazioni: mostra pillola e widget sul desktop per qualche secondo.
    func preview() {
        guard !system.isSessionLocked else { return }
        previewTask?.cancel()
        show()
        // In anteprima l'isola continua a mostrare le sue attività.
        model.releaseReveal()
        widgetsPanel?.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            widgetsPanel?.animator().alphaValue = 1
        }
        previewTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, let self, !self.system.isSessionLocked else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                self.widgetsPanel?.animator().alphaValue = 0
            } completionHandler: {
                MainActor.assumeIsolated {
                    guard !self.system.isSessionLocked else { return }
                    self.hide()
                    self.widgetsPanel?.alphaValue = 1
                }
            }
        }
    }

    /// Un solo risveglio programmato: dopo la durata di inattività i widget sfumano.
    private func scheduleIdleHide() {
        idleTask?.cancel()
        let minutes = preferences.lockScreenIdleMinutes
        idleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(minutes * 60))
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeOut(duration: 0.6)) {
                self.state.widgetsVisible = false
            }
        }
    }

    /// Sblocco in tre tempi, senza salti: il lucchetto si apre, la pillola si restringe fino a
    /// diventare il notch, poi l'isola fa crescere le sue attività (es. la musica) dal notch.
    private func unlock() {
        idleTask?.cancel()
        placementTask?.cancel()
        // Sbloccato prima che la pillola fosse mostrata (es. Touch ID subito): niente animazione.
        guard (islandPanel?.alphaValue ?? 0) > 0 else {
            hide()
            return
        }
        withAnimation(.snappy(duration: 0.3)) {
            state.isUnlocking = true
        }
        if preferences.playSoundOnUnlock {
            NSSound(named: NSSound.Name("Pop"))?.play()
        }
        unlockTask?.cancel()
        unlockTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(480))
            guard !Task.isCancelled, let self else { return }
            withAnimation(.smooth(duration: 0.38)) {
                self.state.isCollapsing = true
            }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self.hide()
            self.model.releaseReveal()
        }
    }

    private func suspend() {
        idleTask?.cancel()
        placementTask?.cancel()
        setPanelsVisible(false, animated: false)
        for panel in [islandPanel, widgetsPanel].compactMap({ $0 }) {
            panel.orderOut(nil)
        }
        isShowing = false
    }

    /// Le finestre vengono distrutte (non solo nascoste): una vista SwiftUI nascosta continua ad
    /// aggiornarsi (es. la barra di avanzamento della musica) e consumerebbe CPU per niente.
    /// Vengono ricreate alla prossima schermata di blocco, operazione che costa pochi millisecondi.
    private func hide() {
        placementTask?.cancel()
        for panel in [islandPanel, widgetsPanel].compactMap({ $0 }) {
            space.detach(panel)
            panel.orderOut(nil)
            panel.contentView = nil
        }
        islandPanel = nil
        widgetsPanel = nil
        isShowing = false
        state.isUnlocking = false
        state.isCollapsing = false
        // Mai lasciare l'isola bloccata a riposo (es. blocco disattivato mentre era a schermo).
        if !system.isSessionLocked {
            model.releaseReveal()
        }
    }

    private func makePanel<Content: View>(frame: CGRect, content: Content) -> NSPanel {
        let panel = LockPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = NotchWindowLayer.lockScreen.level
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        panel.canHide = false
        let hosting = NSHostingView(rootView: content.preferredColorScheme(.dark))
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        hosting.frame = CGRect(origin: .zero, size: frame.size)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        return panel
    }
}

/// AppKit può riportare una finestra "dentro" lo schermo, cioè sotto la barra dei menu: qui il frame
/// resta quello chiesto.
private final class LockPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

// MARK: - Pillola con lucchetto

private struct LockIslandView: View {
    let state: LockScreenState
    let layout: IslandLayout
    let geometry: NotchGeometry

    var body: some View {
        let shape = IslandShape(topCurvature: layout.topCurvature, bottomRadius: layout.bottomRadius, smoothing: geometry.cornerSmoothing)
        // In chiusura la forma torna larga quanto il notch fisico (orecchie comprese).
        let collapsedWidth = geometry.restingSize.width + 2 * layout.flareWidth
        GeometryReader { proxy in
            ZStack {
                shape.fill(Color.black)
                HStack {
                    Image(systemName: state.isUnlocking ? "lock.open.fill" : "lock.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .contentTransition(.symbolEffect(.replace.offUp))
                        .symbolEffect(.bounce.up, options: .nonRepeating, value: state.isUnlocking)
                        .frame(width: LockScreenOverlayController.lockWingWidth)
                    Spacer()
                }
                .padding(.leading, layout.flareWidth)
                .opacity(state.isCollapsing ? 0 : 1)
                .scaleEffect(state.isCollapsing ? 0.7 : 1, anchor: .leading)
            }
            .frame(width: state.isCollapsing ? collapsedWidth : proxy.size.width, height: proxy.size.height)
            .frame(maxWidth: .infinity)
        }
        .ignoresSafeArea()
    }
}

// MARK: - Widget

/// Widget sotto l'orologio della schermata di blocco, nello stile dei widget di iPhone: tessere
/// quadrate della stessa altezza (batteria, uscita audio, Full immersione, meteo) e una tessera
/// larga per la musica, tutte sullo stesso materiale.
private struct LockScreenWidgetsView: View {
    let state: LockScreenState
    let preferences: NotchPreferences
    let weather: WeatherEngine
    let focus: FocusMonitor
    let nowPlaying: NowPlayingEngine
    let power: PowerSourceMonitor
    let controls: SystemControls

    var body: some View {
        // Il player sta in basso al centro, subito sopra l'immagine del profilo; gli altri widget
        // in fila sopra il player, centrati su di lui.
        LockGlassContainer {
        VStack(spacing: 12) {
        Spacer(minLength: 0)
        HStack(spacing: 12) {
            if preferences.lockScreenShowsBattery, power.snapshot.hasBattery {
                card { BatteryLockWidget(snapshot: power.snapshot, hidePercentage: preferences.hideBatteryPercentage) }
            }
            if preferences.lockScreenShowsConnectivity {
                card {
                    SquareLockWidget(
                        symbol: controls.outputSymbol,
                        tint: .white,
                        value: nil,
                        caption: controls.outputName.isEmpty ? "Uscita audio" : controls.outputName
                    )
                }
            }
            if preferences.lockScreenShowsWeather, let snapshot = weather.snapshot {
                card {
                    SquareLockWidget(
                        symbol: snapshot.symbolName,
                        tint: nil,
                        value: preferences.temperatureUnit.format(celsius: snapshot.temperature),
                        caption: snapshot.condition
                    )
                }
            }
        }
            if preferences.lockScreenShowsMusic, let snapshot = nowPlaying.snapshot {
                card(wide: true) {
                    MusicLockWidget(
                        snapshot: snapshot,
                        artwork: nowPlaying.artwork,
                        showsVolume: preferences.lockScreenShowsVolume,
                        supportsShuffle: nowPlaying.supports(.toggleShuffle),
                        controls: controls
                    ) { nowPlaying.perform($0) }
                }
            }
        }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .opacity(state.widgetsVisible && !state.isUnlocking ? 1 : 0)
        .scaleEffect(state.isUnlocking ? 0.96 : 1)
        .animation(.smooth(duration: 0.35), value: state.isUnlocking)
    }

    private func card<Content: View>(wide: Bool = false, @ViewBuilder content: () -> Content) -> some View {
        // La scheda musica ha pulsanti: vetro "interattivo", che reagisce al tocco come su iOS.
        LockWidgetCard(
            style: preferences.lockScreenStyle,
            opacity: preferences.widgetOpacity,
            width: wide ? 340 : 92,
            height: wide ? 158 : 92,
            interactive: wide
        ) {
            content()
        }
    }
}

/// Tessera quadrata: icona, valore facoltativo e una didascalia.
private struct SquareLockWidget: View {
    let symbol: String
    /// `nil` = colori originali del simbolo (meteo).
    let tint: Color?
    let value: String?
    let caption: String

    var body: some View {
        VStack(spacing: 4) {
            Group {
                if let tint {
                    Image(systemName: symbol).foregroundStyle(tint)
                } else {
                    Image(systemName: symbol).symbolRenderingMode(.multicolor)
                }
            }
            .font(.system(size: value == nil ? 24 : 20, weight: .semibold))
            .frame(height: 26)
            if let value {
                Text(value)
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
            Text(caption)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
        }
    }
}

private struct BatteryLockWidget: View {
    let snapshot: PowerSourceMonitor.Snapshot
    let hidePercentage: Bool

    var body: some View {
        let charging = snapshot.isCharging || snapshot.isOnExternalPower
        let tint: Color = charging
            ? Color(red: 0.2, green: 0.84, blue: 0.29)
            : (snapshot.level <= 0.2 ? Color(red: 1, green: 0.27, blue: 0.23) : .white)
        VStack(spacing: 5) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.18), lineWidth: 4.5)
                Circle()
                    .trim(from: 0, to: min(max(snapshot.level, 0), 1))
                    .stroke(tint, style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: charging ? "bolt.fill" : "laptopcomputer")
                    .font(.system(size: charging ? 14 : 13, weight: .semibold))
                    .foregroundStyle(charging ? tint : .white)
            }
            .frame(width: 44, height: 44)
            if !hidePercentage {
                Text(snapshot.level.formatted(.percent.precision(.fractionLength(0))))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
    }
}

/// Player della schermata di blocco: copertina, titolo e artista, barra di avanzamento con i
/// tempi e una fila di controlli (casuale, indietro, play/pausa, avanti).
/// Player della schermata di blocco, come quello di iPhone: copertina e titoli in alto, barra di
/// avanzamento, poi i controlli perfettamente centrati (indietro, play/pausa, avanti) con casuale
/// e uscita audio ai lati, simmetrici, così la riga non risulta storta.
private struct MusicLockWidget: View {
    let snapshot: NowPlayingSnapshot
    let artwork: ArtworkImage?
    let showsVolume: Bool
    let supportsShuffle: Bool
    let controls: SystemControls
    let perform: (MediaCommand) -> Void

    private let sideWidth: CGFloat = 34

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                ArtworkTile(artwork: artwork, size: 52, cornerRadius: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(snapshot.title)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    Text(snapshot.artist)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(.white.opacity(0.65))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            LockProgressBar(snapshot: snapshot)
            ZStack {
                HStack(spacing: 30) {
                    button("backward.fill", size: 17) { perform(.previousTrack) }
                    button(snapshot.isPlaying ? "pause.fill" : "play.fill", size: 22) { perform(.togglePlayPause) }
                    button("forward.fill", size: 17) { perform(.nextTrack) }
                }
                HStack {
                    Group {
                        if supportsShuffle {
                            button(snapshot.isShuffling ? "shuffle.circle.fill" : "shuffle", size: 14,
                                   tint: snapshot.isShuffling ? .white : .white.opacity(0.55)) { perform(.toggleShuffle) }
                        } else {
                            Color.clear
                        }
                    }
                    .frame(width: sideWidth)
                    Spacer()
                    Image(systemName: controls.outputSymbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.55))
                        .frame(width: sideWidth)
                }
            }
            .frame(height: 26)
            if showsVolume, controls.supportsVolume {
                CompactSlider(symbol: "speaker.wave.2.fill", value: controls.isMuted ? 0 : controls.volume) {
                    controls.setVolume($0)
                }
            }
        }
        .padding(.vertical, 14)
    }

    private func button(_ symbol: String, size: CGFloat, tint: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(tint)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size + 14, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Barra di avanzamento con tempo trascorso e rimanente; si aggiorna una volta al secondo solo
/// mentre la musica suona.
private struct LockProgressBar: View {
    let snapshot: NowPlayingSnapshot

    var body: some View {
        TimelineView(.animation(minimumInterval: 1, paused: !snapshot.isPlaying)) { timeline in
            let duration = snapshot.duration ?? 0
            let elapsed = min(snapshot.elapsed(at: timeline.date), max(duration, 0))
            let fraction = duration > 0 ? elapsed / duration : 0
            HStack(spacing: 8) {
                RollingTime(seconds: elapsed, countsDown: false)
                    .frame(width: 32, alignment: .leading)
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.22))
                        Capsule()
                            .fill(Color.white)
                            .frame(width: max(4, proxy.size.width * min(max(fraction, 0), 1)))
                    }
                    .frame(height: 4)
                    .frame(maxHeight: .infinity)
                }
                .frame(height: 8)
                RollingTime(seconds: max(duration - elapsed, 0), prefix: "-")
                    .frame(width: 36, alignment: .trailing)
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.white.opacity(0.6))
        }
    }
}

/// Riquadro dei widget. Su macOS 26 e successivi usa il vero Liquid Glass di Apple
/// (`glassEffect`): Vetro = vetro normale, Trasparente = vetro chiaro, Smerigliato = vetro con una
/// leggera tinta bianca. Sui sistemi precedenti ricade sui materiali sfocati.
private struct LockWidgetCard<Content: View>: View {
    let style: LockScreenStyle
    let opacity: Double
    let width: CGFloat
    var height: CGFloat = 92
    var interactive = false
    @ViewBuilder let content: Content

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 26, style: .continuous) }

    var body: some View {
        let sized = content
            .padding(.horizontal, height > 100 ? 16 : 12)
            .frame(width: width, height: height)
        if #available(macOS 26.0, *) {
            sized
                .glassEffect(glass, in: shape)
        } else {
            sized
                .background { fallback.clipShape(shape) }
                .overlay(shape.strokeBorder(Color.white.opacity(style == .clear ? 0.3 : 0.12), lineWidth: 0.75))
        }
    }

    @available(macOS 26.0, *)
    private var glass: Glass {
        let base: Glass = switch style {
        case .glass: .regular
        case .clear: .clear
        case .frosted: .regular.tint(Color.white.opacity(0.18 + 0.2 * opacity))
        }
        return interactive ? base.interactive() : base
    }

    @ViewBuilder
    private var fallback: some View {
        switch style {
        case .glass:
            ZStack {
                VisualEffectBlur(material: .hudWindow).opacity(opacity)
                Color.white.opacity(0.06 * opacity)
            }
        case .clear:
            Color.black.opacity(0.15 * opacity)
        case .frosted:
            ZStack {
                VisualEffectBlur(material: .popover).opacity(opacity)
                Color.white.opacity(0.18 * opacity)
            }
        }
    }
}

/// Raggruppa i widget: con Liquid Glass i riquadri vicini si fondono e si separano in modo fluido.
private struct LockGlassContainer<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 14) { content }
        } else {
            content
        }
    }
}

// MARK: - Pubblicazione dati per WidgetKit

/// Scrive lo stato sintetico nell'App Group e ricarica le timeline solo quando il contenuto cambia.
/// Riceve i comandi dei pulsanti interattivi del widget via notifica distribuita.
@MainActor
final class WidgetSnapshotPublisher {
    private let preferences: NotchPreferences
    private let weather: WeatherEngine
    private let calendar: CalendarEngine
    private let focus: FocusMonitor
    private let nowPlaying: NowPlayingEngine
    private var last: WidgetSnapshot?
    private var commandToken: NSObjectProtocol?
    private var isRunning = false

    init(
        preferences: NotchPreferences,
        weather: WeatherEngine,
        calendar: CalendarEngine,
        focus: FocusMonitor,
        nowPlaying: NowPlayingEngine
    ) {
        self.preferences = preferences
        self.weather = weather
        self.calendar = calendar
        self.focus = focus
        self.nowPlaying = nowPlaying
        last = WidgetSnapshot.load()
    }

    func start() {
        isRunning = true
        commandToken = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(WidgetSnapshot.commandNotification),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let raw = notification.object as? String
            MainActor.assumeIsolated {
                guard let raw, let command = WidgetSnapshot.Command(rawValue: raw) else { return }
                switch command {
                case .togglePlayPause: self?.nowPlaying.perform(.togglePlayPause)
                case .nextTrack: self?.nowPlaying.perform(.nextTrack)
                case .previousTrack: self?.nowPlaying.perform(.previousTrack)
                }
            }
        }
        observe()
    }

    func stop() {
        isRunning = false
        if let commandToken {
            DistributedNotificationCenter.default().removeObserver(commandToken)
        }
        commandToken = nil
    }

    private func observe() {
        guard isRunning else { return }
        let snapshot = withObservationTracking {
            makeSnapshot()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        guard !snapshot.hasSameContent(as: last) else { return }
        snapshot.save()
        last = snapshot
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func makeSnapshot() -> WidgetSnapshot {
        let weatherSnapshot = weather.snapshot.map {
            WidgetSnapshot.Weather(
                temperature: preferences.temperatureUnit.format(celsius: $0.temperature),
                symbol: $0.symbolName,
                condition: $0.condition
            )
        }
        let event = calendar.nextEvent.map {
            WidgetSnapshot.Event(title: $0.title, start: $0.start, callAvailable: $0.callURL != nil)
        }
        let media = nowPlaying.snapshot.map {
            WidgetSnapshot.Media(title: $0.title, artist: $0.artist, isPlaying: $0.isPlaying)
        }
        return WidgetSnapshot(
            weather: weatherSnapshot,
            event: event,
            media: media,
            focusName: focus.current?.name,
            opacity: preferences.widgetOpacity,
            updatedAt: .now
        )
    }
}
