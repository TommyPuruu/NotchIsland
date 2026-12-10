import AppKit
import Observation
import SwiftUI

// MARK: - HUD

/// Eventi batteria mostrati come animazione temporanea nella pillola.
enum BatteryEvent: Equatable, Sendable {
    case lowPowerModeOn
    case lowPowerModeOff
    case pluggedIn
    case unplugged
    case lowLevel

    /// Come su iPhone: batteria con fulmine verde in carica, batteria gialla con il Risparmio
    /// energetico, batteria bianca staccando l'alimentatore, rossa se scarica. Il riempimento
    /// segue il livello reale.
    func symbol(level: Double) -> String {
        if self == .pluggedIn { return "battery.100percent.bolt" }
        switch level {
        case ..<0.13: return "battery.0percent"
        case ..<0.38: return "battery.25percent"
        case ..<0.63: return "battery.50percent"
        case ..<0.88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    var tint: Color {
        switch self {
        case .lowPowerModeOn: Color(red: 1, green: 0.8, blue: 0.04)
        case .lowPowerModeOff: .white
        case .pluggedIn: Color(red: 0.2, green: 0.84, blue: 0.29)
        case .unplugged: .white
        case .lowLevel: Color(red: 1, green: 0.27, blue: 0.23)
        }
    }

    var title: String {
        switch self {
        case .lowPowerModeOn: "Risparmio energetico"
        case .lowPowerModeOff: "Risparmio disattivato"
        case .pluggedIn: "In carica"
        case .unplugged: "A batteria"
        case .lowLevel: "Batteria scarica"
        }
    }
}

enum HUDKind: Equatable, Sendable {
    case volume
    case brightness
    case keyboardBacklight
    case bluetoothBattery(deviceName: String)
    case microphone
    case camera
    case battery(BatteryEvent)
    /// Blocco maiuscole attivato o disattivato.
    case capsLock

    enum Style: Sendable {
        /// Barra di livello trascinabile (volume, luminosità, retroilluminazione).
        case level
        /// Percentuale + mini barra (batterie).
        case levelWithPercent
        /// Testo di stato (privacy microfono / fotocamera).
        case status
    }

    /// Chiave che cambia a ogni nuovo evento batteria (fa ripartire l'animazione dell'icona).
    var batteryEventKey: String {
        if case .battery(let event) = self { return "\(event)" }
        return ""
    }

    var style: Style {
        switch self {
        case .volume, .brightness, .keyboardBacklight: .level
        case .bluetoothBattery, .battery: .levelWithPercent
        case .microphone, .camera, .capsLock: .status
        }
    }
}

struct HUDPayload: Equatable, Sendable {
    enum LimitEdge: Equatable, Sendable {
        case lower
        case upper
    }

    var kind: HUDKind
    var level: Double
    var isMuted: Bool
    var isActive: Bool
    /// Incrementato ogni volta che l'utente "spinge" oltre 0% o 100%: innesca il rimbalzo elastico.
    var bounceToken: Int
    var limitEdge: LimitEdge?

    var symbolName: String {
        switch kind {
        case .volume:
            if isMuted || level <= 0 { return "speaker.slash.fill" }
            if level < 0.34 { return "speaker.wave.1.fill" }
            if level < 0.67 { return "speaker.wave.2.fill" }
            return "speaker.wave.3.fill"
        case .brightness:
            return level < 0.5 ? "sun.min.fill" : "sun.max.fill"
        case .keyboardBacklight:
            return level <= 0 ? "light.min" : "light.max"
        case .bluetoothBattery:
            return "headphones"
        case .microphone:
            return isMuted || !isActive ? "mic.slash.fill" : "mic.fill"
        case .camera:
            return isActive ? "video.fill" : "video.slash.fill"
        case .capsLock:
            return isActive ? "capslock.fill" : "capslock"
        case .battery(let event):
            return event.symbol(level: level)
        }
    }

    /// Blu del Blocco maiuscole di Apple.
    static let capsLockBlue = Color(red: 0.04, green: 0.52, blue: 1)

    var tint: Color {
        if case .battery(let event) = kind { return event.tint }
        if kind == .capsLock { return isActive ? Self.capsLockBlue : .white }
        return .white
    }

    var statusText: String {
        switch kind {
        case .microphone: isMuted || !isActive ? "Microfono disattivato" : "Microfono in uso"
        case .camera: isActive ? "Fotocamera in uso" : "Fotocamera spenta"
        case .capsLock: isActive ? "Maiuscole attive" : "Maiuscole disattivate"
        case .bluetoothBattery(let name): name
        case .battery(let event): event.title
        case .volume: isMuted ? "Muto" : "Volume"
        case .brightness: "Luminosità"
        case .keyboardBacklight: "Tastiera"
        }
    }

    var percentText: String {
        level.formatted(.percent.precision(.fractionLength(0)))
    }
}

// MARK: - Live Activities

/// Copertina immutabile condivisibile tra attori. `NSImage` non viene mai mutata dopo la creazione.
final class ArtworkImage: @unchecked Sendable, Equatable {
    let id: String
    let image: NSImage
    /// Colore dominante e vivace della copertina, schiarito quanto basta per restare leggibile sul
    /// nero: colora la waveform. Calcolato una sola volta per brano su una miniatura 12×12.
    let accent: NSColor

    init(id: String, image: NSImage) {
        self.id = id
        self.image = image
        self.accent = Self.vibrantColor(of: image)
    }

    private static func vibrantColor(of image: NSImage) -> NSColor {
        let side = 12
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(
                  data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return .white }
        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return .white }

        // Si sceglie il pixel con il miglior compromesso saturazione/luminosità; se la copertina è
        // quasi grigia si usa la media, che resta neutra.
        var best: (score: CGFloat, color: NSColor)?
        var sum = (r: CGFloat(0), g: CGFloat(0), b: CGFloat(0))
        for index in 0..<(side * side) {
            let r = CGFloat(data[index * 4]) / 255
            let g = CGFloat(data[index * 4 + 1]) / 255
            let b = CGFloat(data[index * 4 + 2]) / 255
            sum.r += r; sum.g += g; sum.b += b
            let color = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
            let score = color.saturationComponent * (0.35 + color.brightnessComponent)
            if color.brightnessComponent > 0.2, score > (best?.score ?? 0.18) {
                best = (score, color)
            }
        }
        let count = CGFloat(side * side)
        let base = best?.color ?? NSColor(srgbRed: sum.r / count, green: sum.g / count, blue: sum.b / count, alpha: 1)
        return NSColor(
            hue: base.hueComponent,
            saturation: min(base.saturationComponent, 0.85),
            brightness: max(base.brightnessComponent, 0.85),
            alpha: 1
        )
    }

    static func == (lhs: ArtworkImage, rhs: ArtworkImage) -> Bool {
        lhs.id == rhs.id
    }
}

struct LiveActivity: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable {
        case media
        case timer
        case transfer
        case weather
        case calendar
        case focus
        case custom
    }

    enum Accessory: Equatable, Sendable {
        case none
        case text(String)
        case progress(Double)
        case symbol(String)
        /// Forma d'onda audio live (Spotify).
        case waveform
        /// Conto alla rovescia fino alla data: il testo si aggiorna da solo (nessun timer dell'app).
        case countdown(until: Date)
        /// Cronometro che conta in avanti dalla data.
        case stopwatch(since: Date)
        /// Pulsante rosso tondo con la X (es. fermare la suoneria del timer).
        case stopButton
    }

    let id: String
    var kind: Kind
    var symbol: String
    var tint: Color
    var accessory: Accessory
    var priority: Int
    var updatedAt: Date
    /// Miniatura mostrata al posto del simbolo nell'ala sinistra (copertina musicale).
    var artwork: ArtworkImage?
    /// Inizio e fine di un conto alla rovescia: alimenta l'anello animato della bolla secondaria.
    var progressWindow: ClosedRange<Date>?

    init(
        id: String,
        kind: Kind,
        symbol: String,
        tint: Color,
        accessory: Accessory,
        priority: Int = 0,
        updatedAt: Date = .now,
        artwork: ArtworkImage? = nil,
        progressWindow: ClosedRange<Date>? = nil
    ) {
        self.id = id
        self.kind = kind
        self.symbol = symbol
        self.tint = tint
        self.accessory = accessory
        self.priority = priority
        self.updatedAt = updatedAt
        self.artwork = artwork
        self.progressWindow = progressWindow
    }
}

// MARK: - Moduli della vista espansa

/// Un widget della vista espansa. Ne è visibile uno alla volta; ordine e attivazione vengono
/// dalle preferenze (`moduleOrder`, `disabledModuleIDs`).
struct NotchModuleDescriptor: Identifiable {
    let id: String
    let title: String
    let systemImage: String
    /// Area del contenuto (sotto il notch): l'isola espansa si adatta al widget visibile.
    /// È una funzione perché può dipendere dalle preferenze (es. slider extra nella scheda musica).
    let contentSize: @MainActor () -> CGSize
    let content: @MainActor () -> AnyView
    /// Rotella del mouse mentre il modulo è aperto: `true` se gestita (es. regolare il timer).
    var onScroll: (@MainActor (CGFloat) -> Bool)?
}

// MARK: - Presentazione

enum NotchPresentation: Equatable, Sendable {
    case idle
    case compact
    case hud(HUDPayload)
    case expanded

    enum Phase: Hashable, Sendable {
        case idle
        case compact
        case hud
        case expanded
    }

    var phase: Phase {
        switch self {
        case .idle: .idle
        case .compact: .compact
        case .hud: .hud
        case .expanded: .expanded
        }
    }

    var isOpen: Bool { phase == .expanded }
}

enum SwipeDirection: Sendable, Equatable {
    case left
    case right
    case up
    case down
}

enum NotchGesture: Sendable, Equatable {
    case swipe(SwipeDirection)
    /// Rotella del mouse (delta discreto, positivo = verso l'alto).
    case scroll(delta: CGFloat)
    /// Pinch sul trackpad: positivo = apertura.
    case pinch(magnification: CGFloat)
}

// MARK: - View model

/// Macchina a stati condivisa da tutti i pannelli (uno per display).
@MainActor
@Observable
final class NotchViewModel {
    static let mediaModuleID = "media.spotify"
    static let mediaActivityID = "media.spotify"
    static let calendarActivityID = "calendar.next"
    /// Misura unica dei widget espansi: tutti grandi come la scheda musica, così l'isola non cambia
    /// dimensione passando da un widget all'altro.
    nonisolated static let defaultContentSize = CGSize(width: 320, height: 112)

    private(set) var presentation: NotchPresentation = .idle
    private(set) var activities: [LiveActivity] = []
    private(set) var selectedActivityID: String?
    private(set) var registeredModules: [NotchModuleDescriptor] = []
    private(set) var selectedModuleID: String?
    private(set) var isExpanded = false
    private(set) var hud: HUDPayload?
    /// Riquadro con titolo e album sotto la pillola compatta (hover sulla copertina).
    private(set) var isCompactInfoVisible = false
    /// Vero mentre un trascinamento di file è sopra l'isola.
    private(set) var isDropTargeted = false
    /// Origine dell'ultimo cambio di widget: lo swipe usa uno scorrimento verticale, il tab una dissolvenza.
    private(set) var moduleChange: ModuleChange = .tap
    /// Stato appena lasciato (e il suo HUD): il suo contenuto resta a schermo il tempo della
    /// dissolvenza. Impostato nella stessa modifica che cambia la presentazione, così il primo
    /// fotogramma del nuovo stato contiene ancora il vecchio contenuto.
    private(set) var fadingPhase: NotchPresentation.Phase?
    private(set) var lastHUD: HUDPayload?
    @ObservationIgnored private var fadingToken: UUID?
    /// Scorrimento tra widget: widget uscente e avanzamento 0 → 1.
    private(set) var outgoingModuleID: String?
    private(set) var moduleSlide: CGFloat = 1
    @ObservationIgnored private var moduleSlideToken: UUID?
    /// Colonna di icone dei widget a sinistra (come le pagine del Centro di Controllo di iPhone):
    /// compare quando si cambia widget o con il cursore sopra, poi svanisce.
    private(set) var isModuleIndicatorVisible = false
    @ObservationIgnored private var indicatorHideTask: Task<Void, Never>?
    @ObservationIgnored private var isHoveringIndicator = false
    /// A isola chiusa da 10 s si torna al widget dell'attività in corso (es. la musica).
    @ObservationIgnored private var returnToActiveTask: Task<Void, Never>?
    /// Lato verso cui l'isola è allungata mentre si tiene premuto oltre 0% / 100% (`nil` = a riposo),
    /// e lato dell'ultima spinta, che resta fermo mentre l'isola torna a posto.
    private(set) var limitHoldEdge: HUDPayload.LimitEdge?
    private(set) var lastPushedLimit: HUDPayload.LimitEdge = .upper
    @ObservationIgnored private var limitReleaseTask: Task<Void, Never>?
    /// Per mantenere un contatore monotono nel payload dell'HUD.
    @ObservationIgnored private var limitPushCount = 0

    enum ModuleChange: Sendable {
        case tap
        case swipe
    }

    /// Se impostato, la rotella del mouse sull'isola compatta regola un valore (volume).
    /// Nella vista espansa la rotella va al modulo aperto o scorre tra i moduli.
    @ObservationIgnored var scrollAdjustmentHandler: (@MainActor (CGFloat) -> Void)?

    /// Cambio brano con lo swipe orizzontale: chiamato solo quando Spotify è in primo piano.
    @ObservationIgnored var trackSwipeHandler: (@MainActor (_ forward: Bool) -> Void)?

    /// Vero se il cursore è appena fuori dall'isola aperta (fascia di tolleranza): fornito dal
    /// controller dei pannelli, che conosce i frame sullo schermo.
    @ObservationIgnored var isPointerNearIsland: (@MainActor () -> Bool)?

    /// Se impostato (cursore su una rotella, es. i minuti del timer), lo scorrimento a due dita va
    /// tutto qui e non produce swipe: il menu non si chiude e non cambia widget.
    @ObservationIgnored var scrollCaptureHandler: (@MainActor (ScrollSample) -> Void)?
    @ObservationIgnored var scrollCaptureOwner: String?

    /// Azione del pulsante di un'attività (`.stopButton`), per id attività.
    @ObservationIgnored private var activityActions: [String: @MainActor () -> Void] = [:]
    @ObservationIgnored private var transientTasks: [String: Task<Void, Never>] = [:]

    func setActivityAction(id: String, _ action: (@MainActor () -> Void)?) {
        activityActions[id] = action
    }

    func performActivityAction(id: String) {
        activityActions[id]?()
    }

    @ObservationIgnored private let preferences: NotchPreferences
    @ObservationIgnored private var hudDismissTask: Task<Void, Never>?
    @ObservationIgnored private var collapseTask: Task<Void, Never>?
    @ObservationIgnored private var hoverExpandTask: Task<Void, Never>?
    @ObservationIgnored private var isPointerInside = false
    /// Attività nascoste con lo swipe su, con la "firma" del contenuto: ricompaiono quando cambia
    /// (es. nuovo brano) o quando l'attività termina.
    private var dismissedActivities: [String: String] = [:]

    init(preferences: NotchPreferences) {
        self.preferences = preferences
    }

    // MARK: Derivati

    /// Attività mostrabili nella pillola, secondo "Attività a riposo" e "Più recente".
    var displayedActivities: [LiveActivity] {
        let idle = preferences.idleActivity
        let visible = activities.filter { activity in
            if dismissedActivities[activity.id] == Self.signature(of: activity) { return false }
            switch activity.id {
            case Self.mediaActivityID: return idle == .playing || idle == .duo
            case Self.calendarActivityID: return idle == .calendar || idle == .duo
            default: return true
            }
        }
        let ordered = preferences.idleMostRecent ? visible.sorted { $0.updatedAt > $1.updatedAt } : visible
        return Array(ordered.prefix(max(preferences.maxConcurrentActivities, 2)))
    }

    var currentActivity: LiveActivity? {
        let visible = displayedActivities
        return visible.first { $0.id == selectedActivityID } ?? visible.first
    }

    var secondaryActivities: [LiveActivity] {
        let current = currentActivity?.id
        return displayedActivities.filter { $0.id != current }
    }

    /// Attività nelle bolle accanto all'isola compatta (es. timer e meteo con la musica): quante
    /// dipende da "Attività visibili" (pillola + fino a 3 bolle).
    var bubbleActivities: [LiveActivity] {
        guard duoCompanion == nil else { return [] }
        return secondaryActivities
    }

    var bubbleActivity: LiveActivity? { bubbleActivities.first }

    /// Porta in primo piano un'attività (tocco sulla bolla).
    func focusActivity(id: String) {
        guard displayedActivities.contains(where: { $0.id == id }) else { return }
        selectedActivityID = id
    }

    /// In modalità Duo, con Spotify in primo piano: l'evento da mostrare nell'ala destra.
    var duoCompanion: LiveActivity? {
        guard preferences.idleActivity == .duo, currentActivity?.id == Self.mediaActivityID else { return nil }
        return displayedActivities.first { $0.id == Self.calendarActivityID }
    }

    var expandedContentSize: CGSize {
        selectedModule?.contentSize() ?? Self.defaultContentSize
    }

    private static func signature(of activity: LiveActivity) -> String {
        "\(activity.kind.rawValue)|\(activity.symbol)|\(activity.artwork?.id ?? "")"
    }

    /// Swipe su sulla pillola compatta: nasconde tutta l'isola (pillola e bolle, con le loro
    /// animazioni) finché qualcosa non cambia o non la si riapre.
    func dismissCurrentActivity() {
        let visible = displayedActivities
        guard !visible.isEmpty else { return }
        for activity in visible {
            dismissedActivities[activity.id] = Self.signature(of: activity)
        }
        isCompactInfoVisible = false
        refreshPresentation()
    }

    /// Chiude una singola attività (bolla trascinata nel notch). Se ha un'azione (es. fermare la
    /// suoneria del timer) la esegue; altrimenti la nasconde finché il contenuto non cambia.
    func dismissActivity(id: String) {
        if let action = activityActions[id] {
            action()
            return
        }
        guard let activity = activities.first(where: { $0.id == id }) else { return }
        withAnimation(.smooth(duration: 0.3)) {
            dismissedActivities[activity.id] = Self.signature(of: activity)
            refreshPresentation()
        }
    }

    /// Avviso temporaneo (pioggia in arrivo, è ora di partire): resta pochi secondi e poi sparisce
    /// da solo, senza occupare l'isola. Si può chiudere prima trascinandolo nel notch.
    func showTransientActivity(_ activity: LiveActivity, for duration: Duration = .seconds(10)) {
        upsert(activity)
        transientTasks[activity.id]?.cancel()
        transientTasks[activity.id] = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.removeActivity(id: activity.id)
        }
    }

    /// Widget attivi nell'ordine scelto dall'utente.
    var modules: [NotchModuleDescriptor] {
        let enabled = registeredModules.filter { preferences.isModuleEnabled($0.id) }
        let order = preferences.ordered(enabled.map(\.id))
        return order.compactMap { id in enabled.first { $0.id == id } }
    }

    var selectedModule: NotchModuleDescriptor? {
        let visible = modules
        return visible.first { $0.id == selectedModuleID } ?? visible.first
    }

    /// Spotify è ciò che l'utente sta guardando: attività compatta o widget espanso.
    var isSpotifyInFocus: Bool {
        isExpanded ? selectedModule?.id == Self.mediaModuleID : currentActivity?.id == Self.mediaActivityID
    }

    // MARK: Moduli

    func register(_ module: NotchModuleDescriptor) {
        if let index = registeredModules.firstIndex(where: { $0.id == module.id }) {
            registeredModules[index] = module
        } else {
            registeredModules.append(module)
        }
        refreshPresentation()
    }

    func selectModule(id: String) {
        guard modules.contains(where: { $0.id == id }) else { return }
        moduleChange = .tap
        selectedModuleID = id
    }

    func cycleModule(forward: Bool, viaSwipe: Bool = false) {
        let visible = modules
        guard visible.count > 1 else { return }
        moduleChange = viaSwipe ? .swipe : .tap
        let index = visible.firstIndex { $0.id == selectedModule?.id } ?? 0
        let next = (index + (forward ? 1 : -1) + visible.count) % visible.count
        slide(from: visible[index].id, to: visible[next].id)
    }

    /// Clic su un'icona della colonna dei widget: scorre direttamente a quel widget.
    func jumpToModule(id: String) {
        guard let current = selectedModule?.id, current != id, modules.contains(where: { $0.id == id }) else { return }
        moduleChange = .swipe
        slide(from: current, to: id)
    }

    private func slide(from current: String, to target: String) {
        showModuleIndicator()
        // Il widget uscente resta a schermo finché lo scorrimento non finisce. Lo stato iniziale
        // (nuovo widget sotto, fuori vista) è impostato senza animazione nello stesso giro, così il
        // primo fotogramma non mostra mai il nuovo widget già in posizione.
        var setup = Transaction()
        setup.disablesAnimations = true
        withTransaction(setup) {
            outgoingModuleID = current
            moduleSlide = 0
            selectedModuleID = target
        }
        let token = UUID()
        moduleSlideToken = token
        withAnimation(.spring(response: 0.42, dampingFraction: 0.9)) {
            moduleSlide = 1
        } completion: { [weak self] in
            guard let self, self.moduleSlideToken == token else { return }
            self.outgoingModuleID = nil
        }
    }

    func showModuleIndicator() {
        if !isModuleIndicatorVisible { isModuleIndicatorVisible = true }
        scheduleIndicatorHide()
    }

    func setHoveringModuleIndicator(_ hovering: Bool) {
        isHoveringIndicator = hovering
        if hovering {
            indicatorHideTask?.cancel()
            if !isModuleIndicatorVisible { isModuleIndicatorVisible = true }
        } else {
            scheduleIndicatorHide()
        }
    }

    private func scheduleIndicatorHide() {
        indicatorHideTask?.cancel()
        indicatorHideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1600))
            guard !Task.isCancelled, let self, !self.isHoveringIndicator else { return }
            self.isModuleIndicatorVisible = false
        }
    }

    /// Widget che corrisponde a un'attività in corso (pillola o bolla).
    private static func moduleID(forActivity id: String) -> String? {
        switch id {
        case mediaActivityID: mediaModuleID
        case TimerEngine.activityID: "utility.timer"
        case calendarActivityID: CalendarEngine.moduleID
        case WeatherEngine.rainActivityID: WeatherEngine.moduleID
        default: nil
        }
    }

    /// Se il widget lasciato aperto non riguarda nessuna attività in corso (es. il timer fermo),
    /// si torna a quello dell'attività principale, così riaprendo si trova ad esempio la musica.
    private func returnToActiveModule() {
        guard !isExpanded, let activity = currentActivity,
              let target = Self.moduleID(forActivity: activity.id),
              modules.contains(where: { $0.id == target })
        else { return }
        let activeModules = Set(displayedActivities.compactMap { Self.moduleID(forActivity: $0.id) })
        guard let selected = selectedModule?.id, !activeModules.contains(selected) else { return }
        moduleChange = .tap
        outgoingModuleID = nil
        selectedModuleID = target
    }

    /// Espande l'isola direttamente su un modulo (es. il File Tray quando si trascina un file).
    func present(moduleID: String) {
        selectModule(id: moduleID)
        expand()
    }

    func setDropTargeted(_ targeted: Bool) {
        if isDropTargeted != targeted {
            isDropTargeted = targeted
        }
        if targeted {
            collapseTask?.cancel()
        }
    }

    func setCompactInfoVisible(_ visible: Bool) {
        let allowed = visible && !isExpanded && hud == nil
        if isCompactInfoVisible != allowed {
            isCompactInfoVisible = allowed
        }
    }

    // MARK: Live Activities

    func upsert(_ activity: LiveActivity) {
        if let index = activities.firstIndex(where: { $0.id == activity.id }) {
            activities[index] = activity
        } else {
            activities.append(activity)
        }
        // Tutte le attività restano nel modello: il limite decide solo quante se ne mostrano
        // (pillola + bolla). Quando il timer finisce la musica deve ricomparire, non essere persa.
        activities.sort {
            $0.priority != $1.priority ? $0.priority > $1.priority : $0.updatedAt > $1.updatedAt
        }
        if selectedActivityID == nil || !activities.contains(where: { $0.id == selectedActivityID }) {
            selectedActivityID = activities.first?.id
        }
        refreshPresentation()
    }

    func removeActivity(id: String) {
        activities.removeAll { $0.id == id }
        dismissedActivities[id] = nil
        if selectedActivityID == id {
            selectedActivityID = activities.first?.id
        }
        if id == Self.mediaActivityID {
            isCompactInfoVisible = false
        }
        refreshPresentation()
    }

    func cycleActivity(forward: Bool) {
        let visible = displayedActivities
        guard visible.count > 1 else { return }
        let index = visible.firstIndex { $0.id == currentActivity?.id } ?? 0
        let next = (index + (forward ? 1 : -1) + visible.count) % visible.count
        selectedActivityID = visible[next].id
    }

    // MARK: HUD

    func showHUD(
        kind: HUDKind,
        level: Double,
        isMuted: Bool = false,
        isActive: Bool = true,
        duration: Duration? = nil,
        pushedLimit: HUDPayload.LimitEdge? = nil
    ) {
        let duration = duration ?? .milliseconds(Int(preferences.hudDuration * 1000))
        let clamped = min(max(level, 0), 1)
        // Ogni pressione oltre 0% o 100% fa "tirare" l'isola verso quel lato (come su iPhone).
        // Contatore monotono: non torna a zero quando l'HUD si chiude, altrimenti il ritorno a zero
        // farebbe partire un rimbalzo non richiesto.
        var edge = hud?.limitEdge
        if let pushedLimit {
            if lastPushedLimit != pushedLimit { lastPushedLimit = pushedLimit }
            if limitHoldEdge != pushedLimit { limitHoldEdge = pushedLimit }
            limitPushCount += 1
            edge = pushedLimit
            // Sicurezza: se il rilascio del tasto non arriva, l'isola torna comunque a posto.
            releaseLimit(after: .seconds(1))
        }
        let token = limitPushCount
        hud = HUDPayload(
            kind: kind,
            level: clamped,
            isMuted: isMuted,
            isActive: isActive,
            bounceToken: token,
            limitEdge: edge
        )
        isCompactInfoVisible = false
        refreshPresentation()

        hudDismissTask?.cancel()
        hudDismissTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self else { return }
            self.hud = nil
            self.refreshPresentation()
        }
    }

    /// Fine della spinta oltre il limite (tasto rilasciato): l'isola torna alla sua larghezza.
    func releaseLimit(after delay: Duration? = nil) {
        limitReleaseTask?.cancel()
        guard let delay else {
            if limitHoldEdge != nil { limitHoldEdge = nil }
            return
        }
        limitReleaseTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.limitHoldEdge != nil else { return }
            self.limitHoldEdge = nil
        }
    }

    /// Mantiene visibile l'HUD mentre l'utente trascina la barra (es. volume dall'isola).
    func extendHUD() {
        guard let current = hud else { return }
        showHUD(kind: current.kind, level: current.level, isMuted: current.isMuted, isActive: current.isActive)
    }

    // MARK: Espansione

    func expand() {
        collapseTask?.cancel()
        hoverExpandTask?.cancel()
        returnToActiveTask?.cancel()
        guard !isExpanded else { return }
        isExpanded = true
        isCompactInfoVisible = false
        refreshPresentation()
    }

    func collapse() {
        collapseTask?.cancel()
        hoverExpandTask?.cancel()
        guard isExpanded else { return }
        isExpanded = false
        isModuleIndicatorVisible = false
        refreshPresentation()
        returnToActiveTask?.cancel()
        returnToActiveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            self?.returnToActiveModule()
        }
    }

    func toggleExpansion() {
        isExpanded ? collapse() : expand()
    }

    func pointerEntered() {
        // Feedback aptico appena il cursore arriva sull'isola, anche senza aprirla.
        if !isPointerInside, !isExpanded, preferences.hapticFeedback {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
        isPointerInside = true
        collapseTask?.cancel()
        guard preferences.expandOnHover, !isExpanded else { return }
        hoverExpandTask?.cancel()
        hoverExpandTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, self.isPointerInside else { return }
            self.expand()
        }
    }

    func pointerExited() {
        isPointerInside = false
        hoverExpandTask?.cancel()
        isCompactInfoVisible = false
        guard isExpanded else { return }
        collapseTask?.cancel()
        collapseTask = Task { [weak self] in
            // Uscire di poco dal bordo (es. per raggiungere un pulsante in basso) non chiude il menu:
            // si aspetta finché il cursore resta nella fascia attorno all'isola.
            try? await Task.sleep(for: .milliseconds(650))
            while !Task.isCancelled, let self, self.isPointerNearIsland?() == true {
                try? await Task.sleep(for: .milliseconds(300))
            }
            guard !Task.isCancelled, let self, !self.isPointerInside, !self.isDropTargeted else { return }
            self.collapse()
        }
    }

    // MARK: Gesture

    func handle(_ gesture: NotchGesture) {
        switch gesture {
        case .swipe(.down):
            // Isola aperta: widget successivo (scorrimento verticale). Chiusa: la apre.
            guard preferences.verticalSwipeEnabled else { return }
            if isExpanded {
                cycleModule(forward: true, viaSwipe: true)
            } else if !dismissedActivities.isEmpty, !activities.isEmpty {
                // Isola nascosta con lo swipe su: il primo swipe giù la fa ricomparire.
                withAnimation(.smooth(duration: 0.35)) {
                    dismissedActivities.removeAll()
                    refreshPresentation()
                }
            } else {
                expand()
            }
        case .swipe(.up):
            guard preferences.verticalSwipeEnabled || preferences.swipeToDismissActivity else { return }
            if isExpanded {
                if preferences.verticalSwipeEnabled { collapse() }
            } else if preferences.swipeToDismissActivity {
                dismissCurrentActivity()
            }
        case .swipe(.right):
            swipeTrack(forward: true)
        case .swipe(.left):
            swipeTrack(forward: false)
        case .scroll(let delta):
            if isExpanded {
                if selectedModule?.onScroll?(delta) != true {
                    cycleModule(forward: delta < 0)
                }
            } else if let scrollAdjustmentHandler {
                scrollAdjustmentHandler(delta)
            } else {
                cycleActivity(forward: delta < 0)
            }
        case .pinch(let magnification):
            magnification > 0 ? expand() : collapse()
        }
    }

    /// Swipe orizzontale: cambia brano solo con il widget musica aperto (destra = successivo,
    /// sinistra = precedente). A isola chiusa o su un altro widget non fa nulla.
    private func swipeTrack(forward: Bool) {
        guard isExpanded, selectedModule?.id == Self.mediaModuleID else { return }
        trackSwipeHandler?(forward)
    }

    // MARK: Stato

    /// Le preferenze che filtrano le attività (attività a riposo, più recente) sono cambiate.
    func preferencesDidChange() {
        refreshPresentation()
    }

    /// Durante la schermata di blocco (e l'animazione di sblocco) l'isola resta a riposo: dopo il
    /// lucchetto le attività "crescono" dal notch invece di comparire di colpo.
    private(set) var isRevealHeld = false
    /// App a tutto schermo con "Nascondi a tutto schermo": la pillola resta a riposo (nessuna
    /// attività visibile), ma l'isola si apre ancora con cursore, clic e gesture e mostra gli HUD.
    private(set) var isFullscreenQuiet = false

    func setFullscreenQuiet(_ quiet: Bool) {
        guard quiet != isFullscreenQuiet else { return }
        isFullscreenQuiet = quiet
        refreshPresentation()
    }

    /// I menu dell'app in primo piano arrivano fino al notch (es. Xcode): la pillola resta grande
    /// quanto il notch per non coprirli; cursore, clic, gesture e HUD funzionano come sempre.
    private(set) var isMenuBarQuiet = false

    func setMenuBarQuiet(_ quiet: Bool) {
        guard quiet != isMenuBarQuiet else { return }
        isMenuBarQuiet = quiet
        refreshPresentation()
    }

    func holdReveal() {
        guard !isRevealHeld else { return }
        isRevealHeld = true
        refreshPresentation()
    }

    func releaseReveal() {
        guard isRevealHeld else { return }
        isRevealHeld = false
        refreshPresentation()
    }

    private func refreshPresentation() {
        let next: NotchPresentation
        if let hud {
            next = .hud(hud)
        } else if isRevealHeld {
            next = .idle
        } else if isFullscreenQuiet || isMenuBarQuiet, !isExpanded {
            next = .idle
        } else if isExpanded {
            next = .expanded
        } else if !displayedActivities.isEmpty {
            next = .compact
        } else {
            next = .idle
        }
        if next != presentation {
            if case .hud(let payload) = next { lastHUD = payload }
            if next.phase != presentation.phase, presentation.phase != .idle {
                fadingPhase = presentation.phase
                let token = UUID()
                fadingToken = token
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(340))
                    guard let self, self.fadingToken == token else { return }
                    self.fadingPhase = nil
                }
            }
            presentation = next
        }
    }
}
