import AppKit
import SwiftUI

@main
struct NotchIslandApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        let preferences = appDelegate.services.preferences
        MenuBarExtra(
            isInserted: Binding(get: { !preferences.hideMenuBarIcon }, set: { preferences.hideMenuBarIcon = !$0 })
        ) {
            StatusMenuContent(services: appDelegate.services)
        } label: {
            Image(nsImage: MenuBarIcon.image)
                .accessibilityLabel("NotchIsland")
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsRootView(dependencies: appDelegate.services.settingsDependencies)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let services = AppServices()

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Agent app (`LSUIElement`): nessuna icona nel Dock finché non si aprono le Impostazioni.
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        services.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        services.stop()
    }

    /// Riaprendo l'app (Finder, Launchpad, Spotlight) si aprono le Impostazioni: è l'unico accesso
    /// quando l'icona della barra dei menu è nascosta.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SettingsActivation.openFromAppKit()
        return false
    }
}

/// Costruisce e collega tutti i servizi dell'app. Ogni servizio è event-driven: nessun timer.
@MainActor
final class AppServices {
    let preferences = NotchPreferences.shared
    let system = SystemActivityMonitor()
    let power = PowerSourceMonitor()
    let permissions = PermissionsCenter()
    let audio = AudioOutputController()
    let display = DisplayBrightnessController()
    let location = LocationProvider()

    let model: NotchViewModel
    let controls: SystemControls
    let nowPlaying: NowPlayingEngine
    let timer: TimerEngine
    let tray: FileTrayStore
    let clipboard = ClipboardHistory()
    let weather: WeatherEngine
    let calendar: CalendarEngine
    let timeToLeave: TimeToLeaveEngine
    let focus: FocusMonitor
    let stats: SystemStatsEngine

    private let hud: HUDCoordinator
    private let battery: BatteryAlertController
    private let iCloudSync: ICloudSettingsSync
    private let lockScreen: LockScreenOverlayController
    private let widgetPublisher: WidgetSnapshotPublisher
    private let panelController: NotchPanelController
    private lazy var permissionsWindow = PermissionsWindowController(permissions: permissions)
    #if DEBUG
    private lazy var debugCommands = DebugCommands(services: self)
    #endif

    init() {
        model = NotchViewModel(preferences: preferences)
        controls = SystemControls(audio: audio, display: display)
        nowPlaying = NowPlayingEngine(model: model, preferences: preferences)
        timer = TimerEngine(model: model, preferences: preferences)
        tray = FileTrayStore(model: model, preferences: preferences)
        stats = SystemStatsEngine(system: system)
        weather = WeatherEngine(location: location, preferences: preferences, model: model, system: system)
        calendar = CalendarEngine(model: model, preferences: preferences)
        timeToLeave = TimeToLeaveEngine(calendar: calendar, location: location, preferences: preferences, model: model)
        focus = FocusMonitor(model: model, preferences: preferences)
        hud = HUDCoordinator(
            model: model,
            preferences: preferences,
            permissions: permissions,
            audio: audio,
            microphone: MicrophoneActivityMonitor(),
            camera: CameraActivityMonitor(),
            bluetooth: BluetoothBatteryMonitor(),
            display: display
        )
        battery = BatteryAlertController(model: model, preferences: preferences, power: power, system: system)
        iCloudSync = ICloudSettingsSync(preferences: preferences)
        lockScreen = LockScreenOverlayController(
            model: model,
            preferences: preferences,
            system: system,
            weather: weather,
            focus: focus,
            nowPlaying: nowPlaying,
            power: power,
            controls: controls
        )
        widgetPublisher = WidgetSnapshotPublisher(
            preferences: preferences,
            weather: weather,
            calendar: calendar,
            focus: focus,
            nowPlaying: nowPlaying
        )
        panelController = NotchPanelController(
            model: model,
            preferences: preferences,
            system: system,
            environment: NotchContainerEnvironment(nowPlaying: nowPlaying, controls: controls),
            geometryEngine: NotchGeometryEngine()
        )
    }

    var settingsDependencies: SettingsDependencies {
        SettingsDependencies(
            preferences: preferences,
            permissions: permissions,
            model: model,
            calendar: calendar,
            location: location,
            weather: weather,
            focus: focus,
            showPermissions: { [weak self] in self?.showPermissions() },
            previewLockScreen: { [weak self] in self?.lockScreen.preview() }
        )
    }

    func start() {
        system.start()
        power.start()

        model.register(NowPlayingModule.descriptor(
            engine: nowPlaying,
            controls: controls,
            preferences: preferences,
            system: system
        ))
        model.register(TimerModule.descriptor(engine: timer, model: model))
        model.register(FileTrayModule.descriptor(store: tray, model: model))
        model.register(ClipboardModule.descriptor(history: clipboard))
        clipboard.start()
        model.register(ProductivityModules.calendar(engine: calendar, travel: timeToLeave))
        model.register(ProductivityModules.weather(engine: weather, location: location, preferences: preferences))
        model.register(SystemStatsModule.descriptor(engine: stats, model: model, preferences: preferences))

        hud.start()
        battery.start()
        nowPlaying.start()

        panelController.dropHandler = { [weak self] event in
            self?.handleDrop(event) ?? false
        }
        panelController.start()

        iCloudSync.start()
        location.start()
        weather.start()
        calendar.start()
        timeToLeave.start()
        focus.start()
        lockScreen.start()
        widgetPublisher.start()

        if !permissions.isAccessibilityTrusted {
            showPermissions()
        }
        #if DEBUG
        debugCommands.start()
        #endif
    }

    func stop() {
        panelController.stop()
        lockScreen.stop()
        widgetPublisher.stop()
        timeToLeave.stop()
        calendar.stop()
        weather.stop()
        focus.stop()
        location.stop()
        iCloudSync.stop()
        nowPlaying.stop()
        clipboard.stop()
        battery.stop()
        hud.stop()
        power.stop()
        system.stop()
    }

    #if DEBUG
    func debugMisplaceLockIsland() { lockScreen.debugMisplace() }
    #endif

    func showPermissions() {
        permissionsWindow.show()
    }

    /// File trascinati sull'isola: si apre il File Tray e i file vengono parcheggiati.
    private func handleDrop(_ event: NotchDropEvent) -> Bool {
        switch event {
        case .entered:
            model.setDropTargeted(true)
            model.present(moduleID: FileTrayStore.moduleID)
            return true
        case .exited:
            model.setDropTargeted(false)
            return true
        case .perform(let urls):
            model.setDropTargeted(false)
            tray.add(urls)
            return true
        }
    }
}
