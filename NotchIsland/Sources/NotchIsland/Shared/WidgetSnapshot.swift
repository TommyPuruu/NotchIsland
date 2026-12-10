import Foundation

/// Dati condivisi tra l'app e l'estensione WidgetKit tramite App Group.
/// Questo file è compilato in entrambi i target (vedi `project.yml`).
struct WidgetSnapshot: Codable, Equatable, Sendable {
    struct Weather: Codable, Equatable, Sendable {
        let temperature: String
        let symbol: String
        let condition: String
    }

    struct Event: Codable, Equatable, Sendable {
        let title: String
        let start: Date
        let callAvailable: Bool
    }

    struct Media: Codable, Equatable, Sendable {
        let title: String
        let artist: String
        let isPlaying: Bool
    }

    var weather: Weather?
    var event: Event?
    var media: Media?
    var focusName: String?
    /// Opacità dello sfondo dei widget (slider "Trasparenza widget").
    var opacity: Double
    var updatedAt: Date

    static let appGroup = "group.app.notchisland.shared"
    static let defaultsKey = "widget.snapshot"
    /// Notifica distribuita con cui i pulsanti interattivi del widget comandano l'app.
    static let commandNotification = "app.notchisland.widget.command"

    enum Command: String, Sendable {
        case togglePlayPause
        case nextTrack
        case previousTrack
    }

    static func load() -> WidgetSnapshot? {
        guard let data = UserDefaults(suiteName: appGroup)?.data(forKey: defaultsKey) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults(suiteName: Self.appGroup)?.set(data, forKey: Self.defaultsKey)
    }

    /// Confronto che ignora il timestamp: evita di ricaricare le timeline senza cambi reali.
    func hasSameContent(as other: WidgetSnapshot?) -> Bool {
        guard let other else { return false }
        return weather == other.weather && event == other.event && media == other.media
            && focusName == other.focusName && opacity == other.opacity
    }
}
