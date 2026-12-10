import AppKit
import Foundation

enum MediaKind: String, Sendable {
    case music
    case podcast
}

struct NowPlayingSource: Equatable, Sendable {
    let bundleID: String
    let name: String

    @MainActor
    var icon: NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}

struct NowPlayingSnapshot: Equatable, Sendable {
    var source: NowPlayingSource
    var trackID: String
    var title: String
    var artist: String
    var album: String
    /// `nil` per contenuti senza durata.
    var duration: TimeInterval?
    var elapsed: TimeInterval
    var elapsedTimestamp: Date
    var playbackRate: Double
    var isPlaying: Bool
    var isLive: Bool
    var kind: MediaKind
    /// Riproduzione casuale attiva (letta una volta per brano, non dalla notifica).
    var isShuffling = false

    /// Posizione estrapolata dal timestamp: nessun polling. In pausa resta ferma.
    func elapsed(at date: Date) -> TimeInterval {
        guard isPlaying else { return elapsed }
        let value = elapsed + date.timeIntervalSince(elapsedTimestamp) * max(playbackRate, 0)
        guard let duration, duration > 0 else { return value }
        return min(max(value, 0), duration)
    }

    var isPodcastLike: Bool { kind == .podcast }
}

enum MediaCommand: Sendable, Equatable {
    case togglePlayPause
    case nextTrack
    case previousTrack
    case seek(to: TimeInterval)
    case skip(by: TimeInterval)
    case toggleShuffle
}

/// Una sorgente Now Playing che notifica i cambi tramite `onUpdate` (event-driven).
@MainActor
protocol NowPlayingProvider: AnyObject {
    var identifier: String { get }
    var onUpdate: (@MainActor (NowPlayingSnapshot?, ArtworkImage?) -> Void)? { get set }
    func start()
    func stop()
    func supports(_ command: MediaCommand) -> Bool
    func perform(_ command: MediaCommand, current: NowPlayingSnapshot?)
}
