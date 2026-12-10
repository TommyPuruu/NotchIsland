import Foundation
import Observation

/// Come l'isola si presenta sullo schermo.
enum IslandPresentationStyle: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Si fonde con il notch fisico quando presente, pillola flottante altrimenti.
    case automatic
    /// Pillola Dynamic Island staccata dal bordo anche sui Mac con notch.
    case alwaysPill

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: "Automatica (notch fisico o pillola)"
        case .alwaysPill: "Sempre pillola Dynamic Island"
        }
    }
}

/// Su quali display mostrare l'isola.
enum DisplayStrategy: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Display con la finestra attiva: segue le app senza tracciare il cursore.
    case followActiveWindow
    case builtInDisplay
    case mainDisplay
    case allDisplays

    var id: String { rawValue }

    var title: String {
        switch self {
        case .followActiveWindow: "Display attivo"
        case .builtInDisplay: "Display integrato"
        case .mainDisplay: "Display principale"
        case .allDisplays: "Tutti i display"
        }
    }
}

/// Mezzo di trasporto per il Time-to-Leave.
enum TransportMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case automobile
    case walking
    case transit

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automobile: "Auto"
        case .walking: "A piedi"
        case .transit: "Mezzi pubblici"
        }
    }

    var symbol: String {
        switch self {
        case .automobile: "car.fill"
        case .walking: "figure.walk"
        case .transit: "tram.fill"
        }
    }
}

enum TemperatureUnit: String, CaseIterable, Codable, Sendable, Identifiable {
    case celsius
    case fahrenheit

    var id: String { rawValue }
    var title: String { self == .celsius ? "Celsius (°C)" : "Fahrenheit (°F)" }

    func format(celsius value: Double) -> String {
        let converted = self == .celsius ? value : value * 9 / 5 + 32
        return "\(Int(converted.rounded()))°"
    }
}

/// Cosa mostra la pillola compatta quando non ci sono avvisi.
enum IdleActivity: String, CaseIterable, Codable, Sendable, Identifiable {
    case none
    case playing
    case calendar
    /// Copertina Spotify a sinistra e prossimo evento a destra, nella stessa pillola compatta.
    case duo

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: "Nessuna"
        case .playing: "Musica"
        case .calendar: "Calendario"
        case .duo: "Duo"
        }
    }

    var symbol: String {
        switch self {
        case .none: "nosign"
        case .playing: "play.fill"
        case .calendar: "calendar"
        case .duo: "square.split.2x1.fill"
        }
    }
}

/// Riempimento della barra degli HUD.
enum HUDBarStyle: String, CaseIterable, Codable, Sendable, Identifiable {
    case white
    case accent

    var id: String { rawValue }
    var title: String { self == .white ? "Bianco" : "Accento" }
}

/// Dove compaiono le icone dei widget nell'isola aperta.
enum TabIndicatorPosition: String, CaseIterable, Codable, Sendable, Identifiable {
    case left
    case right
    case top
    /// Nessuna icona: si cambia widget solo con lo swipe o la rotella.
    case hidden

    var id: String { rawValue }

    var title: String {
        switch self {
        case .left: "Sinistra"
        case .right: "Destra"
        case .top: "In alto"
        case .hidden: "Nascoste"
        }
    }
}

/// Velocità delle animazioni dell'isola.
enum HUDAnimation: String, CaseIterable, Codable, Sendable, Identifiable {
    case smooth
    case fast
    case instant

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smooth: "Morbida"
        case .fast: "Rapida"
        case .instant: "Istantanea"
        }
    }

    var symbol: String {
        switch self {
        case .smooth: "scribble.variable"
        case .fast: "hare.fill"
        case .instant: "bolt.fill"
        }
    }
}

enum HUDSymbolSizing: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Icona sempre della stessa dimensione.
    case retain
    /// L'icona cresce con il livello (es. il sole della luminosità).
    case scale

    var id: String { rawValue }
    var title: String { self == .retain ? "Dimensione fissa" : "Scala con il livello" }
}

/// Materiale dei widget sulla schermata di blocco.
enum LockScreenStyle: String, CaseIterable, Codable, Sendable, Identifiable {
    case glass
    case clear
    case frosted

    var id: String { rawValue }

    var title: String {
        switch self {
        case .glass: "Vetro"
        case .clear: "Trasparente"
        case .frosted: "Smerigliato"
        }
    }
}

/// Parametri che cambiano la geometria fisica dell'isola: quando cambiano, i pannelli vanno ricalcolati.
struct GeometrySignature: Equatable, Sendable {
    let style: IslandPresentationStyle
    let pillTopMargin: Double
    let pillCornerRadius: Double
    let notchWidthAdjustment: Double
    let notchHeightAdjustment: Double
    let forceSimulatedNotch: Bool
}

/// Preferenze persistite in `UserDefaults` con chiavi `notch.*`.
/// `ICloudSettingsSync` le replica su `NSUbiquitousKeyValueStore`; `reload()` le rilegge dopo un
/// import JSON o un cambio arrivato da un altro Mac.
@MainActor
@Observable
final class NotchPreferences {
    static let shared = NotchPreferences()
    static let keyPrefix = "notch."
    /// Chiavi legate al singolo Mac o allo stato locale: escluse da export e iCloud.
    static let localOnlyKeys: Set<String> = [
        "notch.trayItems", "notch.iCloudSyncEnabled", "notch.notchWidthAdjustment", "notch.notchHeightAdjustment"
    ]

    private enum Key: String {
        case presentationStyle
        case pillTopMargin
        case pillCornerRadius
        case overshoot
        case expandOnHover
        case displayStrategy
        case notchWidthAdjustment
        case notchHeightAdjustment
        case hapticFeedback
        case maxConcurrentActivities
        case moduleOrder
        case disabledModuleIDs
        case hudVolumeEnabled
        case hudBrightnessEnabled
        case hudKeyboardEnabled
        case hudBluetoothEnabled
        case hudPrivacyEnabled
        case liveWaveformsEnabled
        case scrollAdjustsVolume
        case spotifyHoverInfoEnabled
        case spotifyFlipAnimationEnabled
        case batteryAlertLowPowerMode
        case batteryAlertPowerSource
        case batteryAlertLowLevel
        case batteryLowThreshold
        case batteryAlertSendsNotification
        case converterDestinationPath
        case trayPersistsItems
        case pomodoroWorkMinutes
        case timerPresets
        case studyPresets
        case pomodoroBreakMinutes
        case pomodoroLongBreakMinutes
        case timerSoundEnabled
        case calendarEnabled
        case selectedCalendarIDs
        case eventAlertMinutes
        case timeToLeaveEnabled
        case timeToLeaveThresholdMinutes
        case travelBufferMinutes
        case transportMode
        case weatherEnabled
        case temperatureUnit
        case focusIndicatorEnabled
        case lockScreenEnabled
        case lockScreenShowsWeather
        case lockScreenShowsFocus
        case lockScreenShowsMusic
        case widgetOpacity
        case iCloudSyncEnabled
        case verticalSwipeEnabled
        case hideMenuBarIcon
        case hideFromScreenCapture
        case hideInFullscreen
        case hideInMissionControl
        case forceSimulatedNotch
        case idleActivity
        case idleMostRecent
        case useAccentColor
        case naturalMovement
        case swipeToDismissActivity
        case hudDuration
        case hudBarStyle
        case hudAnimation
        case tabIndicatorPosition
        case hudShowPercentage
        case hudHideLabel
        case hudSymbolSizing
        case batteryAlertsEnabled
        case batteryAlertDuration
        case hideBatteryPercentage
        case bluetoothAlertDuration
        case spotifyShowsSystemSliders
        case lockScreenShowsBattery
        case lockScreenShowsConnectivity
        case lockScreenStyle
        case lockScreenIdleMinutes
        case lockScreenShowsVolume
        case playSoundOnUnlock

        var storageKey: String { "notch.\(rawValue)" }
    }

    @ObservationIgnored private let defaults: UserDefaults

    /// Notch fisico o pillola Dynamic Island.
    var presentationStyle: IslandPresentationStyle = .automatic {
        didSet { defaults.set(presentationStyle.rawValue, forKey: Key.presentationStyle.storageKey) }
    }

    /// Distanza (pt) tra il bordo superiore (o il notch fisico) e la pillola.
    var pillTopMargin: Double = 6 {
        didSet { defaults.set(pillTopMargin, forKey: Key.pillTopMargin.storageKey) }
    }

    /// Raggio della pillola in pt; 0 = capsula perfetta.
    var pillCornerRadius: Double = 0 {
        didSet { defaults.set(pillCornerRadius, forKey: Key.pillCornerRadius.storageKey) }
    }

    /// Rimbalzo elastico 0…1 (0 = smorzamento critico).
    var overshoot: Double = 0.3 {
        didSet { defaults.set(overshoot, forKey: Key.overshoot.storageKey) }
    }

    /// Espande l'isola quando il cursore si ferma sopra.
    var expandOnHover: Bool = false {
        didSet { defaults.set(expandOnHover, forKey: Key.expandOnHover.storageKey) }
    }

    /// Display su cui mostrare l'isola.
    var displayStrategy: DisplayStrategy = .followActiveWindow {
        didSet { defaults.set(displayStrategy.rawValue, forKey: Key.displayStrategy.storageKey) }
    }

    /// Calibrazione manuale larghezza notch (pt).
    var notchWidthAdjustment: Double = 0 {
        didSet { defaults.set(notchWidthAdjustment, forKey: Key.notchWidthAdjustment.storageKey) }
    }

    /// Calibrazione manuale altezza notch (pt).
    var notchHeightAdjustment: Double = 0 {
        didSet { defaults.set(notchHeightAdjustment, forKey: Key.notchHeightAdjustment.storageKey) }
    }

    /// Feedback aptico del trackpad sulle gesture.
    var hapticFeedback: Bool = true {
        didSet { defaults.set(hapticFeedback, forKey: Key.hapticFeedback.storageKey) }
    }

    /// Live Activities simultanee massime.
    var maxConcurrentActivities: Int = 2 {
        didSet { defaults.set(maxConcurrentActivities, forKey: Key.maxConcurrentActivities.storageKey) }
    }

    /// Ordine dei widget nella vista espansa (identificativi).
    var moduleOrder: [String] = [] {
        didSet { defaults.set(moduleOrder, forKey: Key.moduleOrder.storageKey) }
    }

    static let defaultTimerPresets: [Double] = [5, 15, 30, 45]
    static let defaultStudyPresets: [Double] = [25, 50]
    static let maximumTimerPresets = 5
    static let maximumStudyPresets = 4

    /// Durate rapide del timer, in minuti (pulsanti nel widget).
    var timerPresets: [Double] = NotchPreferences.defaultTimerPresets {
        didSet { defaults.set(timerPresets, forKey: Key.timerPresets.storageKey) }
    }

    /// Durate rapide delle sessioni di studio, in minuti.
    var studyPresets: [Double] = NotchPreferences.defaultStudyPresets {
        didSet { defaults.set(studyPresets, forKey: Key.studyPresets.storageKey) }
    }

    /// Widget disattivati.
    var disabledModuleIDs: [String] = [] {
        didSet { defaults.set(disabledModuleIDs, forKey: Key.disabledModuleIDs.storageKey) }
    }

    /// Sostituisce l'OSD del volume (richiede Accessibilità).
    var hudVolumeEnabled: Bool = true {
        didSet { defaults.set(hudVolumeEnabled, forKey: Key.hudVolumeEnabled.storageKey) }
    }

    /// Sostituisce l'OSD della luminosità.
    var hudBrightnessEnabled: Bool = true {
        didSet { defaults.set(hudBrightnessEnabled, forKey: Key.hudBrightnessEnabled.storageKey) }
    }

    /// Sostituisce l'OSD della retroilluminazione tastiera.
    var hudKeyboardEnabled: Bool = true {
        didSet { defaults.set(hudKeyboardEnabled, forKey: Key.hudKeyboardEnabled.storageKey) }
    }

    /// Batteria AirPods/accessori alla connessione.
    var hudBluetoothEnabled: Bool = true {
        didSet { defaults.set(hudBluetoothEnabled, forKey: Key.hudBluetoothEnabled.storageKey) }
    }

    /// Indicatori microfono/fotocamera in uso.
    var hudPrivacyEnabled: Bool = true {
        didSet { defaults.set(hudPrivacyEnabled, forKey: Key.hudPrivacyEnabled.storageKey) }
    }

    /// Forme d'onda live (spente in Risparmio energetico).
    var liveWaveformsEnabled: Bool = true {
        didSet { defaults.set(liveWaveformsEnabled, forKey: Key.liveWaveformsEnabled.storageKey) }
    }

    /// La rotella sull'isola compatta regola il volume.
    var scrollAdjustsVolume: Bool = true {
        didSet { defaults.set(scrollAdjustsVolume, forKey: Key.scrollAdjustsVolume.storageKey) }
    }

    /// Passando sulla copertina compaiono titolo e album.
    var spotifyHoverInfoEnabled: Bool = true {
        didSet { defaults.set(spotifyHoverInfoEnabled, forKey: Key.spotifyHoverInfoEnabled.storageKey) }
    }

    /// Rotazione 3D della copertina al cambio brano.
    var spotifyFlipAnimationEnabled: Bool = true {
        didSet { defaults.set(spotifyFlipAnimationEnabled, forKey: Key.spotifyFlipAnimationEnabled.storageKey) }
    }

    /// Avviso quando si attiva o disattiva il Risparmio energetico.
    var batteryAlertLowPowerMode: Bool = true {
        didSet { defaults.set(batteryAlertLowPowerMode, forKey: Key.batteryAlertLowPowerMode.storageKey) }
    }

    /// Avviso quando si collega o scollega l'alimentatore.
    var batteryAlertPowerSource: Bool = true {
        didSet { defaults.set(batteryAlertPowerSource, forKey: Key.batteryAlertPowerSource.storageKey) }
    }

    /// Avviso quando la batteria scende sotto la soglia.
    var batteryAlertLowLevel: Bool = true {
        didSet { defaults.set(batteryAlertLowLevel, forKey: Key.batteryAlertLowLevel.storageKey) }
    }

    /// Soglia (%) dell'avviso di batteria scarica.
    var batteryLowThreshold: Double = 35 {
        didSet { defaults.set(batteryLowThreshold, forKey: Key.batteryLowThreshold.storageKey) }
    }

    /// Invia anche una notifica di sistema per la batteria scarica.
    var batteryAlertSendsNotification: Bool = false {
        didSet { defaults.set(batteryAlertSendsNotification, forKey: Key.batteryAlertSendsNotification.storageKey) }
    }

    /// Cartella del Convertitore; vuota = accanto all'originale.
    var converterDestinationPath: String = "" {
        didSet { defaults.set(converterDestinationPath, forKey: Key.converterDestinationPath.storageKey) }
    }

    /// Il File Tray ricorda i file tra un avvio e l'altro.
    var trayPersistsItems: Bool = true {
        didSet { defaults.set(trayPersistsItems, forKey: Key.trayPersistsItems.storageKey) }
    }

    /// Durata sessione Pomodoro.
    var pomodoroWorkMinutes: Double = 25 {
        didSet { defaults.set(pomodoroWorkMinutes, forKey: Key.pomodoroWorkMinutes.storageKey) }
    }

    /// Durata pausa breve.
    var pomodoroBreakMinutes: Double = 5 {
        didSet { defaults.set(pomodoroBreakMinutes, forKey: Key.pomodoroBreakMinutes.storageKey) }
    }

    /// Durata pausa lunga.
    var pomodoroLongBreakMinutes: Double = 15 {
        didSet { defaults.set(pomodoroLongBreakMinutes, forKey: Key.pomodoroLongBreakMinutes.storageKey) }
    }

    /// Suono a fine timer.
    var timerSoundEnabled: Bool = true {
        didSet { defaults.set(timerSoundEnabled, forKey: Key.timerSoundEnabled.storageKey) }
    }

    /// Modulo e Live Activity del calendario.
    var calendarEnabled: Bool = true {
        didSet { defaults.set(calendarEnabled, forKey: Key.calendarEnabled.storageKey) }
    }

    /// Calendari mostrati; vuoto = tutti.
    var selectedCalendarIDs: [String] = [] {
        didSet { defaults.set(selectedCalendarIDs, forKey: Key.selectedCalendarIDs.storageKey) }
    }

    /// Minuti prima di un evento in cui compare il conto alla rovescia.
    var eventAlertMinutes: Double = 15 {
        didSet { defaults.set(eventAlertMinutes, forKey: Key.eventAlertMinutes.storageKey) }
    }

    /// Avvisi “è ora di partire” per eventi con un luogo.
    var timeToLeaveEnabled: Bool = true {
        didSet { defaults.set(timeToLeaveEnabled, forKey: Key.timeToLeaveEnabled.storageKey) }
    }

    /// Anticipo dell'avviso rispetto all'orario di partenza.
    var timeToLeaveThresholdMinutes: Double = 10 {
        didSet { defaults.set(timeToLeaveThresholdMinutes, forKey: Key.timeToLeaveThresholdMinutes.storageKey) }
    }

    /// Margine aggiunto al tempo di percorrenza.
    var travelBufferMinutes: Double = 5 {
        didSet { defaults.set(travelBufferMinutes, forKey: Key.travelBufferMinutes.storageKey) }
    }

    /// Mezzo per il calcolo del tempo di percorrenza.
    var transportMode: TransportMode = .automobile {
        didSet { defaults.set(transportMode.rawValue, forKey: Key.transportMode.storageKey) }
    }

    /// Meteo e avvisi precipitazioni.
    var weatherEnabled: Bool = true {
        didSet { defaults.set(weatherEnabled, forKey: Key.weatherEnabled.storageKey) }
    }

    /// Unità di temperatura.
    var temperatureUnit: TemperatureUnit = .celsius {
        didSet { defaults.set(temperatureUnit.rawValue, forKey: Key.temperatureUnit.storageKey) }
    }

    /// Indicatore della modalità Full Immersion attiva.
    var focusIndicatorEnabled: Bool = true {
        didSet { defaults.set(focusIndicatorEnabled, forKey: Key.focusIndicatorEnabled.storageKey) }
    }

    /// Widget sopra la schermata di blocco.
    var lockScreenEnabled: Bool = true {
        didSet { defaults.set(lockScreenEnabled, forKey: Key.lockScreenEnabled.storageKey) }
    }

    /// Widget meteo sulla Lock Screen.
    var lockScreenShowsWeather: Bool = true {
        didSet { defaults.set(lockScreenShowsWeather, forKey: Key.lockScreenShowsWeather.storageKey) }
    }

    /// Widget Full Immersion sulla Lock Screen.
    var lockScreenShowsFocus: Bool = true {
        didSet { defaults.set(lockScreenShowsFocus, forKey: Key.lockScreenShowsFocus.storageKey) }
    }

    /// Controlli Spotify sulla Lock Screen.
    var lockScreenShowsMusic: Bool = true {
        didSet { defaults.set(lockScreenShowsMusic, forKey: Key.lockScreenShowsMusic.storageKey) }
    }

    /// Opacità dei widget (Lock Screen e WidgetKit).
    var widgetOpacity: Double = 0.75 {
        didSet { defaults.set(widgetOpacity, forKey: Key.widgetOpacity.storageKey) }
    }

    /// Sincronizza le preferenze tra i Mac via iCloud.
    var iCloudSyncEnabled: Bool = false {
        didSet { defaults.set(iCloudSyncEnabled, forKey: Key.iCloudSyncEnabled.storageKey) }
    }

    /// Swipe giù espande, swipe su comprime.
    var verticalSwipeEnabled: Bool = true {
        didSet { defaults.set(verticalSwipeEnabled, forKey: Key.verticalSwipeEnabled.storageKey) }
    }

    /// Nasconde l'icona nella barra dei menu (riapri l'app per le Impostazioni).
    var hideMenuBarIcon: Bool = false {
        didSet { defaults.set(hideMenuBarIcon, forKey: Key.hideMenuBarIcon.storageKey) }
    }

    /// Esclude l'isola da screenshot e registrazioni dello schermo.
    var hideFromScreenCapture: Bool = false {
        didSet { defaults.set(hideFromScreenCapture, forKey: Key.hideFromScreenCapture.storageKey) }
    }

    /// Nasconde l'isola quando un'app è a tutto schermo.
    var hideInFullscreen: Bool = true {
        didSet { defaults.set(hideInFullscreen, forKey: Key.hideInFullscreen.storageKey) }
    }

    /// Nasconde l'isola in Mission Control.
    var hideInMissionControl: Bool = true {
        didSet { defaults.set(hideInMissionControl, forKey: Key.hideInMissionControl.storageKey) }
    }

    /// Disegna un notch simulato sui display che non ne hanno uno.
    var forceSimulatedNotch: Bool = false {
        didSet { defaults.set(forceSimulatedNotch, forKey: Key.forceSimulatedNotch.storageKey) }
    }

    /// Cosa mostra la pillola compatta.
    var idleActivity: IdleActivity = .playing {
        didSet { defaults.set(idleActivity.rawValue, forKey: Key.idleActivity.storageKey) }
    }

    /// Mostra l'attività aggiornata più di recente invece di quella con priorità.
    var idleMostRecent: Bool = false {
        didSet { defaults.set(idleMostRecent, forKey: Key.idleMostRecent.storageKey) }
    }

    /// Usa il colore d'accento di sistema per barre e controlli.
    var useAccentColor: Bool = false {
        didSet { defaults.set(useAccentColor, forKey: Key.useAccentColor.storageKey) }
    }

    /// Le gesture seguono la direzione delle dita.
    var naturalMovement: Bool = true {
        didSet { defaults.set(naturalMovement, forKey: Key.naturalMovement.storageKey) }
    }

    /// Swipe su sulla pillola compatta per nascondere l'attività.
    var swipeToDismissActivity: Bool = true {
        didSet { defaults.set(swipeToDismissActivity, forKey: Key.swipeToDismissActivity.storageKey) }
    }

    /// Durata degli HUD in secondi.
    var hudDuration: Double = 1.5 {
        didSet { defaults.set(hudDuration, forKey: Key.hudDuration.storageKey) }
    }

    /// Riempimento della barra degli HUD.
    var hudBarStyle: HUDBarStyle = .white {
        didSet { defaults.set(hudBarStyle.rawValue, forKey: Key.hudBarStyle.storageKey) }
    }

    /// Velocità delle animazioni.
    var hudAnimation: HUDAnimation = .smooth {
        didSet { defaults.set(hudAnimation.rawValue, forKey: Key.hudAnimation.storageKey) }
    }

    /// Posizione delle icone dei widget nell'isola aperta.
    var tabIndicatorPosition: TabIndicatorPosition = .left {
        didSet { defaults.set(tabIndicatorPosition.rawValue, forKey: Key.tabIndicatorPosition.storageKey) }
    }

    /// Mostra la percentuale accanto alla barra.
    var hudShowPercentage: Bool = false {
        didSet { defaults.set(hudShowPercentage, forKey: Key.hudShowPercentage.storageKey) }
    }

    /// Nasconde il nome del controllo nell'HUD.
    var hudHideLabel: Bool = true {
        didSet { defaults.set(hudHideLabel, forKey: Key.hudHideLabel.storageKey) }
    }

    /// Dimensione dell'icona dell'HUD.
    var hudSymbolSizing: HUDSymbolSizing = .scale {
        didSet { defaults.set(hudSymbolSizing.rawValue, forKey: Key.hudSymbolSizing.storageKey) }
    }

    /// Avvisi batteria nell'isola.
    var batteryAlertsEnabled: Bool = true {
        didSet { defaults.set(batteryAlertsEnabled, forKey: Key.batteryAlertsEnabled.storageKey) }
    }

    /// Durata degli avvisi batteria in secondi.
    var batteryAlertDuration: Double = 3.5 {
        didSet { defaults.set(batteryAlertDuration, forKey: Key.batteryAlertDuration.storageKey) }
    }

    /// Nasconde la percentuale negli avvisi batteria.
    var hideBatteryPercentage: Bool = false {
        didSet { defaults.set(hideBatteryPercentage, forKey: Key.hideBatteryPercentage.storageKey) }
    }

    /// Durata dell'avviso batteria Bluetooth in secondi.
    var bluetoothAlertDuration: Double = 3 {
        didSet { defaults.set(bluetoothAlertDuration, forKey: Key.bluetoothAlertDuration.storageKey) }
    }

    /// Slider di volume e luminosità nella scheda Spotify.
    var spotifyShowsSystemSliders: Bool = false {
        didSet { defaults.set(spotifyShowsSystemSliders, forKey: Key.spotifyShowsSystemSliders.storageKey) }
    }

    /// Widget batteria sulla Lock Screen.
    var lockScreenShowsBattery: Bool = true {
        didSet { defaults.set(lockScreenShowsBattery, forKey: Key.lockScreenShowsBattery.storageKey) }
    }

    /// Widget dispositivo audio sulla Lock Screen.
    var lockScreenShowsConnectivity: Bool = true {
        didSet { defaults.set(lockScreenShowsConnectivity, forKey: Key.lockScreenShowsConnectivity.storageKey) }
    }

    /// Materiale dei widget sulla Lock Screen.
    var lockScreenStyle: LockScreenStyle = .glass {
        didSet { defaults.set(lockScreenStyle.rawValue, forKey: Key.lockScreenStyle.storageKey) }
    }

    /// Minuti dopo i quali i widget della Lock Screen si nascondono.
    var lockScreenIdleMinutes: Double = 5 {
        didSet { defaults.set(lockScreenIdleMinutes, forKey: Key.lockScreenIdleMinutes.storageKey) }
    }

    /// Slider del volume nel widget musica della Lock Screen.
    var lockScreenShowsVolume: Bool = false {
        didSet { defaults.set(lockScreenShowsVolume, forKey: Key.lockScreenShowsVolume.storageKey) }
    }

    /// Suono allo sblocco del Mac.
    var playSoundOnUnlock: Bool = false {
        didSet { defaults.set(playSoundOnUnlock, forKey: Key.playSoundOnUnlock.storageKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        reload()
    }

    /// Rilegge tutti i valori da `UserDefaults` (import JSON, modifiche da iCloud).
    func reload() {
        presentationStyle = IslandPresentationStyle(rawValue: defaults.string(forKey: Key.presentationStyle.storageKey) ?? "") ?? .automatic
        pillTopMargin = double(.pillTopMargin, fallback: 6, range: 0...40)
        pillCornerRadius = double(.pillCornerRadius, fallback: 0, range: 0...40)
        overshoot = double(.overshoot, fallback: 0.3, range: 0...1)
        expandOnHover = bool(.expandOnHover, fallback: false)
        displayStrategy = DisplayStrategy(rawValue: defaults.string(forKey: Key.displayStrategy.storageKey) ?? "") ?? .followActiveWindow
        notchWidthAdjustment = double(.notchWidthAdjustment, fallback: 0, range: -40...40)
        notchHeightAdjustment = double(.notchHeightAdjustment, fallback: 0, range: -10...10)
        hapticFeedback = bool(.hapticFeedback, fallback: true)
        maxConcurrentActivities = Int(double(.maxConcurrentActivities, fallback: 2, range: 2...4))
        moduleOrder = defaults.stringArray(forKey: Key.moduleOrder.storageKey) ?? []
        timerPresets = Self.presets(defaults.array(forKey: Key.timerPresets.storageKey), fallback: Self.defaultTimerPresets, limit: Self.maximumTimerPresets)
        studyPresets = Self.presets(defaults.array(forKey: Key.studyPresets.storageKey), fallback: Self.defaultStudyPresets, limit: Self.maximumStudyPresets)
        disabledModuleIDs = defaults.stringArray(forKey: Key.disabledModuleIDs.storageKey) ?? []
        hudVolumeEnabled = bool(.hudVolumeEnabled, fallback: true)
        hudBrightnessEnabled = bool(.hudBrightnessEnabled, fallback: true)
        hudKeyboardEnabled = bool(.hudKeyboardEnabled, fallback: true)
        hudBluetoothEnabled = bool(.hudBluetoothEnabled, fallback: true)
        hudPrivacyEnabled = bool(.hudPrivacyEnabled, fallback: true)
        liveWaveformsEnabled = bool(.liveWaveformsEnabled, fallback: true)
        scrollAdjustsVolume = bool(.scrollAdjustsVolume, fallback: true)
        spotifyHoverInfoEnabled = bool(.spotifyHoverInfoEnabled, fallback: true)
        spotifyFlipAnimationEnabled = bool(.spotifyFlipAnimationEnabled, fallback: true)
        batteryAlertLowPowerMode = bool(.batteryAlertLowPowerMode, fallback: true)
        batteryAlertPowerSource = bool(.batteryAlertPowerSource, fallback: true)
        batteryAlertLowLevel = bool(.batteryAlertLowLevel, fallback: true)
        batteryLowThreshold = double(.batteryLowThreshold, fallback: 35, range: 5...80)
        batteryAlertSendsNotification = bool(.batteryAlertSendsNotification, fallback: false)
        converterDestinationPath = defaults.string(forKey: Key.converterDestinationPath.storageKey) ?? ""
        trayPersistsItems = bool(.trayPersistsItems, fallback: true)
        pomodoroWorkMinutes = double(.pomodoroWorkMinutes, fallback: 25, range: 1...120)
        pomodoroBreakMinutes = double(.pomodoroBreakMinutes, fallback: 5, range: 1...60)
        pomodoroLongBreakMinutes = double(.pomodoroLongBreakMinutes, fallback: 15, range: 1...90)
        timerSoundEnabled = bool(.timerSoundEnabled, fallback: true)
        calendarEnabled = bool(.calendarEnabled, fallback: true)
        selectedCalendarIDs = defaults.stringArray(forKey: Key.selectedCalendarIDs.storageKey) ?? []
        eventAlertMinutes = double(.eventAlertMinutes, fallback: 15, range: 1...120)
        timeToLeaveEnabled = bool(.timeToLeaveEnabled, fallback: true)
        timeToLeaveThresholdMinutes = double(.timeToLeaveThresholdMinutes, fallback: 10, range: 0...60)
        travelBufferMinutes = double(.travelBufferMinutes, fallback: 5, range: 0...30)
        transportMode = TransportMode(rawValue: defaults.string(forKey: Key.transportMode.storageKey) ?? "") ?? .automobile
        weatherEnabled = bool(.weatherEnabled, fallback: true)
        temperatureUnit = TemperatureUnit(rawValue: defaults.string(forKey: Key.temperatureUnit.storageKey) ?? "") ?? .celsius
        focusIndicatorEnabled = bool(.focusIndicatorEnabled, fallback: true)
        lockScreenEnabled = bool(.lockScreenEnabled, fallback: true)
        lockScreenShowsWeather = bool(.lockScreenShowsWeather, fallback: true)
        lockScreenShowsFocus = bool(.lockScreenShowsFocus, fallback: true)
        lockScreenShowsMusic = bool(.lockScreenShowsMusic, fallback: true)
        widgetOpacity = double(.widgetOpacity, fallback: 0.75, range: 0...1)
        iCloudSyncEnabled = bool(.iCloudSyncEnabled, fallback: false)
        verticalSwipeEnabled = bool(.verticalSwipeEnabled, fallback: true)
        hideMenuBarIcon = bool(.hideMenuBarIcon, fallback: false)
        hideFromScreenCapture = bool(.hideFromScreenCapture, fallback: false)
        hideInFullscreen = bool(.hideInFullscreen, fallback: true)
        hideInMissionControl = bool(.hideInMissionControl, fallback: true)
        forceSimulatedNotch = bool(.forceSimulatedNotch, fallback: false)
        idleActivity = IdleActivity(rawValue: defaults.string(forKey: Key.idleActivity.storageKey) ?? "") ?? .playing
        idleMostRecent = bool(.idleMostRecent, fallback: false)
        useAccentColor = bool(.useAccentColor, fallback: false)
        naturalMovement = bool(.naturalMovement, fallback: true)
        swipeToDismissActivity = bool(.swipeToDismissActivity, fallback: true)
        hudDuration = double(.hudDuration, fallback: 1.5, range: 0.5...5)
        hudBarStyle = HUDBarStyle(rawValue: defaults.string(forKey: Key.hudBarStyle.storageKey) ?? "") ?? .white
        hudAnimation = HUDAnimation(rawValue: defaults.string(forKey: Key.hudAnimation.storageKey) ?? "") ?? .smooth
        tabIndicatorPosition = TabIndicatorPosition(rawValue: defaults.string(forKey: Key.tabIndicatorPosition.storageKey) ?? "") ?? .left
        hudShowPercentage = bool(.hudShowPercentage, fallback: false)
        hudHideLabel = bool(.hudHideLabel, fallback: true)
        hudSymbolSizing = HUDSymbolSizing(rawValue: defaults.string(forKey: Key.hudSymbolSizing.storageKey) ?? "") ?? .scale
        batteryAlertsEnabled = bool(.batteryAlertsEnabled, fallback: true)
        batteryAlertDuration = double(.batteryAlertDuration, fallback: 3.5, range: 1...10)
        hideBatteryPercentage = bool(.hideBatteryPercentage, fallback: false)
        bluetoothAlertDuration = double(.bluetoothAlertDuration, fallback: 3, range: 1...10)
        spotifyShowsSystemSliders = bool(.spotifyShowsSystemSliders, fallback: false)
        lockScreenShowsBattery = bool(.lockScreenShowsBattery, fallback: true)
        lockScreenShowsConnectivity = bool(.lockScreenShowsConnectivity, fallback: true)
        lockScreenStyle = LockScreenStyle(rawValue: defaults.string(forKey: Key.lockScreenStyle.storageKey) ?? "") ?? .glass
        lockScreenIdleMinutes = double(.lockScreenIdleMinutes, fallback: 5, range: 1...30)
        lockScreenShowsVolume = bool(.lockScreenShowsVolume, fallback: false)
        playSoundOnUnlock = bool(.playSoundOnUnlock, fallback: false)
    }

    // MARK: Derivati

    var geometrySignature: GeometrySignature {
        GeometrySignature(
            style: presentationStyle,
            pillTopMargin: pillTopMargin,
            pillCornerRadius: pillCornerRadius,
            notchWidthAdjustment: notchWidthAdjustment,
            notchHeightAdjustment: notchHeightAdjustment,
            forceSimulatedNotch: forceSimulatedNotch
        )
    }

    /// Cartella risolta per il Convertitore (`nil` = accanto all'originale).
    var converterDestinationURL: URL? {
        converterDestinationPath.isEmpty ? nil : URL(fileURLWithPath: converterDestinationPath, isDirectory: true)
    }

    func isCalendarSelected(_ id: String) -> Bool {
        selectedCalendarIDs.isEmpty || selectedCalendarIDs.contains(id)
    }

    func isModuleEnabled(_ id: String) -> Bool {
        !disabledModuleIDs.contains(id)
    }

    func setModule(_ id: String, enabled: Bool) {
        var disabled = Set(disabledModuleIDs)
        if enabled { disabled.remove(id) } else { disabled.insert(id) }
        disabledModuleIDs = disabled.sorted()
    }

    /// Durate valide (1…599 min), senza doppioni, al massimo `limit`.
    private static func presets(_ raw: [Any]?, fallback: [Double], limit: Int) -> [Double] {
        guard let raw else { return fallback }
        var seen = Set<Double>()
        let values = raw.compactMap { ($0 as? NSNumber)?.doubleValue }
            .map { min(max($0.rounded(), 1), 599) }
            .filter { seen.insert($0).inserted }
        return values.isEmpty ? fallback : Array(values.prefix(limit))
    }

    /// Ordina gli identificativi secondo `moduleOrder`; i widget non ancora ordinati vanno in coda.
    func ordered(_ ids: [String]) -> [String] {
        let rank = Dictionary(uniqueKeysWithValues: moduleOrder.enumerated().map { ($1, $0) })
        return ids.enumerated()
            .sorted { (rank[$0.element] ?? 1_000 + $0.offset) < (rank[$1.element] ?? 1_000 + $1.offset) }
            .map(\.element)
    }

    // MARK: Import / export

    /// Valori sincronizzabili (tutte le chiavi `notch.*` tranne quelle locali).
    func exportableValues() -> [String: Any] {
        defaults.dictionaryRepresentation().filter {
            $0.key.hasPrefix(Self.keyPrefix) && !Self.localOnlyKeys.contains($0.key) && !$0.key.hasPrefix("notch.cache.")
        }
    }

    func exportJSON() throws -> Data {
        try JSONSerialization.data(withJSONObject: exportableValues(), options: [.prettyPrinted, .sortedKeys])
    }

    func importJSON(_ data: Data) throws {
        guard let values = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        apply(values)
    }

    /// Applica valori esterni (JSON o iCloud) e aggiorna le proprietà osservate.
    func apply(_ values: [String: Any]) {
        for (key, value) in values where key.hasPrefix(Self.keyPrefix) && !Self.localOnlyKeys.contains(key) {
            defaults.set(value, forKey: key)
        }
        reload()
    }

    // MARK: Lettura tipizzata

    private func double(_ key: Key, fallback: Double, range: ClosedRange<Double>) -> Double {
        guard defaults.object(forKey: key.storageKey) != nil else { return fallback }
        return min(max(defaults.double(forKey: key.storageKey), range.lowerBound), range.upperBound)
    }

    private func bool(_ key: Key, fallback: Bool) -> Bool {
        guard defaults.object(forKey: key.storageKey) != nil else { return fallback }
        return defaults.bool(forKey: key.storageKey)
    }
}
