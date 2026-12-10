import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Timeline

struct NotchIslandEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}

struct NotchIslandProvider: TimelineProvider {
    func placeholder(in context: Context) -> NotchIslandEntry {
        NotchIslandEntry(date: .now, snapshot: WidgetSnapshot(
            weather: .init(temperature: "18°", symbol: "cloud.sun.fill", condition: "Parzialmente nuvoloso"),
            event: .init(title: "Riunione di team", start: .now.addingTimeInterval(1_800), callAvailable: true),
            media: .init(title: "Brano", artist: "Artista", isPlaying: true),
            focusName: nil,
            opacity: 0.75,
            updatedAt: .now
        ))
    }

    func getSnapshot(in context: Context, completion: @escaping (NotchIslandEntry) -> Void) {
        completion(NotchIslandEntry(date: .now, snapshot: WidgetSnapshot.load() ?? placeholder(in: context).snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NotchIslandEntry>) -> Void) {
        // L'app ricarica la timeline a ogni cambio reale; questo è solo il ripiego del sistema.
        let entry = NotchIslandEntry(date: .now, snapshot: WidgetSnapshot.load())
        completion(Timeline(entries: [entry], policy: .after(.now.addingTimeInterval(30 * 60))))
    }
}

// MARK: - Intent interattivo

/// Pulsanti del widget: inviano il comando all'app via notifica distribuita (consentita anche
/// alle estensioni sandboxed, senza `userInfo`).
struct MediaCommandIntent: AppIntent {
    static let title: LocalizedStringResource = "Controllo riproduzione"

    @Parameter(title: "Comando")
    var command: String

    init() {
        command = WidgetSnapshot.Command.togglePlayPause.rawValue
    }

    init(_ command: WidgetSnapshot.Command) {
        self.command = command.rawValue
    }

    func perform() async throws -> some IntentResult {
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(WidgetSnapshot.commandNotification),
            object: command,
            userInfo: nil,
            deliverImmediately: true
        )
        return .result()
    }
}

// MARK: - Viste

struct NotchIslandWidgetView: View {
    let entry: NotchIslandEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let snapshot = entry.snapshot
        Group {
            switch family {
            case .systemSmall:
                small(snapshot)
            default:
                medium(snapshot)
            }
        }
        .containerBackground(for: .widget) {
            Color.black.opacity(snapshot?.opacity ?? 0.75)
        }
    }

    @ViewBuilder
    private func small(_ snapshot: WidgetSnapshot?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let weather = snapshot?.weather {
                Image(systemName: weather.symbol)
                    .symbolRenderingMode(.multicolor)
                    .font(.title)
                Text(weather.temperature)
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                Text(weather.condition)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text("NotchIsland")
                    .font(.headline)
                Text("Apri l'app per sincronizzare i dati.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let focus = snapshot?.focusName {
                Label(focus, systemImage: "moon.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.indigo)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func medium(_ snapshot: WidgetSnapshot?) -> some View {
        HStack(alignment: .top, spacing: 16) {
            small(snapshot)
            VStack(alignment: .leading, spacing: 10) {
                if let event = snapshot?.event {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(event.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(event.start, style: .relative)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let media = snapshot?.media {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(media.title)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Text(media.artist)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        HStack(spacing: 14) {
                            Button(intent: MediaCommandIntent(.previousTrack)) {
                                Image(systemName: "backward.fill")
                            }
                            Button(intent: MediaCommandIntent(.togglePlayPause)) {
                                Image(systemName: media.isPlaying ? "pause.fill" : "play.fill")
                            }
                            Button(intent: MediaCommandIntent(.nextTrack)) {
                                Image(systemName: "forward.fill")
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.callout)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Widget

struct NotchIslandWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NotchIslandWidget", provider: NotchIslandProvider()) { entry in
            NotchIslandWidgetView(entry: entry)
        }
        .configurationDisplayName("NotchIsland")
        .description("Meteo, prossimo evento e controlli musicali.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct NotchIslandWidgets: WidgetBundle {
    var body: some Widget {
        NotchIslandWidget()
    }
}
