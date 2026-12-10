import CoreLocation
import Observation

/// Posizione a bassa precisione (triangolazione Wi-Fi, ±1 km): il GPS ad alta precisione non viene
/// mai richiesto. Aggiornamenti solo su cambio significativo di posizione o su richiesta esplicita.
@MainActor
@Observable
final class LocationProvider: NSObject, CLLocationManagerDelegate {
    private(set) var location: CLLocation?
    private(set) var authorization: CLAuthorizationStatus = .notDetermined
    private(set) var lastError: String?
    /// Località della posizione attuale (es. "Milano"), ricavata una volta per ogni cambio di posizione.
    private(set) var placeName: String?

    @ObservationIgnored var onLocationChange: (@MainActor (CLLocation) -> Void)?

    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var started = false
    @ObservationIgnored private let geocoder = CLGeocoder()
    @ObservationIgnored private var geocodedLocation: CLLocation?

    var isAuthorized: Bool {
        // `.authorizedWhenInUse` (4) è riportato anche su macOS recenti.
        authorization == .authorizedAlways || authorization.rawValue == 4
    }

    func start() {
        guard !started else { return }
        started = true
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        manager.distanceFilter = 1_000
        authorization = manager.authorizationStatus
        if authorization == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else if isAuthorized {
            beginUpdates()
        }
    }

    func stop() {
        manager.stopMonitoringSignificantLocationChanges()
        started = false
    }

    /// Lettura singola (es. all'apertura del modulo meteo con dati vecchi).
    func requestRefresh() {
        guard isAuthorized else { return }
        manager.requestLocation()
    }

    private func beginUpdates() {
        manager.requestLocation()
        if CLLocationManager.significantLocationChangeMonitoringAvailable() {
            manager.startMonitoringSignificantLocationChanges()
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        MainActor.assumeIsolated {
            self.authorization = status
            if self.isAuthorized {
                self.beginUpdates()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        MainActor.assumeIsolated {
            let previous = self.location
            self.location = latest
            self.lastError = nil
            if previous == nil || latest.distance(from: previous ?? latest) >= 1_000 {
                self.onLocationChange?(latest)
            }
            self.resolvePlaceName(for: latest)
        }
    }

    /// Una sola richiesta per spostamenti di almeno 1 km: la località non cambia più spesso.
    private func resolvePlaceName(for location: CLLocation) {
        if let geocodedLocation, placeName != nil, location.distance(from: geocodedLocation) < 1_000 { return }
        geocodedLocation = location
        geocoder.cancelGeocode()
        geocoder.reverseGeocodeLocation(location) { [weak self] placemarks, _ in
            let name = placemarks?.first.flatMap { $0.locality ?? $0.subAdministrativeArea ?? $0.name }
            Task { @MainActor [weak self] in
                if let name { self?.placeName = name }
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let message = error.localizedDescription
        MainActor.assumeIsolated {
            self.lastError = message
        }
    }
}
