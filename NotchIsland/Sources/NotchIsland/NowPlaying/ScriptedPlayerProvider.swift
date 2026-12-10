import AppKit
import Foundation

// MARK: - AppleScript fuori dal main thread

/// Valore AppleScript convertito in tipi `Sendable`.
enum ScriptValue: Sendable {
    case text(String)
    case number(Double)
    case data(Data)
    case list([ScriptValue])
    /// Lo script è fallito (es. -1743 = automazione non consentita).
    case failure(code: Int, message: String)
    case none

    var string: String? {
        if case .text(let value) = self { return value }
        if case .number(let value) = self { return String(value) }
        return nil
    }

    var double: Double? {
        switch self {
        case .number(let value): value
        case .text(let value): Double(value.replacingOccurrences(of: ",", with: "."))
        default: nil
        }
    }

    subscript(index: Int) -> ScriptValue {
        guard case .list(let items) = self, items.indices.contains(index) else { return .none }
        return items[index]
    }
}

/// Serializza gli Apple Events su un attore dedicato: il main thread non viene mai bloccato.
actor AppleScriptRunner {
    static let shared = AppleScriptRunner()

    private var cache: [String: NSAppleScript] = [:]

    func run(_ source: String) -> ScriptValue {
        let script: NSAppleScript
        if let cached = cache[source] {
            script = cached
        } else if let created = NSAppleScript(source: source) {
            cache[source] = created
            script = created
        } else {
            return .none
        }
        var error: NSDictionary?
        let descriptor = script.executeAndReturnError(&error)
        if let error {
            let code = (error[NSAppleScript.errorNumber] as? Int) ?? 0
            let message = (error[NSAppleScript.errorMessage] as? String) ?? ""
            return .failure(code: code, message: message)
        }
        return Self.convert(descriptor)
    }

    private static func convert(_ descriptor: NSAppleEventDescriptor) -> ScriptValue {
        let type = descriptor.descriptorType
        if type == fourCC("list") {
            let count = descriptor.numberOfItems
            guard count > 0 else { return .list([]) }
            return .list((1...count).map { index in
                descriptor.atIndex(index).map(convert) ?? .none
            })
        }
        if type == fourCC("doub") || type == fourCC("long") || type == fourCC("sing") || type == fourCC("comp") {
            return .number(descriptor.doubleValue)
        }
        if type == fourCC("true") { return .number(1) }
        if type == fourCC("fals") { return .number(0) }
        if let string = descriptor.stringValue {
            return .text(string)
        }
        return descriptor.data.isEmpty ? .none : .data(descriptor.data)
    }

    private static func fourCC(_ string: String) -> DescType {
        string.utf8.reduce(0) { ($0 << 8) | DescType($1) }
    }
}

// MARK: - Payload delle notifiche dei player

/// `userInfo` della notifica distribuita, copiato in tipi `Sendable` sul thread della notifica.
struct PlayerNotificationInfo: Sendable {
    private var strings: [String: String] = [:]
    private var numbers: [String: Double] = [:]

    init(_ userInfo: [AnyHashable: Any]?) {
        for (key, value) in userInfo ?? [:] {
            guard let key = key as? String else { continue }
            if let string = value as? String {
                strings[key] = string
            } else if let number = value as? NSNumber {
                numbers[key] = number.doubleValue
                strings[key] = number.stringValue
            }
        }
    }

    subscript(string key: String) -> String? { strings[key] }
    subscript(number key: String) -> Double? { numbers[key] }
}

// MARK: - Player scriptabili (Spotify, Musica)

/// Descrive un player che pubblica una notifica distribuita a ogni cambio di stato.
struct ScriptedPlayer: Sendable, Equatable {
    enum ArtworkSource: Sendable, Equatable {
        /// Espressione AppleScript che restituisce l'URL https della copertina.
        case url(String)
        /// Espressione AppleScript che restituisce i dati grezzi dell'immagine.
        case rawData(String)
    }

    let bundleID: String
    let name: String
    let notification: String
    let trackIDKey: String
    /// Chiave della durata in millisecondi.
    let durationKey: String
    /// Chiave della posizione (secondi) se la notifica la include; altrimenti si legge una volta.
    let positionKey: String?
    let shuffleProperty: String
    let artwork: ArtworkSource
    /// Restituisce {nome, artista, album, durata in secondi, stato, id, posizione}.
    let initialStateScript: String

    static let spotify = ScriptedPlayer(
        bundleID: "com.spotify.client",
        name: "Spotify",
        notification: "com.spotify.client.PlaybackStateChanged",
        trackIDKey: "Track ID",
        durationKey: "Duration",
        positionKey: "Playback Position",
        shuffleProperty: "shuffling",
        artwork: .url("artwork url of current track"),
        initialStateScript: """
        tell application id "com.spotify.client"
            if player state is stopped then return {}
            set t to current track
            return {name of t, artist of t, album of t, (duration of t) / 1000, (player state as text), id of t, player position}
        end tell
        """
    )

    static let music = ScriptedPlayer(
        bundleID: "com.apple.Music",
        name: "Musica",
        notification: "com.apple.Music.playerInfo",
        trackIDKey: "PersistentID",
        durationKey: "Total Time",
        positionKey: nil,
        shuffleProperty: "shuffle enabled",
        artwork: .rawData("raw data of artwork 1 of current track"),
        initialStateScript: """
        tell application id "com.apple.Music"
            if player state is stopped then return {}
            set t to current track
            return {name of t, artist of t, album of t, duration of t, (player state as text), (persistent ID of t), player position}
        end tell
        """
    )
}

/// Provider event-driven per Spotify e Musica.
/// - Stato e titolo arrivano dalla notifica distribuita: nessun timer, nessun AppleScript ricorrente.
/// - AppleScript solo per: stato iniziale (una volta), copertina e stato Casuale al cambio brano,
///   posizione quando la notifica non la include, comandi dell'utente.
/// - Il tempo trascorso è estrapolato dal timestamp (`NowPlayingSnapshot.elapsed(at:)`).
@MainActor
final class ScriptedPlayerProvider: NowPlayingProvider {
    let player: ScriptedPlayer
    var identifier: String { player.bundleID }
    var onUpdate: (@MainActor (NowPlayingSnapshot?, ArtworkImage?) -> Void)?

    private var token: NSObjectProtocol?
    private var terminationToken: NSObjectProtocol?
    private var snapshot: NowPlayingSnapshot?
    private var artwork: ArtworkImage?
    private var trackTask: Task<Void, Never>?

    private var source: NowPlayingSource { NowPlayingSource(bundleID: player.bundleID, name: player.name) }

    init(player: ScriptedPlayer) {
        self.player = player
    }

    var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: player.bundleID).isEmpty
    }

    func start() {
        guard token == nil else { return }
        token = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(player.notification),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let info = PlayerNotificationInfo(notification.userInfo)
            MainActor.assumeIsolated {
                self?.handle(info)
            }
        }
        let bundleID = player.bundleID
        terminationToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let terminated = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated {
                guard terminated == bundleID else { return }
                self?.clear()
            }
        }
        if isRunning {
            Task { await self.loadInitialState() }
        }
    }

    func stop() {
        if let token {
            DistributedNotificationCenter.default().removeObserver(token)
        }
        if let terminationToken {
            NSWorkspace.shared.notificationCenter.removeObserver(terminationToken)
        }
        token = nil
        terminationToken = nil
        trackTask?.cancel()
    }

    func supports(_ command: MediaCommand) -> Bool { true }

    /// Volume del lettore (0…1), indipendente dal volume del Mac. `nil` se non leggibile.
    func readVolume() async -> Double? {
        let value = await AppleScriptRunner.shared.run("tell application id \"\(player.bundleID)\" to get sound volume")
        return value.double.map { min(max($0 / 100, 0), 1) }
    }

    func setVolume(_ level: Double) {
        let percent = Int((min(max(level, 0), 1) * 100).rounded())
        let script = "tell application id \"\(player.bundleID)\" to set sound volume to \(percent)"
        Task { _ = await AppleScriptRunner.shared.run(script) }
    }

    func perform(_ command: MediaCommand, current: NowPlayingSnapshot?) {
        guard isRunning else { return }
        let body: String
        switch command {
        case .togglePlayPause: body = "playpause"
        case .nextTrack: body = "next track"
        case .previousTrack: body = "previous track"
        case .seek(let time): body = "set player position to \(Self.number(max(time, 0)))"
        case .skip(let delta): body = "set player position to (player position + \(Self.number(delta)))"
        case .toggleShuffle: body = "set \(player.shuffleProperty) to not \(player.shuffleProperty)"
        }
        let script = "tell application id \"\(player.bundleID)\" to \(body)"
        Task {
            _ = await AppleScriptRunner.shared.run(script)
            switch command {
            case .seek, .skip: await self.refreshPosition()
            case .toggleShuffle: await self.refreshShuffle()
            default: break
            }
        }
    }

    // MARK: Eventi

    private func handle(_ info: PlayerNotificationInfo) {
        let state = info[string: "Player State"]?.lowercased()
        guard state != "stopped", let title = info[string: "Name"] else {
            clear()
            return
        }
        let trackID = info[string: player.trackIDKey] ?? title
        let durationMilliseconds = info[number: player.durationKey] ?? 0
        let isPlaying = state == "playing"
        let trackChanged = trackID != snapshot?.trackID
        let position = player.positionKey.flatMap { info[number: $0] }
            ?? (trackChanged ? 0 : snapshot?.elapsed(at: .now) ?? 0)
        var next = NowPlayingSnapshot(
            source: source,
            trackID: trackID,
            title: title,
            artist: info[string: "Artist"] ?? "",
            album: info[string: "Album"] ?? "",
            duration: durationMilliseconds > 0 ? durationMilliseconds / 1000 : nil,
            elapsed: position,
            elapsedTimestamp: .now,
            playbackRate: isPlaying ? 1 : 0,
            isPlaying: isPlaying,
            isLive: false,
            kind: trackID.contains(":episode:") ? .podcast : .music
        )
        next.isShuffling = snapshot?.isShuffling ?? false
        snapshot = next
        onUpdate?(next, artwork)

        if trackChanged {
            // La copertina precedente resta finché arriva la nuova: il flip 3D scambia le immagini.
            loadTrackDetails(for: next)
        } else if player.positionKey == nil {
            Task { await refreshPosition() }
        }
    }

    private func clear() {
        trackTask?.cancel()
        snapshot = nil
        artwork = nil
        onUpdate?(nil, nil)
    }

    private func loadInitialState() async {
        let value = await AppleScriptRunner.shared.run(player.initialStateScript)
        guard snapshot == nil, let title = value[0].string else { return }
        let state = value[4].string?.lowercased()
        let trackID = value[5].string ?? title
        let duration = value[3].double ?? 0
        let initial = NowPlayingSnapshot(
            source: source,
            trackID: trackID,
            title: title,
            artist: value[1].string ?? "",
            album: value[2].string ?? "",
            duration: duration > 0 ? duration : nil,
            elapsed: value[6].double ?? 0,
            elapsedTimestamp: .now,
            playbackRate: state == "playing" ? 1 : 0,
            isPlaying: state == "playing",
            isLive: false,
            kind: trackID.contains(":episode:") ? .podcast : .music
        )
        snapshot = initial
        onUpdate?(initial, artwork)
        loadTrackDetails(for: initial)
    }

    /// Una volta per brano: stato Casuale, posizione (se manca nella notifica) e copertina.
    private func loadTrackDetails(for track: NowPlayingSnapshot) {
        trackTask?.cancel()
        let trackID = track.trackID
        let player = player
        trackTask = Task(priority: .utility) { [weak self] in
            await self?.refreshShuffle()
            if player.positionKey == nil {
                await self?.refreshPosition()
            }
            guard let image = await Self.fetchArtwork(player: player), !Task.isCancelled,
                  let self, self.snapshot?.trackID == trackID
            else { return }
            self.artwork = ArtworkImage(id: "\(player.bundleID)-\(trackID)", image: image)
            self.onUpdate?(self.snapshot, self.artwork)
        }
    }

    nonisolated private static func fetchArtwork(player: ScriptedPlayer) async -> NSImage? {
        switch player.artwork {
        case .url(let expression):
            let value = await AppleScriptRunner.shared.run("tell application id \"\(player.bundleID)\" to get \(expression)")
            guard let string = value.string, let url = URL(string: string), url.scheme == "https",
                  let (data, _) = try? await URLSession.shared.data(from: url)
            else { return nil }
            return NSImage(data: data)
        case .rawData(let expression):
            let value = await AppleScriptRunner.shared.run("""
            tell application id "\(player.bundleID)"
                try
                    return \(expression)
                end try
                return ""
            end tell
            """)
            guard case .data(let data) = value else { return nil }
            return NSImage(data: data)
        }
    }

    /// La notifica non include lo stato Casuale: si legge una volta per brano e dopo il comando.
    private func refreshShuffle() async {
        let value = await AppleScriptRunner.shared.run("tell application id \"\(player.bundleID)\" to get \(player.shuffleProperty)")
        guard var current = snapshot, let flag = value.double else { return }
        let shuffling = flag != 0
        guard current.isShuffling != shuffling else { return }
        current.isShuffling = shuffling
        snapshot = current
        onUpdate?(current, artwork)
    }

    private func refreshPosition() async {
        let value = await AppleScriptRunner.shared.run("tell application id \"\(player.bundleID)\" to get player position")
        guard var current = snapshot, let position = value.double else { return }
        current.elapsed = position
        current.elapsedTimestamp = .now
        snapshot = current
        onUpdate?(current, artwork)
    }

    private static func number(_ value: Double) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}
