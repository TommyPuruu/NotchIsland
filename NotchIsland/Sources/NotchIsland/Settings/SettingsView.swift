import AppKit
import Observation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Sezioni

enum SettingsSection: String, CaseIterable, Identifiable, Hashable {
    case general
    case battery
    case connectivity
    case focus
    case display
    case sound
    case widgets
    case nowPlaying
    case calendar
    case weather
    case fileTray
    case timer
    case lockScreen
    case about

    enum Group: String, CaseIterable {
        case main
        case notifications
        case liveActivities
        case app

        var title: String? {
            switch self {
            case .main: nil
            case .notifications: "Notifiche"
            case .liveActivities: "Live Activities"
            case .app: "NotchIsland"
            }
        }
    }

    var id: String { rawValue }

    var group: Group {
        switch self {
        case .general: .main
        case .battery, .connectivity, .focus, .display, .sound: .notifications
        case .widgets, .nowPlaying, .calendar, .weather, .fileTray, .timer, .lockScreen: .liveActivities
        case .about: .app
        }
    }

    var title: String {
        switch self {
        case .general: "Generali"
        case .battery: "Batteria"
        case .connectivity: "Connettività"
        case .focus: "Focus"
        case .display: "Display"
        case .sound: "Suono"
        case .widgets: "Widget"
        case .nowPlaying: "In riproduzione"
        case .calendar: "Calendario"
        case .weather: "Meteo"
        case .fileTray: "File Tray"
        case .timer: "Timer"
        case .lockScreen: "Lock Screen"
        case .about: "Informazioni"
        }
    }

    /// Una riga di descrizione sotto il titolo della pagina.
    var subtitle: String {
        switch self {
        case .general: "Avvio, aspetto dell'isola, gesture e calibrazione del notch."
        case .battery: "Avvisi temporanei per carica, alimentatore e Risparmio energetico."
        case .connectivity: "Batteria di AirPods e accessori Bluetooth, microfono e fotocamera."
        case .focus: "Mostra nell'isola la modalità Full immersione attiva."
        case .display: "Luminosità, retroilluminazione e aspetto degli indicatori."
        case .sound: "Volume dall'isola e controlli nella scheda musica."
        case .widgets: "Quali widget mostrare, in che ordine e dove mettere le loro icone."
        case .nowPlaying: "Brani in riproduzione da Spotify e Musica."
        case .calendar: "Calendari da mostrare e avvisi prima degli eventi."
        case .weather: "Unità e fonte delle previsioni."
        case .fileTray: "File parcheggiati nell'isola e convertitore di formati."
        case .timer: "Timer, cronometro e sessioni di studio."
        case .lockScreen: "Widget e stile della schermata di blocco."
        case .about: "Versione, permessi e privacy."
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .battery: "bolt.fill"
        case .connectivity: "headphones"
        case .focus: "moon.fill"
        case .display: "sun.max.fill"
        case .sound: "speaker.wave.2.fill"
        case .widgets: "square.grid.2x2.fill"
        case .nowPlaying: "play.fill"
        case .calendar: "calendar"
        case .weather: "cloud.sun.fill"
        case .fileTray: "tray.full.fill"
        case .timer: "timer"
        case .lockScreen: "lock.fill"
        case .about: "info.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .general: .gray
        case .battery: .orange
        case .connectivity: .green
        case .focus: .indigo
        case .display: .purple
        case .sound: .pink
        case .widgets: .blue
        case .nowPlaying: .red
        case .calendar: Color(red: 0.95, green: 0.3, blue: 0.3)
        case .weather: .cyan
        case .fileTray: .gray
        case .timer: .orange
        case .lockScreen: Color(white: 0.15)
        case .about: .gray
        }
    }
}

/// Verde acqua degli interruttori e delle selezioni.
enum SettingsPalette {
    static let accent = Color(red: 0.33, green: 0.77, blue: 0.68)
    static let pageBackground = Color(nsColor: .windowBackgroundColor)
    static let cardBackground = Color(nsColor: .controlBackgroundColor)
    static let cardBorder = Color(nsColor: .separatorColor).opacity(0.6)
}

/// Dipendenze mostrate nelle Impostazioni (stati di permessi e dati).
@MainActor
struct SettingsDependencies {
    let preferences: NotchPreferences
    let permissions: PermissionsCenter
    let model: NotchViewModel
    let calendar: CalendarEngine
    let location: LocationProvider
    let weather: WeatherEngine
    let focus: FocusMonitor
    let showPermissions: @MainActor () -> Void
    let previewLockScreen: @MainActor () -> Void
}

/// Stato della finestra Impostazioni (le preferenze vere vivono in `NotchPreferences`).
@MainActor
@Observable
final class SettingsModel {
    var section: SettingsSection? = .general
    private(set) var launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
    private(set) var message: String?

    func refreshLoginItem() {
        launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            message = nil
        } catch {
            message = "Avvio al login: \(error.localizedDescription). Sposta l'app in Applicazioni e riprova."
        }
        refreshLoginItem()
    }

    func exportSettings(_ preferences: NotchPreferences) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "NotchIsland-impostazioni.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try preferences.exportJSON().write(to: url, options: .atomic)
            message = "Impostazioni esportate in \(url.lastPathComponent)."
        } catch {
            message = "Esportazione non riuscita: \(error.localizedDescription)"
        }
    }

    func importSettings(_ preferences: NotchPreferences) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try preferences.importJSON(Data(contentsOf: url))
            message = "Impostazioni importate."
        } catch {
            message = "File non valido: \(error.localizedDescription)"
        }
    }

    func chooseConverterFolder(_ preferences: NotchPreferences) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Usa questa cartella"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        preferences.converterDestinationPath = url.path
    }
}

// MARK: - Radice (scena Settings)

struct SettingsRootView: View {
    let dependencies: SettingsDependencies

    @State private var model = SettingsModel()

    var body: some View {
        NavigationSplitView {
            List(selection: $model.section) {
                SidebarHeader()
                    .listRowSeparator(.hidden)
                    .selectionDisabled()
                ForEach(SettingsSection.Group.allCases, id: \.self) { group in
                    // La scheda Focus non è mostrata: macOS non permette di leggere la modalità attiva
                    // senza l'Accesso completo al disco.
                    let items = SettingsSection.allCases.filter { $0.group == group && $0 != .focus }
                    if let title = group.title {
                        Section(title) { rows(items) }
                    } else {
                        rows(items)
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 270)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            SettingsPage(section: model.section ?? .general, model: model, dependencies: dependencies)
                .id(model.section)
        }
        .tint(SettingsPalette.accent)
        .toolbar(removing: .title)
        .toolbar(removing: .sidebarToggle)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .frame(minWidth: 780, minHeight: 560)
        .onAppear {
            SettingsActivation.willOpen()
            model.refreshLoginItem()
            dependencies.permissions.refreshAccessibility()
        }
        .onDisappear {
            SettingsActivation.didClose()
        }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: SettingsDebug.selectSection)) { note in
            if let raw = note.object as? String, let section = SettingsSection(rawValue: raw) {
                model.section = section
            }
        }
        #endif
    }

    @ViewBuilder
    private func rows(_ items: [SettingsSection]) -> some View {
        ForEach(items) { section in
            Label {
                Text(section.title)
            } icon: {
                SectionIcon(section: section, size: 22)
            }
            .tag(section)
        }
    }
}

#if DEBUG
enum SettingsDebug {
    static let selectSection = Notification.Name("notch.settings.selectSection")
}
#endif

/// Icona e nome dell'app in cima alla barra laterale.
private struct SidebarHeader: View {
    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 1) {
                Text("NotchIsland")
                    .font(.system(size: 14, weight: .semibold))
                Text("Versione \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
    }
}

private struct SectionIcon: View {
    let section: SettingsSection
    let size: CGFloat

    var body: some View {
        Image(systemName: section.symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .fill(section.tint.gradient)
                    .shadow(color: .black.opacity(0.15), radius: 1, y: 0.5)
            )
    }
}

// MARK: - Pagine

private struct SettingsPage: View {
    let section: SettingsSection
    let model: SettingsModel
    let dependencies: SettingsDependencies

    private var preferences: NotchPreferences { dependencies.preferences }

    private func bind<Value>(_ keyPath: ReferenceWritableKeyPath<NotchPreferences, Value>) -> Binding<Value> {
        let preferences = preferences
        return Binding(get: { preferences[keyPath: keyPath] }, set: { preferences[keyPath: keyPath] = $0 })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PageHero(section: section, master: masterToggle)
                if section == .general {
                    IslandPreviewCard()
                }
                switch section {
                case .general: general
                case .battery: battery
                case .connectivity: connectivity
                case .focus: focus
                case .display: display
                case .sound: sound
                case .widgets: widgets
                case .nowPlaying: nowPlaying
                case .calendar: calendar
                case .weather: weather
                case .fileTray: fileTray
                case .timer: timer
                case .lockScreen: lockScreen
                case .about: about
                }
                if let message = model.message {
                    Label(message, systemImage: "info.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 22)
            .padding(.bottom, 32)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        // Niente fascia vuota in alto: la barra della finestra è trasparente e senza titolo,
        // quindi il contenuto può partire dal bordo superiore.
        .ignoresSafeArea(.container, edges: .top)
        .scrollContentBackground(.hidden)
        .background(SettingsPalette.pageBackground)
        .toggleStyle(SettingsToggleStyle())
        .labeledContentStyle(SettingsLabeledContentStyle())
    }

    /// Interruttore principale accanto al titolo della pagina.
    private var masterToggle: Binding<Bool>? {
        switch section {
        case .battery: bind(\.batteryAlertsEnabled)
        case .connectivity: bind(\.hudBluetoothEnabled)
        case .focus: bind(\.focusIndicatorEnabled)
        case .display: bind(\.hudBrightnessEnabled)
        case .sound: bind(\.hudVolumeEnabled)
        case .calendar: bind(\.calendarEnabled)
        case .weather: bind(\.weatherEnabled)
        case .lockScreen: bind(\.lockScreenEnabled)
        default: nil
        }
    }

    // MARK: Generali

    @ViewBuilder
    private var general: some View {
        SettingsCard("Sistema") {
            Toggle("Apri al login", isOn: Binding(get: { model.launchAtLoginEnabled }, set: { model.setLaunchAtLogin($0) }))
            Toggle("Sincronizza le impostazioni via iCloud", isOn: bind(\.iCloudSyncEnabled))
            Toggle("Nascondi icona nella barra dei menu", isOn: bind(\.hideMenuBarIcon))
            Toggle("A tutto schermo mostra solo il notch", isOn: bind(\.hideInFullscreen))
            Toggle("Nascondi nelle catture dello schermo", isOn: bind(\.hideFromScreenCapture))
            Toggle("Forza notch simulato", isOn: bind(\.forceSimulatedNotch))
            CardPicker(
                options: [DisplayStrategy.builtInDisplay, .mainDisplay, .followActiveWindow],
                selection: bind(\.displayStrategy),
                title: { $0.title }
            ) { option, _ in
                Image(systemName: option == .builtInDisplay ? "laptopcomputer" : option == .mainDisplay ? "display" : "display.2")
                    .font(.system(size: 20))
            }
        }
        SettingsCard {
            Toggle("Più recente", isOn: bind(\.idleMostRecent))
            CardPicker(options: IdleActivity.allCases, selection: bind(\.idleActivity), title: { $0.title }) { option, _ in
                IdleActivityPreview(option: option)
            }
        } header: {
            Text("Attività a riposo")
        } footer: {
            Text("Cosa mostra la pillola compatta. Duo: copertina a sinistra e prossimo evento a destra.")
        }
        SettingsCard("Comportamento") {
            Toggle("Feedback aptico", isOn: bind(\.hapticFeedback))
            Toggle("Espandi il notch al passaggio del cursore", isOn: bind(\.expandOnHover))
            LabeledContent("Stile isola") {
                Picker("", selection: bind(\.presentationStyle)) {
                    ForEach(IslandPresentationStyle.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            ValueSliderRow(title: "Margine superiore pillola", value: bind(\.pillTopMargin), range: 0...40, step: 1, format: .points)
        }
        SettingsCard {
            Toggle("Usa colore d'accento", isOn: bind(\.useAccentColor))
            Toggle("Movimento naturale", isOn: bind(\.naturalMovement))
            Toggle("Swipe per aprire e chiudere", isOn: bind(\.verticalSwipeEnabled))
            Toggle("Swipe su per nascondere l'isola (swipe giù per riaverla)", isOn: bind(\.swipeToDismissActivity))
        } header: {
            Text("Gesture")
        } footer: {
            Text("Due dita sull'isola: giù apre o passa al widget successivo, su chiude. Lo swipe orizzontale cambia brano solo sul widget Spotify.")
        }
        SettingsCard("Calibrazione notch") {
            ValueSliderRow(title: "Larghezza", value: bind(\.notchWidthAdjustment), range: -40...40, step: 1, format: .signedPoints)
            ValueSliderRow(title: "Altezza", value: bind(\.notchHeightAdjustment), range: -10...10, step: 1, format: .signedPoints)
        }
        SettingsCard("Configurazione") {
            HStack {
                Button("Esporta JSON…") { model.exportSettings(preferences) }
                Button("Importa JSON…") { model.importSettings(preferences) }
                Spacer()
                Button("Permessi…") { dependencies.showPermissions() }
            }
        }
    }

    // MARK: Notifiche

    @ViewBuilder
    private var battery: some View {
        SettingsCard {
            ValueSliderRow(title: "Durata", value: bind(\.batteryAlertDuration), range: 1...10, step: 0.5, format: .seconds)
            Toggle("Avvisa con batteria scarica", isOn: bind(\.batteryAlertLowLevel))
            ValueSliderRow(title: "Soglia batteria scarica", value: bind(\.batteryLowThreshold), range: 5...80, step: 5, format: .percentValue)
                .disabled(!preferences.batteryAlertLowLevel)
            Toggle("Nascondi percentuale", isOn: bind(\.hideBatteryPercentage))
        }
        .disabled(!preferences.batteryAlertsEnabled)
        SettingsCard {
            Toggle("Risparmio energetico attivato o disattivato", isOn: bind(\.batteryAlertLowPowerMode))
            Toggle("Alimentatore collegato o scollegato", isOn: bind(\.batteryAlertPowerSource))
            Toggle("Notifica di sistema con batteria scarica", isOn: bind(\.batteryAlertSendsNotification))
        } header: {
            Text("Quando mostrarla")
        } footer: {
            Text("La batteria non è mai fissa nell'isola: compare solo in questi casi.")
        }
        .disabled(!preferences.batteryAlertsEnabled)
    }

    @ViewBuilder
    private var connectivity: some View {
        SettingsCard {
            ValueSliderRow(title: "Durata", value: bind(\.bluetoothAlertDuration), range: 1...10, step: 0.5, format: .seconds)
        } footer: {
            Text("Batteria di AirPods e accessori Bluetooth quando si collegano.")
        }
        .disabled(!preferences.hudBluetoothEnabled)
        SettingsCard("Privacy") {
            Toggle("Microfono e fotocamera in uso", isOn: bind(\.hudPrivacyEnabled))
        }
    }

    @ViewBuilder
    private var focus: some View {
        SettingsCard {
            if dependencies.focus.isReadable {
                LabeledContent("Attivo ora") {
                    if let mode = dependencies.focus.current {
                        Label(mode.name, systemImage: mode.symbol).foregroundStyle(mode.tint)
                    } else {
                        Text("Nessuno").foregroundStyle(.secondary)
                    }
                }
            } else {
                HStack {
                    Label("Per leggere la modalità attiva serve l'Accesso completo al disco.", systemImage: "lock.shield")
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Apri…") { dependencies.focus.openFullDiskAccessSettings() }
                }
            }
        }
    }

    /// Aspetto degli HUD (vale per volume, luminosità e tastiera).
    @ViewBuilder
    private var display: some View {
        SettingsCard {
            Toggle("Retroilluminazione tastiera", isOn: bind(\.hudKeyboardEnabled))
            if !dependencies.permissions.isAccessibilityTrusted {
                Label("Serve il permesso Accessibilità per sostituire l'OSD di sistema.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        }
        SettingsCard("HUD") {
            ValueSliderRow(title: "Durata", value: bind(\.hudDuration), range: 0.5...5, step: 0.1, format: .seconds)
            CardPicker(options: HUDBarStyle.allCases, selection: bind(\.hudBarStyle), title: { $0.title }) { option, _ in
                Capsule()
                    .fill(option == .white ? Color.white : Color.accentColor)
                    .frame(width: 54, height: 6)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)
            }
            CardPicker(options: HUDAnimation.allCases, selection: bind(\.hudAnimation), title: { $0.title }) { option, _ in
                Image(systemName: option.symbol).font(.system(size: 18))
            }
            Toggle("Mostra percentuale", isOn: bind(\.hudShowPercentage))
            Toggle("Nascondi etichetta", isOn: bind(\.hudHideLabel))
            CardPicker(options: HUDSymbolSizing.allCases, selection: bind(\.hudSymbolSizing), title: { $0.title }) { option, _ in
                HStack(spacing: 10) {
                    Image(systemName: "sun.max.fill").font(.system(size: 11))
                    Image(systemName: "sun.max.fill").font(.system(size: option == .scale ? 18 : 11))
                }
            }
            ValueSliderRow(title: "Rimbalzo", value: bind(\.overshoot), range: 0...1, step: 0.05, format: .percent)
        }
    }

    @ViewBuilder
    private var sound: some View {
        SettingsCard {
            Toggle("Mostra il numero del volume", isOn: bind(\.hudShowPercentage))
            Toggle("La rotella sull'isola compatta regola il volume", isOn: bind(\.scrollAdjustsVolume))
            Toggle("Slider volume e luminosità nella scheda musica", isOn: bind(\.spotifyShowsSystemSliders))
        } footer: {
            Text("Volume e luminosità si regolano anche trascinando la barra dell'HUD.")
        }
    }

    // MARK: Live Activities

    @ViewBuilder
    private var widgets: some View {
        let ordered = preferences.ordered(dependencies.model.registeredModules.map(\.id))
        let modules = ordered.compactMap { id in dependencies.model.registeredModules.first { $0.id == id } }
        SettingsCard {
            ForEach(Array(modules.enumerated()), id: \.element.id) { index, module in
                HStack(spacing: 10) {
                    Image(systemName: module.systemImage)
                        .frame(width: 20)
                        .foregroundStyle(.secondary)
                    Text(module.title)
                    Spacer()
                    Button { move(ordered, from: index, by: -1) } label: { Image(systemName: "chevron.up") }
                        .buttonStyle(.borderless)
                        .disabled(index == 0)
                    Button { move(ordered, from: index, by: 1) } label: { Image(systemName: "chevron.down") }
                        .buttonStyle(.borderless)
                        .disabled(index == modules.count - 1)
                    Toggle("", isOn: Binding(
                        get: { preferences.isModuleEnabled(module.id) },
                        set: { preferences.setModule(module.id, enabled: $0) }
                    ))
                    .labelsHidden()
                }
            }
        } header: {
            Text("Widget attivi e ordine")
        } footer: {
            Text("Un widget alla volta: si passa al successivo con lo swipe giù o la rotella.")
        }
        SettingsCard {
            CardPicker(options: TabIndicatorPosition.allCases, selection: bind(\.tabIndicatorPosition), title: { $0.title }) { option, _ in
                TabPositionPreview(position: option)
            }
        } header: {
            Text("Icone dei widget")
        } footer: {
            Text("Compaiono quando cambi widget o passi il cursore sopra; un clic porta direttamente a quel widget.")
        }
        SettingsCard {
            LabeledContent("Attività visibili (pillola + bolle)") {
                HStack(spacing: 8) {
                    Text("\(preferences.maxConcurrentActivities)").monospacedDigit().foregroundStyle(.secondary)
                    Stepper("", value: bind(\.maxConcurrentActivities), in: 2...4).labelsHidden()
                }
            }
        }
    }

    private func move(_ ordered: [String], from index: Int, by offset: Int) {
        let target = index + offset
        guard ordered.indices.contains(index), ordered.indices.contains(target) else { return }
        var order = ordered
        order.swapAt(index, target)
        preferences.moduleOrder = order
    }

    @ViewBuilder
    private var nowPlaying: some View {
        SettingsCard {
            Toggle("Titolo e album al passaggio sulla copertina", isOn: bind(\.spotifyHoverInfoEnabled))
            Toggle("Rotazione 3D della copertina", isOn: bind(\.spotifyFlipAnimationEnabled))
            Toggle("Forme d'onda live", isOn: bind(\.liveWaveformsEnabled))
        } header: {
            Text("Riproduzione")
        } footer: {
            Text("Spotify e Musica si aggiornano da soli a ogni cambio di brano.")
        }
        SettingsCard("Permesso") {
            LabeledContent("Automazione Spotify") {
                Text(automationStatus).foregroundStyle(.secondary)
            }
            Button("Verifica o concedi accesso") {
                Task { await dependencies.permissions.checkAutomation(for: ScriptedPlayer.spotify.bundleID, askIfNeeded: true) }
            }
        }
    }

    private var automationStatus: String {
        switch dependencies.permissions.automation[ScriptedPlayer.spotify.bundleID] {
        case .granted: "Concesso"
        case .denied: "Negato: abilitalo in Privacy › Automazione"
        case .notDetermined: "Da confermare"
        case .appNotRunning, .none: "Avvia Spotify per verificare"
        }
    }

    @ViewBuilder
    private var calendar: some View {
        SettingsCard {
            ValueSliderRow(title: "Avviso prima dell'evento", value: bind(\.eventAlertMinutes), range: 1...60, step: 1, format: .minutes)
            if dependencies.calendar.hasEventAccess {
                ForEach(dependencies.calendar.calendars) { calendar in
                    Toggle(isOn: calendarBinding(calendar.id)) {
                        HStack(spacing: 6) {
                            Circle().fill(calendar.color).frame(width: 9, height: 9)
                            Text(calendar.title)
                            Text(calendar.source).foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                Button("Consenti accesso al calendario") {
                    Task { await dependencies.calendar.requestAccess() }
                }
            }
        }
        .disabled(!preferences.calendarEnabled)
        SettingsCard("È ora di partire") {
            Toggle("Avvisa quando è ora di partire", isOn: bind(\.timeToLeaveEnabled))
            LabeledContent("Mezzo") {
                Picker("", selection: bind(\.transportMode)) {
                    ForEach(TransportMode.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            ValueSliderRow(title: "Anticipo dell'avviso", value: bind(\.timeToLeaveThresholdMinutes), range: 0...60, step: 1, format: .minutes)
            ValueSliderRow(title: "Margine di viaggio", value: bind(\.travelBufferMinutes), range: 0...30, step: 1, format: .minutes)
        }
        .disabled(!preferences.calendarEnabled)
    }

    private func calendarBinding(_ id: String) -> Binding<Bool> {
        let preferences = preferences
        let allIDs = dependencies.calendar.calendars.map(\.id)
        return Binding(
            get: { preferences.isCalendarSelected(id) },
            set: { isOn in
                var selected = preferences.selectedCalendarIDs.isEmpty ? Set(allIDs) : Set(preferences.selectedCalendarIDs)
                if isOn { selected.insert(id) } else { selected.remove(id) }
                // Tutti selezionati = lista vuota, così i calendari aggiunti in futuro compaiono da soli.
                preferences.selectedCalendarIDs = selected.count == allIDs.count ? [] : selected.sorted()
            }
        )
    }

    @ViewBuilder
    private var weather: some View {
        SettingsCard {
            LabeledContent("Unità") {
                Picker("", selection: bind(\.temperatureUnit)) {
                    ForEach(TemperatureUnit.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            LabeledContent("Fonte") {
                Text(weatherSourceText).foregroundStyle(.secondary)
            }
        } footer: {
            Text("Aggiornato al massimo ogni 45 minuti (90 con il Risparmio energetico) o quando apri il widget.")
        }
        .disabled(!preferences.weatherEnabled)
    }

    private var weatherSourceText: String {
        switch dependencies.weather.snapshot?.source {
        case .weatherKit: "Apple WeatherKit"
        case .openMeteo: "Open-Meteo"
        case .none: dependencies.weather.lastError ?? "In attesa della posizione"
        }
    }

    @ViewBuilder
    private var fileTray: some View {
        SettingsCard {
            Toggle("Ricorda i file parcheggiati dopo il riavvio", isOn: bind(\.trayPersistsItems))
        }
        SettingsCard("Convertitore formati") {
            LabeledContent("Destinazione") {
                HStack {
                    Text(preferences.converterDestinationPath.isEmpty
                        ? "Accanto al file originale"
                        : (preferences.converterDestinationPath as NSString).abbreviatingWithTildeInPath)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Scegli…") { model.chooseConverterFolder(preferences) }
                    if !preferences.converterDestinationPath.isEmpty {
                        Button("Ripristina") { preferences.converterDestinationPath = "" }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var timer: some View {
        SettingsCard {
            PresetEditor(
                values: bind(\.timerPresets),
                limit: NotchPreferences.maximumTimerPresets,
                tint: .orange
            )
        } header: {
            Text("Timer rapidi")
        } footer: {
            Text("I pulsanti del widget Timer (fino a 5). Qualsiasi altra durata si imposta con le rotelle.")
        }
        SettingsCard {
            PresetEditor(
                values: bind(\.studyPresets),
                limit: NotchPreferences.maximumStudyPresets,
                tint: .red
            )
        } header: {
            Text("Sessioni di studio rapide")
        } footer: {
            Text("Un clic sul pulsante nel widget avvia lo studio con quella durata (fino a 4).")
        }
        SettingsCard("Studio") {
            ValueSliderRow(title: "Sessione", value: bind(\.pomodoroWorkMinutes), range: 5...90, step: 1, format: .minutes)
            ValueSliderRow(title: "Pausa breve", value: bind(\.pomodoroBreakMinutes), range: 1...30, step: 1, format: .minutes)
            ValueSliderRow(title: "Pausa lunga", value: bind(\.pomodoroLongBreakMinutes), range: 5...60, step: 1, format: .minutes)
        }
        SettingsCard {
            Toggle("Suono a fine timer", isOn: bind(\.timerSoundEnabled))
        }
    }

    @ViewBuilder
    private var lockScreen: some View {
        SettingsCard {
            Toggle("Suono allo sblocco", isOn: bind(\.playSoundOnUnlock))
        }
        .disabled(!preferences.lockScreenEnabled)
        SettingsCard {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Anteprima")
                    Text("Mostra per qualche secondo widget e lucchetto come sulla schermata di blocco.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    dependencies.previewLockScreen()
                } label: {
                    Label("Mostra anteprima", systemImage: "eye")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        SettingsCard("Widget") {
            WidgetToggleRow(title: "Batteria", section: .battery, isOn: bind(\.lockScreenShowsBattery))
            WidgetToggleRow(title: "Connettività", section: .connectivity, isOn: bind(\.lockScreenShowsConnectivity))
            WidgetToggleRow(title: "In riproduzione", section: .nowPlaying, isOn: bind(\.lockScreenShowsMusic))
            WidgetToggleRow(title: "Meteo", section: .weather, isOn: bind(\.lockScreenShowsWeather))
            CardPicker(options: LockScreenStyle.allCases, selection: bind(\.lockScreenStyle), title: { $0.title }) { option, _ in
                LockStylePreview(style: option)
            }
            ValueSliderRow(title: "Durata inattività", value: bind(\.lockScreenIdleMinutes), range: 1...30, step: 1, format: .minutesShort)
            ValueSliderRow(title: "Trasparenza widget", value: bind(\.widgetOpacity), range: 0...1, step: 0.05, format: .percent)
            Toggle("Mostra controllo volume", isOn: bind(\.lockScreenShowsVolume))
        }
        .disabled(!preferences.lockScreenEnabled)
    }

    @ViewBuilder
    private var about: some View {
        SettingsCard {
            LabeledContent("Versione") {
                Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
                    .foregroundStyle(.secondary)
            }
            LabeledContent("Permessi") {
                Button("Apri guida permessi…") { dependencies.showPermissions() }
            }
        } footer: {
            Text("Tutto resta sul tuo Mac: nessun dato viene inviato, tranne la posizione arrotondata a ~1 km per il meteo.")
        }
    }
}

// MARK: - Componenti

/// Elenco di durate in minuti: ognuna si regola con − / + o si toglie; "Aggiungi" ne crea una nuova.
private struct PresetEditor: View {
    let values: Binding<[Double]>
    let limit: Int
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(values.wrappedValue.enumerated()), id: \.offset) { index, minutes in
                HStack(spacing: 10) {
                    Text("\(Int(minutes)) min")
                        .monospacedDigit()
                        .frame(width: 70, alignment: .leading)
                    Stepper("", value: Binding(
                        get: { values.wrappedValue[index] },
                        set: { update(index, to: $0) }
                    ), in: 1...599, step: minutes >= 30 ? 5 : 1)
                    .labelsHidden()
                    Spacer()
                    Button {
                        values.wrappedValue.remove(at: index)
                    } label: {
                        Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .disabled(values.wrappedValue.count <= 1)
                    .help("Togli")
                }
            }
            Button {
                let next = (values.wrappedValue.max() ?? 0) + 5
                values.wrappedValue.append(min(next, 599))
            } label: {
                Label("Aggiungi", systemImage: "plus.circle.fill")
            }
            .buttonStyle(.borderless)
            .tint(tint)
            .disabled(values.wrappedValue.count >= limit)
        }
    }

    private func update(_ index: Int, to value: Double) {
        var list = values.wrappedValue
        guard list.indices.contains(index) else { return }
        list[index] = min(max(value.rounded(), 1), 599)
        values.wrappedValue = list
    }
}

/// Intestazione della pagina: icona grande, titolo, descrizione e interruttore principale.
private struct PageHero: View {
    let section: SettingsSection
    let master: Binding<Bool>?

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            SectionIcon(section: section, size: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(section.title)
                    .font(.system(size: 19, weight: .bold))
                Text(section.subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if let master {
                Toggle("", isOn: master)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .help(master.wrappedValue ? "Attivo" : "Disattivato")
            }
        }
    }
}

/// Gruppo di impostazioni: titolo sopra, scheda arrotondata con le righe separate da linee
/// sottili, nota sotto (come le Impostazioni di Sistema, ma con più respiro).
struct SettingsCard<Content: View, Header: View, Footer: View>: View {
    @ViewBuilder let content: Content
    @ViewBuilder let header: Header
    @ViewBuilder let footer: Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            header
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            VStack(spacing: 0) {
                Group(subviews: content) { subviews in
                    ForEach(Array(subviews.enumerated()), id: \.offset) { index, subview in
                        if index > 0 {
                            Divider().padding(.leading, 14)
                        }
                        subview
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                    }
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(SettingsPalette.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(SettingsPalette.cardBorder, lineWidth: 1)
            )
            footer
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
    }
}

extension SettingsCard where Header == EmptyView, Footer == EmptyView {
    init(@ViewBuilder content: () -> Content) {
        self.init(content: content, header: { EmptyView() }, footer: { EmptyView() })
    }
}

extension SettingsCard where Header == Text, Footer == EmptyView {
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { Text(title) }, footer: { EmptyView() })
    }
}

extension SettingsCard where Header == EmptyView {
    init(@ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.init(content: content, header: { EmptyView() }, footer: footer)
    }
}

extension SettingsCard where Footer == EmptyView {
    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header) {
        self.init(content: content, header: header, footer: { EmptyView() })
    }
}

/// Interruttore a destra della riga, etichetta a sinistra.
private struct SettingsToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label
            Spacer(minLength: 8)
            Toggle("", isOn: configuration.$isOn)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
    }
}

/// Etichetta a sinistra, controllo allineato a destra.
private struct SettingsLabeledContentStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label
            Spacer(minLength: 8)
            configuration.content
        }
    }
}

/// Anteprima dell'isola sopra la pagina Generali: un mini notch con la musica in corso.
private struct IslandPreviewCard: View {
    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(
                colors: [Color(red: 0.32, green: 0.22, blue: 0.62), Color(red: 0.62, green: 0.38, blue: 0.86), Color(red: 0.93, green: 0.7, blue: 0.95)],
                startPoint: .top,
                endPoint: .bottom
            )
            HStack {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(LinearGradient(colors: [.orange, .pink, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 16, height: 16)
                Spacer()
                HStack(spacing: 2) {
                    ForEach([7.0, 12, 9, 13, 8], id: \.self) { height in
                        Capsule().fill(Color(red: 0.85, green: 0.65, blue: 1)).frame(width: 2.5, height: height)
                    }
                }
            }
            .padding(.horizontal, 12)
            .frame(width: 210, height: 28)
            .background(
                UnevenRoundedRectangle(bottomLeadingRadius: 11, bottomTrailingRadius: 11, style: .continuous)
                    .fill(.black)
            )
        }
        .frame(height: 96)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(SettingsPalette.cardBorder, lineWidth: 1)
        )
    }
}

/// Anteprima della posizione delle icone dei widget.
private struct TabPositionPreview: View {
    let position: TabIndicatorPosition

    var body: some View {
        ZStack {
            UnevenRoundedRectangle(bottomLeadingRadius: 9, bottomTrailingRadius: 9, style: .continuous)
                .fill(.black)
                .frame(width: 74, height: 38)
            dots
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private var dots: some View {
        let dot = { (on: Bool) in Circle().fill(.white.opacity(on ? 1 : 0.4)).frame(width: 3.5, height: 3.5) }
        switch position {
        case .left, .right:
            VStack(spacing: 3) { dot(false); dot(true); dot(false); dot(false) }
                .frame(width: 74, height: 38, alignment: position == .left ? .leading : .trailing)
                .padding(.horizontal, 5)
                .offset(y: 3)
        case .top:
            HStack(spacing: 3) { dot(false); dot(true); dot(false); dot(false) }
                .frame(width: 74, height: 38, alignment: .topLeading)
                .padding(.leading, 6)
                .offset(y: 4)
        case .hidden:
            Image(systemName: "eye.slash")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
                .offset(y: 3)
        }
    }
}

private struct WidgetToggleRow: View {
    let title: String
    let section: SettingsSection
    let isOn: Binding<Bool>

    var body: some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 10) {
                SectionIcon(section: section, size: 22)
                Text(title)
            }
        }
    }
}

/// Selettore a schede con anteprima, bordo verde acqua sull'opzione scelta.
private struct CardPicker<Value: Hashable, Preview: View>: View {
    let options: [Value]
    let selection: Binding<Value>
    let title: (Value) -> String
    @ViewBuilder let preview: (Value, Bool) -> Preview

    var body: some View {
        HStack(spacing: 10) {
            ForEach(options, id: \.self) { option in
                let isSelected = selection.wrappedValue == option
                VStack(spacing: 6) {
                    preview(option, isSelected)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(isSelected ? SettingsPalette.accent : .clear, lineWidth: 2.5)
                        )
                    Text(title(option))
                        .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                }
                .contentShape(Rectangle())
                .onTapGesture { selection.wrappedValue = option }
            }
        }
        .padding(.vertical, 2)
    }
}

private struct IdleActivityPreview: View {
    let option: IdleActivity

    var body: some View {
        switch option {
        case .none:
            Image(systemName: "nosign").font(.system(size: 18))
        case .playing:
            tile("play.fill", .red)
        case .calendar:
            tile("calendar", Color(red: 0.95, green: 0.3, blue: 0.3))
        case .duo:
            HStack(spacing: -6) {
                tile("play.fill", .red)
                tile("calendar", Color(red: 0.95, green: 0.3, blue: 0.3))
            }
        }
    }

    private func tile(_ symbol: String, _ color: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(color.gradient))
    }
}

private struct LockStylePreview: View {
    let style: LockScreenStyle

    var body: some View {
        ZStack {
            LinearGradient(colors: [.blue, .indigo, .orange.opacity(0.7)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Capsule()
                .fill(fill)
                .overlay(Capsule().strokeBorder(.white.opacity(style == .clear ? 0.7 : 0.35), lineWidth: 1))
                .frame(width: 70, height: 20)
        }
    }

    private var fill: AnyShapeStyle {
        switch style {
        case .glass: AnyShapeStyle(.ultraThinMaterial)
        case .clear: AnyShapeStyle(Color.white.opacity(0.08))
        case .frosted: AnyShapeStyle(Color.white.opacity(0.75))
        }
    }
}

/// Slider con il valore in una capsula a destra, sopra la traccia.
private struct ValueSliderRow: View {
    enum Format {
        case percent
        case percentValue
        case points
        case signedPoints
        case minutes
        case minutesShort
        case seconds
    }

    let title: String
    let value: Binding<Double>
    let range: ClosedRange<Double>
    let step: Double
    let format: Format

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(formatted)
                    .monospacedDigit()
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Capsule().strokeBorder(.tertiary, lineWidth: 1))
            }
            Slider(value: value, in: range, step: step)
                .labelsHidden()
        }
        .padding(.vertical, 2)
    }

    private var formatted: String {
        let v = value.wrappedValue
        switch format {
        case .percent: return v.formatted(.percent.precision(.fractionLength(0)))
        case .percentValue: return "\(Int(v))%"
        case .points: return "\(Int(v)) pt"
        case .signedPoints: return (v > 0 ? "+" : "") + "\(Int(v)) pt"
        case .minutes: return "\(Int(v)) min"
        case .minutesShort: return "\(Int(v)) m"
        case .seconds: return v.formatted(.number.precision(.fractionLength(1))) + " s"
        }
    }
}
