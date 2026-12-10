import SwiftUI

enum ProductivityModules {
    @MainActor
    static func calendar(engine: CalendarEngine, travel: TimeToLeaveEngine) -> NotchModuleDescriptor {
        NotchModuleDescriptor(
            id: CalendarEngine.moduleID,
            title: "Calendario",
            systemImage: "calendar",
            contentSize: { NotchViewModel.defaultContentSize },
            content: { AnyView(CalendarWidget(engine: engine, travel: travel)) }
        )
    }

    @MainActor
    static func weather(engine: WeatherEngine, location: LocationProvider, preferences: NotchPreferences) -> NotchModuleDescriptor {
        NotchModuleDescriptor(
            id: WeatherEngine.moduleID,
            title: "Meteo",
            systemImage: "cloud.sun.fill",
            contentSize: { NotchViewModel.defaultContentSize },
            content: { AnyView(WeatherModuleView(engine: engine, location: location, preferences: preferences)) }
        )
    }
}

// MARK: - Calendario

/// Stessa misura degli altri widget (320×112). A destra il mese con numeri grandi e cliccabili
/// (domeniche in rosso, oggi nel cerchio rosso, pallini dei calendari con eventi); a sinistra il
/// giorno scelto con i suoi eventi. Senza selezione si vede oggi.
private struct CalendarWidget: View {
    let engine: CalendarEngine
    let travel: TimeToLeaveEngine

    static let red = Color(red: 1, green: 0.27, blue: 0.27)

    @State private var selectedDay: Int?
    @State private var dayEvents: [CalendarEventInfo] = []

    var body: some View {
        if !engine.hasEventAccess {
            AccessPrompt(
                symbol: "calendar.badge.exclamationmark",
                title: "Accesso al calendario",
                detail: engine.isEventAccessDenied
                    ? "Attiva NotchIsland in Impostazioni › Privacy › Calendari."
                    : "Consenti l'accesso per vedere gli eventi.",
                action: (engine.isEventAccessDenied ? "Apri Impostazioni" : "Consenti", { Task { await engine.requestAccess() } })
            )
            // Il permesso può essere stato dato nel frattempo da Impostazioni di Sistema.
            .onAppear { engine.reload() }
        } else {
            let today = Date.now
            let shown = shownDate(today: today)
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 0) {
                    // Come il widget Calendario di Apple: giorno della settimana in rosso, numero grande.
                    HStack(spacing: 4) {
                        Text(shown.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                            .foregroundStyle(Self.red)
                        Text(shown.formatted(.dateTime.month(.wide)).uppercased())
                            .foregroundStyle(.white.opacity(0.5))
                    }
                    .font(.system(size: 11, weight: .semibold))
                    Text(shown.formatted(.dateTime.day()))
                        .font(.system(size: 38, weight: .light))
                        .monospacedDigit()
                        .contentTransition(.numericText(countsDown: true))
                        .padding(.bottom, 4)
                        .animation(.snappy(duration: 0.3), value: selectedDay)
                    if selectedDay == nil {
                        TodayEvents(engine: engine, travel: travel)
                    } else {
                        DayEvents(events: dayEvents, engine: engine)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                MonthGrid(
                    date: today,
                    selectedDay: selectedDay,
                    eventColors: engine.monthEventColors,
                    accent: Self.red
                ) { day in
                    select(day, today: today)
                }
            }
        }
    }

    private func shownDate(today: Date) -> Date {
        guard let selectedDay else { return today }
        var components = Calendar.current.dateComponents([.year, .month], from: today)
        components.day = selectedDay
        return Calendar.current.date(from: components) ?? today
    }

    /// Clic su oggi (o di nuovo sul giorno scelto) torna alla vista di oggi.
    private func select(_ day: Int, today: Date) {
        let isToday = day == Calendar.current.component(.day, from: today)
        let next: Int? = isToday || day == selectedDay ? nil : day
        selectedDay = next
        if next != nil {
            dayEvents = engine.events(on: shownDate(today: today))
        }
    }
}

/// Eventi di un giorno scelto nel mese: fino a tre, poi "+N altri".
private struct DayEvents: View {
    let events: [CalendarEventInfo]
    let engine: CalendarEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if events.isEmpty {
                Text("Nessun evento")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.45))
            }
            ForEach(Array(events.prefix(3))) { event in
                EventChip(event: event, estimate: nil) {
                    engine.openInCalendar(event)
                }
            }
            if events.count > 3 {
                Text("+\(events.count - 3) altri")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.45))
            }
        }
    }
}

private struct TodayEvents: View {
    let engine: CalendarEngine
    let travel: TimeToLeaveEngine

    var body: some View {
        let events = engine.upcoming
            .filter { Calendar.current.isDateInToday($0.start) || $0.isInProgress }
            .prefix(3)
        VStack(alignment: .leading, spacing: 3) {
            if events.isEmpty {
                Text("Nessun altro evento oggi")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.45))
            }
            ForEach(Array(events)) { event in
                EventChip(event: event, estimate: travel.estimate?.eventID == event.id ? travel.estimate : nil) {
                    event.callURL != nil ? engine.joinCall(event) : engine.openInCalendar(event)
                }
            }
        }
    }
}

/// Etichetta evento: pallino del colore del calendario, orario e titolo troncato.
private struct EventChip: View {
    let event: CalendarEventInfo
    let estimate: TravelEstimate?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(.black.opacity(0.75))
                    .frame(width: 12, height: 12)
                    .background(Circle().fill(event.calendarColor))
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(event.calendarColor.mix(with: .white, by: 0.35))
                    .lineLimit(1)
            }
            .padding(.leading, 4)
            .padding(.trailing, 7)
            .frame(height: 19)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(event.calendarColor.opacity(0.24)))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(helpText)
    }

    private var symbol: String {
        if event.callURL != nil { return "video.fill" }
        if estimate != nil { return "car.fill" }
        return "calendar"
    }

    private var title: String {
        if event.isAllDay { return event.title }
        return "\(event.start.formatted(date: .omitted, time: .shortened)) \(event.title)"
    }

    private var helpText: String {
        if let estimate {
            return "Parti alle \(estimate.leaveAt.formatted(date: .omitted, time: .shortened)) · \(Int((estimate.travelTime / 60).rounded())) min"
        }
        return event.callURL != nil ? "Partecipa alla chiamata" : "Apri in Calendario"
    }
}

/// Griglia del mese a tutta altezza: domeniche in rosso, oggi nel cerchio rosso (come in
/// Calendario), il giorno scelto nel cerchio bianco, pallini dei calendari sotto i numeri.
/// Ogni giorno è cliccabile.
private struct MonthGrid: View {
    let date: Date
    let selectedDay: Int?
    let eventColors: [Int: [Color]]
    let accent: Color
    let onSelect: (Int) -> Void

    private let calendar = Calendar.current
    private let cellWidth: CGFloat = 23
    private let headerHeight: CGFloat = 13
    private let totalHeight = NotchViewModel.defaultContentSize.height

    var body: some View {
        let days = cells
        let rows = max(Int((Double(days.count) / 7).rounded(.up)), 1)
        let rowHeight = min((totalHeight - headerHeight) / CGFloat(rows), 19)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { index, symbol in
                    Text(symbol)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(isSunday(column: index) ? accent : .white.opacity(0.5))
                        .frame(width: cellWidth, height: headerHeight)
                }
            }
            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { column in
                        let index = row * 7 + column
                        dayCell(index < days.count ? days[index] : nil, column: column, height: rowHeight)
                    }
                }
            }
        }
        .frame(width: cellWidth * 7, height: totalHeight, alignment: .top)
    }

    @ViewBuilder
    private func dayCell(_ day: Int?, column: Int, height: CGFloat) -> some View {
        if let day {
            let isToday = day == calendar.component(.day, from: date)
            let isSelected = day == selectedDay
            let circle: Color = isToday ? accent : (isSelected ? .white : .clear)
            let textColor: Color = isToday ? .white : (isSelected ? .black : (isSunday(column: column) ? accent : .white))
            VStack(spacing: 1) {
                Text("\(day)")
                    .font(.system(size: 11.5, weight: isToday || isSelected ? .bold : .medium))
                    .monospacedDigit()
                    .foregroundStyle(textColor)
                    .frame(width: 19, height: height - 4)
                    .background(Circle().fill(circle).frame(width: 20, height: 20))
                HStack(spacing: 1.5) {
                    ForEach(Array((eventColors[day] ?? []).enumerated()), id: \.offset) { _, color in
                        Circle().fill(color).frame(width: 3, height: 3)
                    }
                }
                .frame(height: 3)
            }
            .frame(width: cellWidth, height: height)
            .contentShape(Rectangle())
            .onTapGesture { onSelect(day) }
            .animation(.snappy(duration: 0.2), value: isSelected)
        } else {
            Color.clear.frame(width: cellWidth, height: height)
        }
    }

    /// Iniziali dei giorni nell'ordine locale (lunedì primo in Italia).
    private var weekdaySymbols: [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let first = calendar.firstWeekday - 1
        return Array(symbols[first...] + symbols[..<first])
    }

    private func isSunday(column: Int) -> Bool {
        (column + calendar.firstWeekday - 1) % 7 + 1 == 1
    }

    /// Celle del mese: vuote prima del primo giorno per allinearlo alla colonna giusta.
    private var cells: [Int?] {
        guard let month = calendar.dateInterval(of: .month, for: date),
              let range = calendar.range(of: .day, in: .month, for: date)
        else { return [] }
        let firstWeekday = calendar.component(.weekday, from: month.start)
        let leading = (firstWeekday - calendar.firstWeekday + 7) % 7
        return Array(repeating: nil, count: leading) + range.map { Optional($0) }
    }
}

// MARK: - Meteo

private struct WeatherModuleView: View {
    let engine: WeatherEngine
    let location: LocationProvider
    let preferences: NotchPreferences

    var body: some View {
        Group {
            if let snapshot = engine.snapshot {
                expanded(snapshot)
            } else if !location.isAuthorized {
                AccessPrompt(
                    symbol: "location.slash",
                    title: "Posizione non disponibile",
                    detail: "Consenti la posizione approssimativa (Wi-Fi) a NotchIsland per il meteo locale.",
                    action: ("Impostazioni", {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
                            NSWorkspace.shared.open(url)
                        }
                    })
                )
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(engine.lastError ?? "Carico il meteo…")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.6))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            if engine.isStale {
                await engine.refresh(force: false)
            }
        }
    }

    /// A sinistra località, temperatura e condizioni; a destra le prossime ore con l'icona del
    /// meteo sopra l'orario, come nell'app Meteo.
    private func expanded(_ snapshot: WeatherSnapshot) -> some View {
        // Come il widget Meteo di Apple: in alto località e temperatura a sinistra, condizioni e
        // massima/minima a destra; sotto le prossime ore su tutta la larghezza.
        VStack(spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 3) {
                        Text(location.placeName ?? "Posizione attuale")
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                        Image(systemName: "location.fill")
                            .font(.system(size: 8, weight: .semibold))
                    }
                    Text(preferences.temperatureUnit.format(celsius: snapshot.temperature))
                        .font(.system(size: 32, weight: .light))
                        .monospacedDigit()
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Image(systemName: snapshot.symbolName)
                        .symbolRenderingMode(.multicolor)
                        .font(.system(size: 16))
                    Text(snapshot.condition)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                    if let high = snapshot.high, let low = snapshot.low {
                        Text("Max \(preferences.temperatureUnit.format(celsius: high))  Min \(preferences.temperatureUnit.format(celsius: low))")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    attribution(snapshot)
                }
            }
            HourlyForecast(hours: snapshot.hourly ?? [], preferences: preferences)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        // Un clic in qualsiasi punto del widget apre l'app Meteo.
        .contentShape(Rectangle())
        .onTapGesture { Self.openWeatherApp() }
        .help("Apri Meteo")
    }

    static func openWeatherApp() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.weather") else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    /// WeatherKit richiede l'attribuzione Apple Meteo con link alle note legali.
    @ViewBuilder
    private func attribution(_ snapshot: WeatherSnapshot) -> some View {
        switch snapshot.source {
        case .weatherKit:
            if let url = engine.attributionURL {
                Link(destination: url) {
                    Text(" Meteo · Fonti dati")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.white.opacity(0.45))
                }
            }
        case .openMeteo:
            EmptyView()
        }
    }
}

/// Colonne orarie: temperatura, icona del meteo e, sotto, l'ora ("Ora" per l'ora corrente).
private struct HourlyForecast: View {
    let hours: [HourlyPoint]
    let preferences: NotchPreferences

    var body: some View {
        if hours.isEmpty {
            Text("Previsioni orarie non disponibili")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.45))
        } else {
            HStack(spacing: 0) {
                ForEach(Array(hours.enumerated()), id: \.element.id) { index, hour in
                    VStack(spacing: 4) {
                        Text(index == 0 ? "Ora" : hour.date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted))))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(index == 0 ? 0.9 : 0.55))
                        Image(systemName: hour.symbolName)
                            .symbolRenderingMode(.multicolor)
                            .font(.system(size: 15))
                            .frame(height: 18)
                        Text(preferences.temperatureUnit.format(celsius: hour.temperature))
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }
}

// MARK: - Comune

private struct AccessPrompt: View {
    let symbol: String
    let title: String
    let detail: String
    let action: (String, () -> Void)

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(.white.opacity(0.5))
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                Text(detail)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
                PillButton(title: action.0, highlighted: true, action: action.1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
