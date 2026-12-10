import AppKit
import Observation
import SwiftUI

// MARK: - Livelli finestra

enum NotchWindowLayer: Sendable, Equatable {
    /// Sopra la barra dei menu.
    case standard
    /// Escalation temporanea per gli HUD: sopra menu aperti e app a tutto schermo.
    case hud
    /// Sopra la finestra di protezione della Lock Screen / salvaschermo.
    case lockScreen

    var level: NSWindow.Level {
        switch self {
        case .standard: NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        case .hud: NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        case .lockScreen: NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
        }
    }
}

// MARK: - Contesto per pannello

/// Stato locale di un pannello (un display).
@MainActor
@Observable
final class NotchPanelContext {
    var geometry: NotchGeometry
    /// Cursore sopra l'isola (da `NSTrackingArea`): usato solo per sottili variazioni di opacità.
    var isPointerInside = false

    init(geometry: NotchGeometry) {
        self.geometry = geometry
    }
}

// MARK: - Pannello

/// Pannello borderless, trasparente e non attivante: non ruba mai il focus all'app in primo piano.
final class NotchPanel: NSPanel {
    init(frame: CGRect) {
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = NotchWindowLayer.standard.level
        collectionBehavior = Self.collectionBehavior(hideInMissionControl: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Sempre `.stationary`: l'isola resta ferma al suo posto quando si clicca la scrivania per
    /// "mostrare la scrivania" (con `.transient` macOS la spostava via insieme alle finestre).
    /// L'effetto collaterale è che resta visibile anche in Mission Control, come il notch fisico.
    static func collectionBehavior(hideInMissionControl: Bool) -> NSWindow.CollectionBehavior {
        [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    }

    /// AppKit spingerebbe la finestra sotto la barra dei menu: qui il frame resta esattamente com'è.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

// MARK: - Gesture

/// Valori di un evento di scroll, copiati dall'`NSEvent` (testabili senza eventi reali).
struct ScrollSample: Sendable {
    var deltaX: CGFloat
    var deltaY: CGFloat
    var hasPreciseDeltas: Bool
    var phase: NSEvent.Phase
    var momentumPhase: NSEvent.Phase
    var isDirectionInverted: Bool
    /// Secondi dall'avvio del sistema (`NSEvent.timestamp`).
    var timestamp: TimeInterval

    init(_ event: NSEvent) {
        deltaX = event.scrollingDeltaX
        deltaY = event.scrollingDeltaY
        hasPreciseDeltas = event.hasPreciseScrollingDeltas
        phase = event.phase
        momentumPhase = event.momentumPhase
        isDirectionInverted = event.isDirectionInvertedFromDevice
        timestamp = event.timestamp
    }

    init(
        deltaX: CGFloat,
        deltaY: CGFloat,
        hasPreciseDeltas: Bool = true,
        phase: NSEvent.Phase,
        momentumPhase: NSEvent.Phase = [],
        isDirectionInverted: Bool = true,
        timestamp: TimeInterval
    ) {
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.hasPreciseDeltas = hasPreciseDeltas
        self.phase = phase
        self.momentumPhase = momentumPhase
        self.isDirectionInverted = isDirectionInverted
        self.timestamp = timestamp
    }
}

/// Converte lo scorrimento a due dita del trackpad in swipe discreti.
///
/// - Asse dominante: scatta solo se un asse supera la soglia ed è almeno 1,4 volte l'altro
///   (niente attivazioni diagonali).
/// - Una sola attivazione per gesture: dopo lo scatto il riconoscitore resta bloccato fino a
///   `phase == .ended`; in ogni caso tra due scatti passano almeno 350 ms. I dispositivi che non
///   riportano le fasi si sbloccano con il solo cooldown.
/// - L'inerzia (`momentumPhase`) viene ignorata.
struct NotchGestureRecognizer {
    static let swipeThreshold: CGFloat = 26
    static let dominanceRatio: CGFloat = 1.4
    static let cooldown: TimeInterval = 0.35
    static let pinchThreshold: CGFloat = 0.12

    private var accumulated = CGSize.zero
    private var isLocked = false
    private var lastFireTimestamp: TimeInterval = -.infinity
    private var magnification: CGFloat = 0

    mutating func process(scroll event: NSEvent) -> NotchGesture? {
        process(scroll: ScrollSample(event))
    }

    mutating func process(scroll sample: ScrollSample) -> NotchGesture? {
        guard sample.hasPreciseDeltas else {
            // Rotella del mouse: delta discreti, positivo = rotella verso l'alto.
            return sample.deltaY == 0 ? nil : .scroll(delta: sample.deltaY)
        }
        guard sample.momentumPhase.isEmpty else { return nil }

        let cooledDown = sample.timestamp - lastFireTimestamp >= Self.cooldown
        switch sample.phase {
        case .began, .mayBegin:
            accumulated = .zero
            return nil
        case .ended, .cancelled:
            accumulated = .zero
            isLocked = false
            return nil
        case .changed, []:
            if sample.phase.isEmpty, cooledDown {
                isLocked = false
            }
            guard !isLocked, cooledDown else { return nil }
            // Normalizza in "direzione delle dita", indipendentemente dallo scorrimento naturale.
            let sign: CGFloat = sample.isDirectionInverted ? 1 : -1
            accumulated.width += sample.deltaX * sign
            accumulated.height += sample.deltaY * sign
            return fireIfDominant(at: sample.timestamp)
        default:
            return nil
        }
    }

    private mutating func fireIfDominant(at timestamp: TimeInterval) -> NotchGesture? {
        let horizontal = abs(accumulated.width)
        let vertical = abs(accumulated.height)
        guard max(horizontal, vertical) >= Self.swipeThreshold else { return nil }

        let gesture: NotchGesture
        if horizontal > vertical * Self.dominanceRatio {
            gesture = .swipe(accumulated.width > 0 ? .right : .left)
        } else if vertical > horizontal * Self.dominanceRatio {
            gesture = .swipe(accumulated.height > 0 ? .down : .up)
        } else {
            // Movimento diagonale: si continua ad accumulare finché un asse non prevale.
            return nil
        }
        isLocked = true
        lastFireTimestamp = timestamp
        accumulated = .zero
        return gesture
    }

    mutating func process(magnify event: NSEvent) -> NotchGesture? {
        switch event.phase {
        case .began:
            magnification = event.magnification
            return nil
        case .changed:
            magnification += event.magnification
            return nil
        case .ended:
            let total = magnification + event.magnification
            magnification = 0
            return abs(total) >= Self.pinchThreshold ? .pinch(magnification: total) : nil
        default:
            magnification = 0
            return nil
        }
    }
}

enum NotchDropEvent {
    case entered
    case exited
    case perform([URL])
}

enum NotchPointerEvent {
    case entered
    case exited
}

/// Hosting view: primo click senza attivare l'app, pinch, drag & drop di file e una `NSTrackingArea`
/// limitata al pannello (niente monitor globali del cursore). Lo scorrimento a due dita arriva dal
/// monitor locale del controller.
final class NotchHostingView<Content: View>: NSHostingView<Content> {
    var gestureHandler: (@MainActor (NotchGesture) -> Void)?
    var dropHandler: (@MainActor (NotchDropEvent) -> Bool)?
    var pointerHandler: (@MainActor (NotchPointerEvent) -> Void)?
    /// Rettangolo dell'isola in coordinate della vista: il cursore conta solo lì, non sulle zone
    /// trasparenti del pannello.
    var trackingRectProvider: (@MainActor () -> CGRect)?
    private var recognizer = NotchGestureRecognizer()
    private var trackingArea: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        registerForDraggedTypes([.fileURL])
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let rect = trackingRectProvider?() ?? bounds
        let area = NSTrackingArea(
            rect: rect.intersection(bounds),
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        pointerHandler?(.entered)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        pointerHandler?(.exited)
    }

    override func magnify(with event: NSEvent) {
        if let gesture = recognizer.process(magnify: event) {
            gestureHandler?(gesture)
        }
    }

    /// I trascinamenti che partono dall'isola stessa (file trascinati fuori dal Tray) non vanno riaggiunti.
    private func isExternal(_ info: NSDraggingInfo) -> Bool {
        info.draggingSource == nil
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard isExternal(sender), dropHandler?(.entered) == true else { return [] }
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        isExternal(sender) && dropHandler != nil ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        _ = dropHandler?(.exited)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isExternal(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        return dropHandler?(.perform(urls)) ?? false
    }
}

// MARK: - Controller

/// Un pannello per display. Il pannello ha esattamente il frame dell'isola: si allarga subito
/// quando l'isola cresce e si restringe solo a molla conclusa, così l'animazione non viene tagliata.
@MainActor
final class NotchPanelController {
    private struct PanelEntry {
        let panel: NotchPanel
        let context: NotchPanelContext
        let hostingView: NotchHostingView<NotchContainerView>
        let backdrop: NotchBackdropWindow
    }

    private let model: NotchViewModel
    private let preferences: NotchPreferences
    private let system: SystemActivityMonitor
    private let environment: NotchContainerEnvironment
    private let geometryEngine: NotchGeometryEngine

    private var entries: [CGDirectDisplayID: PanelEntry] = [:]
    private var clickMonitor: Any?
    private var scrollMonitor: Any?
    private var scrollRecognizer = NotchGestureRecognizer()
    private var notificationTokens: [(NotificationCenter, NSObjectProtocol)] = []
    private var shrinkTask: Task<Void, Never>?
    private var currentLayer: NotchWindowLayer = .standard
    private var lastGeometrySignature: GeometrySignature?
    private var lastDisplayStrategy: DisplayStrategy?
    private var isRunning = false
    /// Frame bersaglio di ogni display prima dell'ultimo cambio di stato: se dopo il cambio è uguale,
    /// la forma non anima e il pannello torna subito alla sua misura.
    private var targetsBeforeChange: [CGDirectDisplayID: CGRect] = [:]
    /// Display su cui un'app è a tutto schermo (ricalcolato solo al cambio di Spazio o app attiva).
    private var fullscreenDisplays: Set<CGDirectDisplayID> = []

    /// Destinazione dei file trascinati sull'isola (impostata dall'AppDelegate con il File Tray).
    var dropHandler: (@MainActor (NotchDropEvent) -> Bool)? {
        didSet {
            for entry in entries.values {
                entry.hostingView.dropHandler = dropHandler
            }
        }
    }

    /// Livello di base (sale a `.lockScreen` solo per l'overlay dedicato).
    var baseLayer: NotchWindowLayer = .standard {
        didSet { applyLayer() }
    }

    init(
        model: NotchViewModel,
        preferences: NotchPreferences,
        system: SystemActivityMonitor,
        environment: NotchContainerEnvironment,
        geometryEngine: NotchGeometryEngine
    ) {
        self.model = model
        self.preferences = preferences
        self.system = system
        self.environment = environment
        self.geometryEngine = geometryEngine
    }

    // MARK: Ciclo di vita

    func start() {
        guard !isRunning else { return }
        isRunning = true
        lastGeometrySignature = preferences.geometrySignature
        lastDisplayStrategy = preferences.displayStrategy
        rebuildPanels()

        observe(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification) { $0.rebuildPanels() }
        // "Segui la finestra attiva": l'app in primo piano cambia → ricalcola lo schermo.
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didActivateApplicationNotification) { controller in
            if controller.preferences.displayStrategy == .followActiveWindow {
                controller.rebuildPanels()
            }
            controller.updateFullscreenState()
            controller.scheduleMenuBarCheck()
        }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.activeSpaceDidChangeNotification) { controller in
            controller.updateFullscreenState()
            // Il cambio di Spazio arriva prima che l'animazione del tutto schermo finisca: si
            // ricontrolla una volta a finestra ferma (un solo risveglio, non un polling).
            controller.scheduleFullscreenRecheck()
        }
        updateFullscreenState()
        scheduleMenuBarCheck()
        installScrollMonitor()
        model.isPointerNearIsland = { [weak self] in
            self?.isPointerNearOpenIsland() ?? false
        }
        observeState()
    }

    /// Fascia di tolleranza attorno all'isola aperta: uscendo di poco dal bordo il menu resta aperto.
    private func isPointerNearOpenIsland() -> Bool {
        let location = NSEvent.mouseLocation
        return entries.values.contains { entry in
            let geometry = entry.context.geometry
            return geometry.islandScreenFrame(for: currentLayout(for: geometry))
                .insetBy(dx: -22, dy: -22)
                .containsInclusive(location)
        }
    }

    func stop() {
        isRunning = false
        shrinkTask?.cancel()
        removeClickMonitor()
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
        }
        scrollMonitor = nil
        for (center, token) in notificationTokens {
            center.removeObserver(token)
        }
        notificationTokens.removeAll()
        for entry in entries.values {
            entry.panel.orderOut(nil)
            entry.backdrop.close()
        }
        entries.removeAll()
    }

    private func observe(
        _ center: NotificationCenter,
        _ name: Notification.Name,
        handler: @escaping @MainActor @Sendable (NotchPanelController) -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                handler(self)
            }
        }
        notificationTokens.append((center, token))
    }

    // MARK: Pannelli

    func rebuildPanels() {
        guard isRunning else { return }
        let screens = geometryEngine.targetScreens(for: preferences.displayStrategy)

        var visible = Set<CGDirectDisplayID>()
        for screen in screens {
            let geometry = geometryEngine.geometry(for: screen, preferences: preferences)
            visible.insert(geometry.displayID)
            if let entry = entries[geometry.displayID] {
                if entry.context.geometry != geometry {
                    entry.context.geometry = geometry
                }
            } else {
                entries[geometry.displayID] = makeEntry(geometry: geometry)
            }
        }

        for id in entries.keys where !visible.contains(id) {
            entries[id]?.panel.orderOut(nil)
            entries[id]?.backdrop.close()
            entries[id] = nil
        }

        resizePanels(animated: false)
        for entry in entries.values {
            place(entry, canvas: maximumFrame(for: entry.context.geometry))
        }
        applyVisibility()
        applyLayer()
    }

    private func makeEntry(geometry: NotchGeometry) -> PanelEntry {
        let context = NotchPanelContext(geometry: geometry)
        let layout = currentLayout(for: geometry)
        let panel = NotchPanel(frame: geometry.islandScreenFrame(for: layout))
        let root = NotchContainerView(model: model, context: context, preferences: preferences, system: system, environment: environment)
        let hostingView = NotchHostingView(rootView: root)
        hostingView.sizingOptions = []
        hostingView.safeAreaRegions = []
        hostingView.autoresizingMask = []
        // Il pannello è solo una finestra di ritaglio: la hosting view ha sempre la misura e la
        // posizione sullo schermo della forma più grande (vedi `place(_:in:)`).
        let clipView = NSView(frame: CGRect(origin: .zero, size: panel.frame.size))
        clipView.wantsLayer = true
        clipView.layer?.masksToBounds = true
        clipView.addSubview(hostingView)
        hostingView.gestureHandler = { [weak self] gesture in
            self?.handle(gesture)
        }
        hostingView.pointerHandler = { [weak self, weak context] event in
            guard let self, let context else { return }
            self.pointer(event, context: context)
        }
        hostingView.dropHandler = dropHandler
        hostingView.trackingRectProvider = { [weak self, weak hostingView, weak context] in
            guard let self, let hostingView, let context else { return .zero }
            return self.islandRectInView(geometry: context.geometry, viewSize: hostingView.bounds.size)
        }
        panel.contentView = clipView
        panel.level = currentLayer.level
        let entry = PanelEntry(panel: panel, context: context, hostingView: hostingView, backdrop: NotchBackdropWindow())
        place(entry, canvas: maximumFrame(for: geometry))
        return entry
    }

    private func currentLayout(for geometry: NotchGeometry) -> IslandLayout {
        IslandLayoutResolver.layout(
            for: model.presentation,
            geometry: geometry,
            showsCompactInfo: model.isCompactInfoVisible,
            expandedContentSize: model.expandedContentSize
        )
    }

    // MARK: Dimensioni del pannello (fix dei glitch)
    //
    // Se il pannello cambia dimensione mentre SwiftUI anima la forma, per un fotogramma l'isola viene
    // tagliata o scivola di lato (cambia il sistema di coordinate). Quindi:
    // 1. prima del cambio di stato (willSet, sincrono) il pannello passa alla dimensione massima e il
    //    layout viene applicato subito, con la forma ancora ferma;
    // 2. l'animazione avviene in un pannello che non cambia;
    // 3. a molla ferma il pannello si restringe sulla forma finale (di nuovo con la forma ferma).

    /// Frame per lo stato attuale: l'isola, più lo spazio per la bolla della seconda attività.
    private func targetFrame(for geometry: NotchGeometry) -> CGRect {
        let island = geometry.islandScreenFrame(for: currentLayout(for: geometry))
        var width = island.width
        if model.presentation.phase == .compact {
            let bubbles = model.bubbleActivities.reduce(CGFloat(0)) {
                $0 + IslandLayoutResolver.bubbleGap + IslandLayoutResolver.bubbleWidth(for: $1, geometry: geometry)
            }
            width += 2 * bubbles
        }
        if model.presentation.phase == .hud {
            // Spazio per l'effetto elastico ai limiti di volume e luminosità.
            width += 2 * IslandLayoutResolver.limitStretch
        }
        var height = island.height
        if model.presentation.phase == .compact || model.presentation.phase == .idle {
            // Spazio per il leggero ingrandimento al passaggio del cursore.
            width += IslandLayoutResolver.hoverGrowth + 4
            height += 3
        }
        return Self.centeredFrame(on: geometry, width: width, height: height)
    }

    /// Frame in punti interi con larghezza pari: macOS arrotonda l'origine delle finestre ai punti
    /// interi, e con una larghezza dispari il centro cadrebbe su mezzo punto (pannello ridimensionato
    /// all'infinito e isola fuori centro rispetto al notch).
    private static func centeredFrame(on geometry: NotchGeometry, width: CGFloat, height: CGFloat) -> CGRect {
        let evenWidth = (width / 2).rounded(.up) * 2
        let roundedHeight = height.rounded(.up)
        return CGRect(
            x: (geometry.screenFrame.midX - evenWidth / 2).rounded(),
            y: (geometry.screenFrame.maxY - geometry.topInset - roundedHeight).rounded(),
            width: evenWidth,
            height: roundedHeight
        )
    }

    private static func isSameFrame(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) < 0.75 && abs(lhs.minY - rhs.minY) < 0.75
            && abs(lhs.width - rhs.width) < 0.75 && abs(lhs.height - rhs.height) < 0.75
    }

    /// Frame che contiene ogni forma possibile dell'isola su questo display.
    private func maximumFrame(for geometry: NotchGeometry) -> CGRect {
        let hud = HUDPayload(kind: .volume, level: 0, isMuted: false, isActive: true, bounceToken: 0, limitEdge: nil)
        var layouts = [
            IslandLayoutResolver.layout(for: .hud(hud), geometry: geometry, showsCompactInfo: false, expandedContentSize: .zero),
            IslandLayoutResolver.layout(for: .compact, geometry: geometry, showsCompactInfo: true, expandedContentSize: .zero)
        ]
        let sizes = model.modules.map { $0.contentSize() } + [NotchViewModel.defaultContentSize]
        layouts += sizes.map {
            IslandLayoutResolver.layout(for: .expanded, geometry: geometry, showsCompactInfo: false, expandedContentSize: $0)
        }
        // Fino a 3 bolle (pillola + 3 = massimo di "Attività visibili").
        let bubbleExtra = 2 * 3 * (IslandLayoutResolver.bubbleGap + IslandLayoutResolver.maximumBubbleWidth(geometry: geometry))
        let width = max(
            layouts.map(\.outerSize.width).max() ?? 0,
            layouts[0].outerSize.width + 2 * IslandLayoutResolver.limitStretch,
            IslandLayoutResolver.layout(for: .compact, geometry: geometry, showsCompactInfo: false, expandedContentSize: .zero).outerSize.width + bubbleExtra
        )
        let height = layouts.map(\.outerSize.height).max() ?? geometry.restingSize.height
        return Self.centeredFrame(on: geometry, width: width, height: height)
    }

    /// Chiamato nel `willSet`, prima che lo stato cambi: SOLO un calcolo, nessuna operazione su
    /// finestre o viste. Toccare il pannello qui fa rifare il layout alla hosting view con lo stato
    /// vecchio e SwiftUI perde l'aggiornamento (vista ferma sullo stato precedente).
    private func recordTargetsBeforeChange() {
        guard isRunning else { return }
        for (id, entry) in entries where targetsBeforeChange[id] == nil {
            targetsBeforeChange[id] = targetFrame(for: entry.context.geometry)
        }
    }

    /// Passo 3: restringimento a molla ferma (subito se non c'è animazione).
    private func resizePanels(animated: Bool) {
        shrinkTask?.cancel()
        var needsSettle = false
        for (id, entry) in entries {
            let target = targetFrame(for: entry.context.geometry)
            let before = targetsBeforeChange.removeValue(forKey: id)
            if !animated || before.map({ Self.isSameFrame($0, target) }) == true {
                // Forma invariata (es. arriva la copertina): niente animazione, misura giusta subito.
                setFrame(target, on: entry)
            } else {
                // La forma cambierà: il pannello si porta alla misura massima prima che SwiftUI
                // disegni il primo fotogramma dell'animazione (stesso giro del run loop).
                setFrame(maximumFrame(for: entry.context.geometry), on: entry)
                needsSettle = true
            }
        }
        guard needsSettle else { return }
        let settle: Duration = switch preferences.hudAnimation {
        case .instant: .milliseconds(60)
        case .fast: .milliseconds(320)
        case .smooth: system.prefersReducedEffects ? .milliseconds(320) : .milliseconds(750)
        }
        shrinkTask = Task { [weak self] in
            try? await Task.sleep(for: settle)
            guard !Task.isCancelled, let self else { return }
            for entry in self.entries.values {
                self.setFrame(self.targetFrame(for: entry.context.geometry), on: entry)
            }
        }
    }

    /// Ridimensiona la finestra di ritaglio e sposta la hosting view al suo interno in modo che resti
    /// ferma sullo schermo. Solo operazioni AppKit: SwiftUI non vede cambiare la propria tela, quindi
    /// niente ricentramenti, scivolamenti o layout forzati durante le notifiche di stato.
    private func setFrame(_ frame: CGRect, on entry: PanelEntry) {
        guard !Self.isSameFrame(entry.panel.frame, frame) else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            entry.panel.setFrame(frame, display: false)
            entry.panel.contentView?.frame = CGRect(origin: .zero, size: frame.size)
            place(entry, canvas: maximumFrame(for: entry.context.geometry))
        }
    }

    /// Posiziona la tela fissa (hosting view) dentro il pannello attuale.
    private func place(_ entry: PanelEntry, canvas: CGRect) {
        let panelFrame = entry.panel.frame
        let target = CGRect(
            x: canvas.minX - panelFrame.minX,
            y: canvas.minY - panelFrame.minY,
            width: canvas.width,
            height: canvas.height
        )
        if entry.hostingView.frame != target {
            entry.hostingView.frame = target
        }
        entry.hostingView.updateTrackingAreas()
    }

    /// Rettangolo dell'isola attuale in coordinate della hosting view (origine in basso a sinistra).
    private func islandRectInView(geometry: NotchGeometry, viewSize: CGSize) -> CGRect {
        let outer = currentLayout(for: geometry).outerSize
        return CGRect(x: (viewSize.width - outer.width) / 2, y: viewSize.height - outer.height, width: outer.width, height: outer.height)
    }

    private func applyVisibility() {
        let quiet = preferences.hideInFullscreen
            && entries.values.contains { fullscreenDisplays.contains($0.context.geometry.displayID) }
        model.setFullscreenQuiet(quiet)
        for entry in entries.values {
            let behavior = NotchPanel.collectionBehavior(hideInMissionControl: preferences.hideInMissionControl)
            if entry.panel.collectionBehavior != behavior {
                entry.panel.collectionBehavior = behavior
            }
            let sharing: NSWindow.SharingType = preferences.hideFromScreenCapture ? .none : .readOnly
            if entry.panel.sharingType != sharing {
                entry.panel.sharingType = sharing
            }
            // A tutto schermo l'isola non sparisce più (prima a volte non tornava): resta a riposo
            // e continua a rispondere a passaggio del cursore, clic, gesture e HUD.
            if system.isRenderingSuspended {
                entry.panel.orderOut(nil)
            } else if !entry.panel.isVisible {
                entry.panel.orderFrontRegardless()
            }
        }
    }

    private func applyLayer() {
        let desired: NotchWindowLayer = model.presentation.phase == .hud && baseLayer == .standard ? .hud : baseLayer
        currentLayer = desired
        for entry in entries.values where entry.panel.level != desired.level {
            entry.panel.level = desired.level
        }
    }

    // MARK: Osservazione stato (event-driven)

    private func observeState() {
        guard isRunning else { return }
        withObservationTracking {
            _ = model.presentation
            _ = model.isCompactInfoVisible
            _ = model.selectedModuleID
            _ = model.expandedContentSize
            _ = model.bubbleActivities.map(\.id)
            _ = model.bubbleActivities.map(\.progressWindow)
            _ = system.isRenderingSuspended
            _ = preferences.geometrySignature
            _ = preferences.displayStrategy
            _ = preferences.idleActivity
            _ = preferences.idleMostRecent
            _ = preferences.hideFromScreenCapture
            _ = preferences.hideInMissionControl
            _ = preferences.hideInFullscreen
        } onChange: { [weak self] in
            // willSet: lo stato non è ancora cambiato. Si annota solo il frame di partenza.
            MainActor.assumeIsolated {
                self?.recordTargetsBeforeChange()
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.stateDidChange()
                self.observeState()
            }
        }
    }

    private func stateDidChange() {
        guard isRunning else { return }
        let signature = preferences.geometrySignature
        let strategy = preferences.displayStrategy
        if signature != lastGeometrySignature || strategy != lastDisplayStrategy {
            lastGeometrySignature = signature
            lastDisplayStrategy = strategy
            rebuildPanels()
        }
        model.preferencesDidChange()
        resizePanels(animated: true)
        for entry in entries.values {
            entry.hostingView.updateTrackingAreas()
        }
        applyVisibility()
        applyLayer()
        updateBackdrops()
        model.isExpanded ? installClickMonitor() : removeClickMonitor()
    }

    /// Ombra attorno all'isola: solo mentre è aperta e il pannello è a schermo.
    private func updateBackdrops() {
        for entry in entries.values {
            let geometry = entry.context.geometry
            guard model.presentation.phase == .expanded, entry.panel.isVisible else {
                entry.backdrop.hide()
                continue
            }
            let layout = currentLayout(for: geometry)
            entry.backdrop.show(
                around: geometry.islandScreenFrame(for: layout),
                on: geometry.screenFrame,
                below: entry.panel,
                level: entry.panel.level,
                bottomRadius: layout.bottomRadius
            )
        }
    }

    // MARK: Puntatore

    private func pointer(_ event: NotchPointerEvent, context: NotchPanelContext) {
        switch event {
        case .entered:
            context.isPointerInside = true
            model.pointerEntered()
        case .exited:
            context.isPointerInside = false
            model.pointerExited()
        }
    }

    /// Solo mentre l'isola è aperta e solo per i click (eventi rari): un click in un'altra app la richiude.
    private func installClickMonitor() {
        guard clickMonitor == nil else { return }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.model.collapse()
            }
        }
    }

    private func removeClickMonitor() {
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
        }
        clickMonitor = nil
    }

    // MARK: Gesture

    /// Monitor locale (solo eventi già destinati all'app, mai globale): considera lo scorrimento
    /// solo se il cursore è dentro il frame di un pannello visibile. L'evento viene consumato solo
    /// quando scatta una gesture, così lo scroll dei contenuti (es. la fila del File Tray) continua
    /// a funzionare.
    private func installScrollMonitor() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            let sample = ScrollSample(event)
            // Posizione registrata nell'evento (non quella attuale del cursore, che nel frattempo
            // può essersi spostata): convertita in coordinate dello schermo.
            let location = event.window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? NSEvent.mouseLocation
            let consumed = MainActor.assumeIsolated {
                self?.handleScroll(sample, at: location) ?? false
            }
            return consumed ? nil : event
        }
    }

    private func handleScroll(_ sample: ScrollSample, at location: CGPoint) -> Bool {
        let isOverIsland = entries.values.contains { entry in
            entry.panel.isVisible
                && entry.context.geometry.islandScreenFrame(for: currentLayout(for: entry.context.geometry)).containsInclusive(location)
        }
        // Cursore su una rotella (minuti/secondi del timer): tutto lo scorrimento va alla rotella,
        // nessuno swipe può chiudere il menu o cambiare widget.
        if isOverIsland, let capture = model.scrollCaptureHandler {
            capture(sample)
            return true
        }
        let gesture = isOverIsland ? scrollRecognizer.process(scroll: sample) : nil
        guard let gesture else { return false }
        handle(gesture)
        return true
    }

    // MARK: Tutto schermo

    /// Un'app è a tutto schermo su un display se la sua finestra di livello 0 ne copre l'intero frame.
    /// Si legge solo ai cambi di Spazio o di app attiva (nessun polling); bastano i frame delle finestre,
    /// che non richiedono il permesso di registrazione schermo.
    private func updateFullscreenState() {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              pid != ProcessInfo.processInfo.processIdentifier,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else {
            setFullscreenDisplays([])
            return
        }
        // Una finestra solo ingrandita ha la stessa forma di una a tutto schermo: la differenza è la
        // barra dei menu, che nello Spazio a tutto schermo non è a schermo. È la finestra al livello
        // del menu principale (24) attaccata al bordo superiore del display; basta il suo frame.
        let menuBarLevel = Int(CGWindowLevelForKey(.mainMenuWindow))
        let menuBarTops = windows.compactMap { window -> CGRect? in
            guard (window[kCGWindowLayer as String] as? Int) == menuBarLevel,
                  let boundsDictionary = window[kCGWindowBounds as String] as? NSDictionary
            else { return nil }
            return CGRect(dictionaryRepresentation: boundsDictionary)
        }
        var displays = Set<CGDirectDisplayID>()
        for window in windows {
            guard (window[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  let boundsDictionary = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary)
            else { continue }
            for screen in NSScreen.screens {
                let display = screen.displayID
                let full = CGDisplayBounds(display)
                // Sui display con notch la finestra a tutto schermo parte sotto la fascia del notch:
                // basta che copra tutta la larghezza e arrivi in alto fino a quella fascia.
                let topBand = screen.safeAreaInsets.top
                let coversWidth = abs(bounds.minX - full.minX) < 1 && abs(bounds.width - full.width) < 1
                let reachesTop = bounds.minY - full.minY <= topBand + 1
                let reachesBottom = abs(bounds.maxY - full.maxY) < 1
                let menuBarVisible = menuBarTops.contains { abs($0.minY - full.minY) < 1 && $0.intersects(full) }
                if coversWidth, reachesTop, reachesBottom, !menuBarVisible {
                    displays.insert(display)
                }
            }
        }
        setFullscreenDisplays(displays)
    }

    // MARK: Menu delle app

    private var menuBarCheckTask: Task<Void, Never>?

    /// I menu di un'app appena attivata compaiono un istante dopo: si leggono una volta poco dopo.
    func scheduleMenuBarCheck() {
        menuBarCheckTask?.cancel()
        menuBarCheckTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.updateMenuBarOverlap()
        }
    }

    /// Legge (con Accessibilità, una sola volta per app attivata) dove finiscono i menu dell'app in
    /// primo piano: se arrivano dove si aprirebbero le ali della pillola, la pillola resta piccola.
    private func updateMenuBarOverlap() {
        guard AXIsProcessTrusted(),
              let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                model.setMenuBarQuiet(false)
            }
            return
        }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        var menuBarValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXMenuBarAttribute as CFString, &menuBarValue) == .success,
              let menuBarValue, CFGetTypeID(menuBarValue) == AXUIElementGetTypeID()
        else {
            model.setMenuBarQuiet(false)
            return
        }
        let menuBar = menuBarValue as! AXUIElement
        var childrenValue: CFTypeRef?
        AXUIElementCopyAttributeValue(menuBar, kAXChildrenAttribute as CFString, &childrenValue)
        let items = (childrenValue as? [AXUIElement]) ?? []
        var menuRightEdges: [CGRect] = []
        for item in items {
            var positionValue: CFTypeRef?
            var sizeValue: CFTypeRef?
            guard AXUIElementCopyAttributeValue(item, kAXPositionAttribute as CFString, &positionValue) == .success,
                  AXUIElementCopyAttributeValue(item, kAXSizeAttribute as CFString, &sizeValue) == .success,
                  let positionValue, let sizeValue
            else { continue }
            var point = CGPoint.zero
            var size = CGSize.zero
            AXValueGetValue(positionValue as! AXValue, .cgPoint, &point)
            AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
            menuRightEdges.append(CGRect(origin: point, size: size))
        }
        let covered = entries.values.contains { entry in
            let geometry = entry.context.geometry
            guard geometry.mode == .hardwareNotch else { return false }
            // Bordo sinistro delle ali della pillola compatta (con il margine dell'ingrandimento).
            let wingsLeft = geometry.screenFrame.midX - geometry.restingSize.width / 2
                - IslandLayoutResolver.compactWingWidth - IslandLayoutResolver.hoverGrowth / 2 - 4
            let display = CGDisplayBounds(geometry.displayID)
            return menuRightEdges.contains { frame in
                display.contains(CGPoint(x: frame.midX, y: frame.midY)) && frame.maxX > wingsLeft
            }
        }
        model.setMenuBarQuiet(covered)
    }

    private var fullscreenRecheckTask: Task<Void, Never>?

    private func scheduleFullscreenRecheck() {
        fullscreenRecheckTask?.cancel()
        fullscreenRecheckTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            self?.updateFullscreenState()
        }
    }

    private func setFullscreenDisplays(_ displays: Set<CGDirectDisplayID>) {
        guard displays != fullscreenDisplays else { return }
        fullscreenDisplays = displays
        applyVisibility()
    }

    private func handle(_ gesture: NotchGesture) {
        // "Movimento naturale" disattivato: le gesture seguono il contenuto invece delle dita.
        let gesture = preferences.naturalMovement ? gesture : Self.inverted(gesture)
        if preferences.hapticFeedback {
            switch gesture {
            case .swipe, .pinch:
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            case .scroll:
                break
            }
        }
        model.handle(gesture)
    }

    private static func inverted(_ gesture: NotchGesture) -> NotchGesture {
        guard case .swipe(let direction) = gesture else { return gesture }
        switch direction {
        case .left: return .swipe(.right)
        case .right: return .swipe(.left)
        case .up: return .swipe(.down)
        case .down: return .swipe(.up)
        }
    }
}
