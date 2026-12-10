import AppKit
import CoreLocation
import Foundation
import Observation
import SwiftUI
import WeatherKit

struct PrecipitationPoint: Codable, Equatable, Sendable, Identifiable {
    let date: Date
    /// mm/h
    let intensity: Double
    var id: Date { date }
}

/// Previsione oraria: simbolo SF del meteo e temperatura.
struct HourlyPoint: Codable, Equatable, Sendable, Identifiable {
    let date: Date
    let symbolName: String
    let temperature: Double
    var id: Date { date }
}

struct WeatherSnapshot: Codable, Equatable, Sendable {
    enum Source: String, Codable, Sendable {
        case weatherKit
        case openMeteo
    }

    var temperature: Double
    var high: Double?
    var low: Double?
    var symbolName: String
    var condition: String
    var isDaylight: Bool
    /// Prossime 2 ore a passi di 15 minuti (o al minuto con WeatherKit, ricampionati).
    var precipitation: [PrecipitationPoint]
    /// Prossime ore (l'attuale per prima). Opzionale: le cache precedenti non lo contengono.
    var hourly: [HourlyPoint]?
    var source: Source
    var fetchedAt: Date

    /// Primo intervallo con precipitazione percepibile (≥ 0,1 mm/h).
    var nextRainStart: Date? {
        precipitation.first { $0.intensity >= 0.1 && $0.date >= Date.now.addingTimeInterval(-300) }?.date
    }

    var isRainingNow: Bool {
        precipitation.first { abs($0.date.timeIntervalSinceNow) < 15 * 60 }.map { $0.intensity >= 0.1 } ?? false
    }
}

/// Meteo con WeatherKit (richiede entitlement e firma con Team ID) e fallback Open-Meteo.
/// Aggiornamenti raggruppati dal sistema (`NSBackgroundActivityScheduler`), al risveglio e ai
/// cambi significativi di posizione; cache di 25 minuti.
@MainActor
@Observable
final class WeatherEngine {
    static let moduleID = "productivity.weather"
    static let rainActivityID = "weather.rain"
    private static let cacheKey = "notch.cache.weather"
    /// Intervallo minimo tra due richieste di rete: 45 min, 90 con il Risparmio energetico.
    private static let normalInterval: TimeInterval = 45 * 60
    private static let lowPowerInterval: TimeInterval = 90 * 60

    private(set) var snapshot: WeatherSnapshot?
    private(set) var isLoading = false
    private(set) var lastError: String?
    private(set) var attributionURL: URL?
    private(set) var attributionMarkURL: URL?

    @ObservationIgnored private let location: LocationProvider
    @ObservationIgnored private let preferences: NotchPreferences
    @ObservationIgnored private let model: NotchViewModel
    @ObservationIgnored private let system: SystemActivityMonitor
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var scheduler: NSBackgroundActivityScheduler?
    @ObservationIgnored private var wakeToken: NSObjectProtocol?
    @ObservationIgnored private var rainAlertTask: Task<Void, Never>?

    init(location: LocationProvider, preferences: NotchPreferences, model: NotchViewModel, system: SystemActivityMonitor) {
        self.location = location
        self.preferences = preferences
        self.model = model
        self.system = system
        if let data = UserDefaults.standard.data(forKey: Self.cacheKey),
           let cached = try? JSONDecoder().decode(WeatherSnapshot.self, from: data) {
            snapshot = cached
        }
    }

    var isStale: Bool {
        guard let snapshot else { return true }
        return Date.now.timeIntervalSince(snapshot.fetchedAt) > refreshInterval
    }

    private var refreshInterval: TimeInterval {
        system.isLowPowerModeEnabled ? Self.lowPowerInterval : Self.normalInterval
    }

    func start() {
        isRunning = true
        location.onLocationChange = { [weak self] _ in
            Task(priority: .utility) { await self?.refresh(force: true) }
        }
        wakeToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task(priority: .utility) { await self.refresh(force: false) }
            }
        }

        observePowerMode()
        publish()
        Task(priority: .utility) { await refresh(force: false) }
    }

    /// Lo scheduler di sistema raggruppa i risvegli con le altre attività del Mac; viene ricreato
    /// quando cambia il Risparmio energetico per allungare o accorciare l'intervallo.
    private func observePowerMode() {
        guard isRunning else { return }
        withObservationTracking {
            _ = system.isLowPowerModeEnabled
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observePowerMode() }
        }
        scheduler?.invalidate()
        let activity = NSBackgroundActivityScheduler(identifier: "app.notchisland.weather.refresh")
        activity.repeats = true
        activity.interval = refreshInterval
        activity.tolerance = refreshInterval / 4
        activity.qualityOfService = .utility
        Self.schedule(activity, engine: self)
        scheduler = activity
    }

    /// Il blocco gira su una coda di sistema: viene creato fuori dal main actor per non ereditarne
    /// l'isolamento, e salta sul main actor solo per l'aggiornamento.
    nonisolated private static func schedule(_ activity: NSBackgroundActivityScheduler, engine: WeatherEngine) {
        activity.schedule { [weak engine] completion in
            Task(priority: .utility) { @MainActor in
                await engine?.refresh(force: false)
                completion(.finished)
            }
        }
    }

    func stop() {
        isRunning = false
        scheduler?.invalidate()
        scheduler = nil
        if let wakeToken {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeToken)
        }
        wakeToken = nil
    }

    func refresh(force: Bool) async {
        guard preferences.weatherEnabled else {
            model.removeActivity(id: Self.rainActivityID)
            return
        }
        guard let location = location.location else {
            self.location.requestRefresh()
            return
        }
        guard force || isStale, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            let result = try await Self.fetchWeatherKit(location)
            attributionURL = result.attribution
            attributionMarkURL = result.mark
            apply(result.snapshot)
        } catch {
            do {
                apply(try await Self.fetchOpenMeteo(location))
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    private func apply(_ snapshot: WeatherSnapshot) {
        self.snapshot = snapshot
        lastError = nil
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: Self.cacheKey)
        }
        publish()
    }

    /// Avviso pioggia: un solo messaggio breve (10 s) quando la pioggia è prevista entro un'ora,
    /// con l'orario di inizio. Non resta nell'isola e non occupa una bolla; si può chiudere prima
    /// trascinandolo nel notch. Un nuovo avviso arriva solo per un nuovo episodio di pioggia.
    private func publish() {
        rainAlertTask?.cancel()
        guard preferences.weatherEnabled, let snapshot, let start = snapshot.nextRainStart,
              start.timeIntervalSinceNow < 60 * 60
        else { return }
        if let lastRainAlert, abs(lastRainAlert.timeIntervalSince(start)) < 2 * 3600 { return }
        lastRainAlert = start
        let text = start.timeIntervalSinceNow > 60
            ? start.formatted(date: .omitted, time: .shortened)
            : "Piove"
        model.showTransientActivity(LiveActivity(
            id: Self.rainActivityID,
            kind: .weather,
            symbol: "cloud.rain.fill",
            tint: .cyan,
            accessory: .text(text),
            priority: 15
        ))
    }

    @ObservationIgnored private var lastRainAlert: Date?

    // MARK: WeatherKit

    private struct WeatherKitResult: Sendable {
        let snapshot: WeatherSnapshot
        let attribution: URL?
        let mark: URL?
    }

    nonisolated private static func fetchWeatherKit(_ location: CLLocation) async throws -> WeatherKitResult {
        let service = WeatherService.shared
        let (current, daily, minute, hourly) = try await service.weather(
            for: location,
            including: .current, .daily, .minute, .hourly
        )
        let hourStart = Date.now.addingTimeInterval(-3600)
        let hours = hourly.forecast
            .filter { $0.date > hourStart }
            .prefix(6)
            .map { HourlyPoint(date: $0.date, symbolName: $0.symbolName, temperature: $0.temperature.converted(to: .celsius).value) }
        let today = daily.forecast.first
        let points: [PrecipitationPoint] = (minute?.forecast ?? [])
            .enumerated()
            .filter { $0.offset % 15 == 0 }
            .prefix(8)
            .map { PrecipitationPoint(date: $0.element.date, intensity: $0.element.precipitationIntensity.converted(to: .kilometersPerHour).value * 1_000_000) }
        let attribution = try? await service.attribution
        let snapshot = WeatherSnapshot(
            temperature: current.temperature.converted(to: .celsius).value,
            high: today?.highTemperature.converted(to: .celsius).value,
            low: today?.lowTemperature.converted(to: .celsius).value,
            symbolName: current.symbolName,
            condition: current.condition.description,
            isDaylight: current.isDaylight,
            precipitation: points,
            hourly: Array(hours),
            source: .weatherKit,
            fetchedAt: .now
        )
        return WeatherKitResult(snapshot: snapshot, attribution: attribution?.legalPageURL, mark: attribution?.combinedMarkDarkURL)
    }

    // MARK: Open-Meteo

    private struct OpenMeteoResponse: Decodable {
        struct Current: Decodable {
            let temperature_2m: Double
            let weather_code: Int
            let is_day: Int
        }

        struct Minutely: Decodable {
            let time: [String]
            let precipitation: [Double?]
        }

        struct Hourly: Decodable {
            let time: [String]
            let temperature_2m: [Double?]
            let weather_code: [Int?]
            let is_day: [Int?]
        }

        struct Daily: Decodable {
            let temperature_2m_max: [Double?]
            let temperature_2m_min: [Double?]
        }

        let current: Current
        let minutely_15: Minutely?
        let hourly: Hourly?
        let daily: Daily?
    }

    nonisolated private static func fetchOpenMeteo(_ location: CLLocation) async throws -> WeatherSnapshot {
        // Coordinate arrotondate a 2 decimali (~1 km): nessuna posizione precisa lascia il Mac.
        let latitude = (location.coordinate.latitude * 100).rounded() / 100
        let longitude = (location.coordinate.longitude * 100).rounded() / 100
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
        components?.queryItems = [
            URLQueryItem(name: "latitude", value: String(latitude)),
            URLQueryItem(name: "longitude", value: String(longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code,is_day"),
            URLQueryItem(name: "minutely_15", value: "precipitation"),
            URLQueryItem(name: "forecast_minutely_15", value: "8"),
            URLQueryItem(name: "hourly", value: "temperature_2m,weather_code,is_day"),
            URLQueryItem(name: "forecast_hours", value: "7"),
            URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min"),
            URLQueryItem(name: "forecast_days", value: "1"),
            URLQueryItem(name: "timezone", value: "GMT")
        ]
        guard let url = components?.url else { throw URLError(.badURL) }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let decoded = try JSONDecoder().decode(OpenMeteoResponse.self, from: data)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        var points: [PrecipitationPoint] = []
        if let minutely = decoded.minutely_15 {
            for (time, value) in zip(minutely.time, minutely.precipitation) {
                guard let date = formatter.date(from: time) else { continue }
                // Open-Meteo riporta mm nel quarto d'ora: ×4 per ottenere mm/h.
                points.append(PrecipitationPoint(date: date, intensity: (value ?? 0) * 4))
            }
        }
        var hours: [HourlyPoint] = []
        if let hourly = decoded.hourly {
            for index in hourly.time.indices {
                guard let date = formatter.date(from: hourly.time[index]),
                      date > Date.now.addingTimeInterval(-3600),
                      let temperature = hourly.temperature_2m[safe: index] ?? nil,
                      let code = hourly.weather_code[safe: index] ?? nil
                else { continue }
                let isDay = (hourly.is_day[safe: index] ?? nil) == 1
                hours.append(HourlyPoint(date: date, symbolName: WeatherCode.describe(code, isDay: isDay).0, temperature: temperature))
            }
        }
        let (symbol, text) = WeatherCode.describe(decoded.current.weather_code, isDay: decoded.current.is_day == 1)
        return WeatherSnapshot(
            temperature: decoded.current.temperature_2m,
            high: decoded.daily?.temperature_2m_max.first ?? nil,
            low: decoded.daily?.temperature_2m_min.first ?? nil,
            symbolName: symbol,
            condition: text,
            isDaylight: decoded.current.is_day == 1,
            precipitation: points,
            hourly: Array(hours.prefix(6)),
            source: .openMeteo,
            fetchedAt: .now
        )
    }
}

/// Codici WMO di Open-Meteo → simbolo SF e descrizione.
enum WeatherCode {
    static func describe(_ code: Int, isDay: Bool) -> (String, String) {
        switch code {
        case 0: (isDay ? "sun.max.fill" : "moon.stars.fill", "Sereno")
        case 1: (isDay ? "sun.min.fill" : "moon.fill", "Prevalentemente sereno")
        case 2: (isDay ? "cloud.sun.fill" : "cloud.moon.fill", "Parzialmente nuvoloso")
        case 3: ("cloud.fill", "Nuvoloso")
        case 45, 48: ("cloud.fog.fill", "Nebbia")
        case 51, 53, 55: ("cloud.drizzle.fill", "Pioviggine")
        case 56, 57: ("cloud.sleet.fill", "Pioviggine gelata")
        case 61, 63: ("cloud.rain.fill", "Pioggia")
        case 65: ("cloud.heavyrain.fill", "Pioggia intensa")
        case 66, 67: ("cloud.sleet.fill", "Pioggia gelata")
        case 71, 73, 75, 77: ("cloud.snow.fill", "Neve")
        case 80, 81, 82: ("cloud.sun.rain.fill", "Rovesci")
        case 85, 86: ("cloud.snow.fill", "Rovesci di neve")
        case 95: ("cloud.bolt.rain.fill", "Temporale")
        case 96, 99: ("cloud.bolt.rain.fill", "Temporale con grandine")
        default: ("cloud.fill", "—")
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
