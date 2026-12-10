import CoreLocation
import MapKit
import Observation
import SwiftUI

struct TravelEstimate: Equatable, Sendable {
    let eventID: String
    let eventTitle: String
    let travelTime: TimeInterval
    let leaveAt: Date
    let transport: TransportMode
}

/// "È ora di partire": per il prossimo evento con un luogo calcola il tempo di percorrenza con
/// MapKit (traffico incluso) partendo dalla posizione a bassa precisione e avvisa all'orario giusto.
/// Il calcolo viene ripetuto una sola volta in prossimità della partenza per aggiornare il traffico.
@MainActor
@Observable
final class TimeToLeaveEngine {
    static let activityID = "calendar.leave"

    private(set) var estimate: TravelEstimate?
    private(set) var lastError: String?

    @ObservationIgnored private let calendar: CalendarEngine
    @ObservationIgnored private let location: LocationProvider
    @ObservationIgnored private let preferences: NotchPreferences
    @ObservationIgnored private let model: NotchViewModel
    @ObservationIgnored private var scheduledTask: Task<Void, Never>?
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var lastEvaluatedKey: String?
    @ObservationIgnored private var alertedEventID: String?

    init(calendar: CalendarEngine, location: LocationProvider, preferences: NotchPreferences, model: NotchViewModel) {
        self.calendar = calendar
        self.location = location
        self.preferences = preferences
        self.model = model
    }

    func start() {
        isRunning = true
        observe()
    }

    func stop() {
        isRunning = false
        scheduledTask?.cancel()
    }

    private func observe() {
        guard isRunning else { return }
        withObservationTracking {
            _ = calendar.nextEvent
            _ = location.isAuthorized
            _ = preferences.timeToLeaveEnabled
            _ = preferences.transportMode
            _ = preferences.travelBufferMinutes
            _ = preferences.timeToLeaveThresholdMinutes
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                Task { await self.evaluate(force: false) }
                self.observe()
            }
        }
        Task { await evaluate(force: false) }
    }

    func evaluate(force: Bool) async {
        guard preferences.timeToLeaveEnabled, let event = calendar.nextEvent, !event.isInProgress,
              event.hasPhysicalLocation, event.start.timeIntervalSinceNow < 8 * 3600,
              let origin = location.location
        else {
            clear()
            return
        }
        let key = "\(event.id)|\(event.start.timeIntervalSince1970)|\(preferences.transportMode.rawValue)|\(preferences.travelBufferMinutes)"
        guard force || key != lastEvaluatedKey else { return }
        lastEvaluatedKey = key

        do {
            guard let destination = try await Self.destination(for: event) else {
                clear()
                return
            }
            let travel = try await Self.travelTime(from: origin.coordinate, to: destination, transport: preferences.transportMode)
            let leaveAt = event.start.addingTimeInterval(-travel - preferences.travelBufferMinutes * 60)
            estimate = TravelEstimate(
                eventID: event.id,
                eventTitle: event.title,
                travelTime: travel,
                leaveAt: leaveAt,
                transport: preferences.transportMode
            )
            lastError = nil
            schedule(for: leaveAt)
        } catch {
            lastError = error.localizedDescription
            clear()
        }
    }

    private func schedule(for leaveAt: Date) {
        scheduledTask?.cancel()
        let alertAt = leaveAt.addingTimeInterval(-preferences.timeToLeaveThresholdMinutes * 60)
        let refreshAt = alertAt.addingTimeInterval(-10 * 60)
        publish(alertAt: alertAt)

        scheduledTask = Task { [weak self] in
            // 1) Ricalcolo con il traffico aggiornato 10 minuti prima dell'avviso.
            if refreshAt > .now {
                try? await Task.sleep(for: .seconds(refreshAt.timeIntervalSinceNow))
                guard !Task.isCancelled, let self else { return }
                await self.evaluate(force: true)
                return
            }
            // 2) Avviso all'orario esatto.
            if alertAt > .now {
                try? await Task.sleep(for: .seconds(alertAt.timeIntervalSinceNow))
                guard !Task.isCancelled, let self else { return }
                self.publish(alertAt: alertAt)
            }
        }
    }

    private func publish(alertAt: Date) {
        guard let estimate else { return }
        guard Date.now >= alertAt, estimate.leaveAt.timeIntervalSinceNow > -15 * 60 else {
            model.removeActivity(id: Self.activityID)
            return
        }
        // Un solo avviso breve per evento (non più un conto alla rovescia fisso nell'isola):
        // mostra i minuti di viaggio per 12 secondi e sparisce; si chiude anche trascinandolo.
        if alertedEventID != estimate.eventID {
            alertedEventID = estimate.eventID
            let travel = Int((estimate.travelTime / 60).rounded())
            model.showTransientActivity(LiveActivity(
                id: Self.activityID,
                kind: .calendar,
                symbol: estimate.transport.symbol,
                tint: .yellow,
                accessory: .text("\(travel)′"),
                priority: 45
            ), for: .seconds(12))
            let minutes = Int((estimate.travelTime / 60).rounded())
            UserAlerts.shared.post(
                title: "È ora di partire",
                body: "\(estimate.eventTitle): \(minutes) min di viaggio (\(estimate.transport.title.lowercased())).",
                sound: true
            )
        }
    }

    private func clear() {
        scheduledTask?.cancel()
        estimate = nil
        model.removeActivity(id: Self.activityID)
    }

    // MARK: MapKit

    nonisolated private static func destination(for event: CalendarEventInfo) async throws -> CLLocationCoordinate2D? {
        if let latitude = event.latitude, let longitude = event.longitude {
            return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }
        guard let query = event.location, !query.isEmpty else { return nil }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        let response = try await MKLocalSearch(request: request).start()
        return response.mapItems.first?.placemark.coordinate
    }

    nonisolated private static func travelTime(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        transport: TransportMode
    ) async throws -> TimeInterval {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: origin))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: destination))
        request.departureDate = .now
        request.transportType = switch transport {
        case .automobile: .automobile
        case .walking: .walking
        case .transit: .transit
        }
        let response = try await MKDirections(request: request).calculateETA()
        return response.expectedTravelTime
    }
}
