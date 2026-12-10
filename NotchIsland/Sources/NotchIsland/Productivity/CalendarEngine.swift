import AppKit
import EventKit
import Observation
import SwiftUI

struct CalendarEventInfo: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let calendarTitle: String
    let calendarColor: Color
    let location: String?
    let latitude: Double?
    let longitude: Double?
    let callURL: URL?

    var isInProgress: Bool { start <= .now && end > .now }
    var hasPhysicalLocation: Bool {
        latitude != nil || !(location ?? "").trimmingCharacters(in: .whitespaces).isEmpty
    }
}

struct ReminderInfo: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let due: Date?
    let listColor: Color
}

struct CalendarSummary: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let source: String
    let color: Color
}

/// Calendari configurati su macOS (iCloud, Google, Exchange/Outlook…) via EventKit.
/// Si aggiorna con `EKEventStoreChanged` e con un singolo risveglio programmato sul prossimo
/// cambio di stato (inizio avviso, inizio evento, fine evento).
@MainActor
@Observable
final class CalendarEngine {
    static let moduleID = "productivity.calendar"
    static let activityID = "calendar.next"

    private(set) var eventAuthorization = EKEventStore.authorizationStatus(for: .event)
    private(set) var reminderAuthorization = EKEventStore.authorizationStatus(for: .reminder)
    private(set) var upcoming: [CalendarEventInfo] = []
    private(set) var reminders: [ReminderInfo] = []
    private(set) var calendars: [CalendarSummary] = []
    /// Per ogni giorno del mese corrente, i colori dei calendari con eventi (max 3, come in Calendario).
    private(set) var monthEventColors: [Int: [Color]] = [:]

    @ObservationIgnored private let store = EKEventStore()
    @ObservationIgnored private let model: NotchViewModel
    @ObservationIgnored private let preferences: NotchPreferences
    @ObservationIgnored private var token: NSObjectProtocol?
    @ObservationIgnored private var transitionTask: Task<Void, Never>?
    @ObservationIgnored private var dayToken: NSObjectProtocol?

    init(model: NotchViewModel, preferences: NotchPreferences) {
        self.model = model
        self.preferences = preferences
    }

    var hasEventAccess: Bool { eventAuthorization == .fullAccess }
    var hasReminderAccess: Bool { reminderAuthorization == .fullAccess }

    /// Prossimo evento con orario (non tutto il giorno) non ancora terminato.
    var nextEvent: CalendarEventInfo? {
        upcoming.first { !$0.isAllDay && $0.end > .now }
    }

    func start() {
        token = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: store,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        dayToken = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        reload()
    }

    func stop() {
        if let token { NotificationCenter.default.removeObserver(token) }
        if let dayToken { NotificationCenter.default.removeObserver(dayToken) }
        token = nil
        dayToken = nil
        transitionTask?.cancel()
    }

    /// Vero se il permesso è già stato negato: macOS non mostra più la richiesta, si può solo
    /// abilitarlo in Impostazioni di Sistema.
    var isEventAccessDenied: Bool {
        eventAuthorization == .denied || eventAuthorization == .restricted || eventAuthorization == .writeOnly
    }

    func requestAccess() async {
        guard !isEventAccessDenied else {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        // L'app vive nella barra dei menu: senza attivarla la richiesta di sistema può restare dietro.
        NSApp.activate()
        _ = try? await store.requestFullAccessToEvents()
        eventAuthorization = EKEventStore.authorizationStatus(for: .event)
        reminderAuthorization = EKEventStore.authorizationStatus(for: .reminder)
        // Dopo il consenso l'archivio va ricaricato, altrimenti resta senza calendari.
        store.reset()
        reload()
    }

    func reload() {
        eventAuthorization = EKEventStore.authorizationStatus(for: .event)
        reminderAuthorization = EKEventStore.authorizationStatus(for: .reminder)
        guard preferences.calendarEnabled, hasEventAccess else {
            upcoming = []
            calendars = []
            reminders = []
            monthEventColors = [:]
            publish()
            return
        }

        let allCalendars = store.calendars(for: .event)
        calendars = allCalendars.map {
            CalendarSummary(id: $0.calendarIdentifier, title: $0.title, source: $0.source.title, color: Color(cgColor: $0.cgColor))
        }
        .sorted { ($0.source, $0.title) < ($1.source, $1.title) }

        let selected = allCalendars.filter { preferences.isCalendarSelected($0.calendarIdentifier) }
        let now = Date.now
        let predicate = store.predicateForEvents(
            withStart: Calendar.current.startOfDay(for: now),
            end: now.addingTimeInterval(36 * 3600),
            calendars: selected.isEmpty ? nil : selected
        )
        upcoming = store.events(matching: predicate)
            .filter { $0.endDate > now && !Self.isDeclined($0) }
            .sorted { $0.startDate < $1.startDate }
            .prefix(8)
            .map(Self.makeInfo)
        monthEventColors = Self.eventColors(in: store, calendars: selected.isEmpty ? nil : selected, around: now)
        publish()
    }

    /// Eventi di un giorno qualsiasi del mese (clic su un giorno nel widget). Lettura locale di
    /// EventKit, fatta solo al clic.
    func events(on day: Date) -> [CalendarEventInfo] {
        guard hasEventAccess else { return [] }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: day)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return [] }
        let selected = store.calendars(for: .event).filter { preferences.isCalendarSelected($0.calendarIdentifier) }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: selected.isEmpty ? nil : selected)
        return store.events(matching: predicate)
            .filter { !Self.isDeclined($0) }
            .sorted { ($0.isAllDay ? 0 : 1, $0.startDate) < ($1.isAllDay ? 0 : 1, $1.startDate) }
            .map(Self.makeInfo)
    }

    private static func eventColors(in store: EKEventStore, calendars: [EKCalendar]?, around date: Date) -> [Int: [Color]] {
        let calendar = Calendar.current
        guard let month = calendar.dateInterval(of: .month, for: date) else { return [:] }
        let predicate = store.predicateForEvents(withStart: month.start, end: month.end, calendars: calendars)
        var identifiers: [Int: [String]] = [:]
        var colors: [Int: [Color]] = [:]
        for event in store.events(matching: predicate).sorted(by: { $0.startDate < $1.startDate }) where !isDeclined(event) {
            let id = event.calendar.calendarIdentifier
            var day = max(event.startDate, month.start)
            let end = min(event.endDate.addingTimeInterval(-1), month.end)
            while day <= end {
                let number = calendar.component(.day, from: day)
                // Un pallino per calendario, al massimo tre per giorno.
                if !(identifiers[number] ?? []).contains(id), (colors[number]?.count ?? 0) < 3 {
                    identifiers[number, default: []].append(id)
                    colors[number, default: []].append(Color(cgColor: event.calendar.cgColor))
                }
                guard let next = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: day)) else { break }
                day = next
            }
        }
        return colors
    }

    func joinCall(_ event: CalendarEventInfo) {
        guard let url = event.callURL else { return }
        NSWorkspace.shared.open(url)
    }

    func openInCalendar(_ event: CalendarEventInfo) {
        let interval = Int(event.start.timeIntervalSinceReferenceDate)
        if let url = URL(string: "ical://ekevent/\(event.id)?method=show&options=more"),
           NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
            NSWorkspace.shared.open(url)
        } else if let url = URL(string: "calshow:\(interval)") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Promemoria

    // MARK: Live Activity

    private func publish() {
        transitionTask?.cancel()
        guard preferences.calendarEnabled, let event = nextEvent else {
            model.removeActivity(id: Self.activityID)
            return
        }
        let alertStart = event.start.addingTimeInterval(-preferences.eventAlertMinutes * 60)
        let now = Date.now

        if event.isInProgress {
            model.upsert(LiveActivity(
                id: Self.activityID,
                kind: .calendar,
                symbol: event.callURL != nil ? "video.fill" : "calendar",
                tint: event.calendarColor,
                accessory: .text("In corso"),
                priority: 32
            ))
            scheduleTransition(at: event.end)
        } else if now >= alertStart {
            model.upsert(LiveActivity(
                id: Self.activityID,
                kind: .calendar,
                symbol: event.callURL != nil ? "video.fill" : "calendar",
                tint: event.calendarColor,
                accessory: .countdown(until: event.start),
                priority: 35
            ))
            scheduleTransition(at: event.start)
        } else {
            model.removeActivity(id: Self.activityID)
            scheduleTransition(at: alertStart)
        }
    }

    private func scheduleTransition(at date: Date) {
        transitionTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(date.timeIntervalSinceNow, 0) + 0.5))
            guard !Task.isCancelled else { return }
            self?.reload()
        }
    }

    // MARK: Conversione

    private static func isDeclined(_ event: EKEvent) -> Bool {
        event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } ?? false
    }

    private static func makeInfo(_ event: EKEvent) -> CalendarEventInfo {
        let geo = event.structuredLocation?.geoLocation?.coordinate
        return CalendarEventInfo(
            id: event.eventIdentifier ?? UUID().uuidString,
            title: event.title ?? "Evento",
            start: event.startDate,
            end: event.endDate,
            isAllDay: event.isAllDay,
            calendarTitle: event.calendar.title,
            calendarColor: Color(cgColor: event.calendar.cgColor),
            location: event.location,
            latitude: geo?.latitude,
            longitude: geo?.longitude,
            callURL: CallLinkDetector.firstLink(in: [event.url?.absoluteString, event.location, event.notes])
        )
    }
}

/// Riconosce i link di videochiamata (Zoom, Meet, Teams, Webex, FaceTime) in URL, luogo e note.
enum CallLinkDetector {
    private static let patterns = [
        #"https://[\w.-]*zoom\.us/(j|my|w)/[^\s<>"']+"#,
        #"https://meet\.google\.com/[a-z]{3,}-[a-z]{3,}-[a-z]{3,}"#,
        #"https://teams\.(microsoft|live)\.com/(l/meetup-join|meet)/[^\s<>"']+"#,
        #"https://[\w.-]*webex\.com/[^\s<>"']+"#,
        #"https://facetime\.apple\.com/join[^\s<>"']+"#
    ]

    private static let expressions: [NSRegularExpression] = patterns.compactMap {
        try? NSRegularExpression(pattern: $0, options: [.caseInsensitive])
    }

    static func firstLink(in texts: [String?]) -> URL? {
        for text in texts.compactMap({ $0 }) {
            let range = NSRange(text.startIndex..., in: text)
            for expression in expressions {
                if let match = expression.firstMatch(in: text, range: range),
                   let swiftRange = Range(match.range, in: text),
                   let url = URL(string: String(text[swiftRange])) {
                    return url
                }
            }
        }
        return nil
    }
}
