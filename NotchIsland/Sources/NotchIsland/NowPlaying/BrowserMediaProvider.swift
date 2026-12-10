import AppKit
import Foundation

/// Video e audio nei browser (YouTube, Twitch, SoundCloud, podcast web…).
///
/// macOS non permette alle app di terze parti di leggere il "Now Playing" di sistema, e i browser
/// non pubblicano notifiche. Le schede vengono quindi lette con AppleScript + JavaScript solo su
/// eventi, mai a intervalli regolari:
/// - quando l'utente esce dal browser (tipicamente subito dopo aver avviato un video);
/// - quando apre il widget musica (`requestRefresh`);
/// - una volta alla fine prevista del contenuto e dopo ogni comando.
/// I metadati vengono da `navigator.mediaSession` (titolo, artista, copertina) se la pagina li espone.
/// Richiede "Consenti JavaScript dagli Apple Events" (Safari: menu Sviluppo; Chrome: Visualizza › Sviluppatore).
@MainActor
final class BrowserMediaProvider: NowPlayingProvider {
    enum Engine: Sendable {
        case safari
        case chromium
    }

    struct Browser: Sendable {
        let bundleID: String
        let name: String
        let engine: Engine
    }

    static let browsers: [Browser] = [
        Browser(bundleID: "com.apple.Safari", name: "Safari", engine: .safari),
        Browser(bundleID: "com.google.Chrome", name: "Chrome", engine: .chromium),
        Browser(bundleID: "company.thebrowser.Browser", name: "Arc", engine: .chromium),
        Browser(bundleID: "com.microsoft.edgemac", name: "Edge", engine: .chromium),
        Browser(bundleID: "com.brave.Browser", name: "Brave", engine: .chromium),
        Browser(bundleID: "com.vivaldi.Vivaldi", name: "Vivaldi", engine: .chromium)
    ]

    let identifier = "browser"
    var onUpdate: (@MainActor (NowPlayingSnapshot?, ArtworkImage?) -> Void)?
    /// Motivo per cui un browser non si può leggere (mostrato nel widget e nelle Impostazioni).
    var onIssue: (@MainActor (String?) -> Void)?

    /// Scheda da cui proviene il contenuto mostrato (per inviarle i comandi).
    private struct Location: Equatable {
        let browser: String
        let window: Int
        let tab: Int
    }

    private struct PageMedia: Decodable {
        let title: String
        let artist: String
        let album: String
        let artwork: String
        let playing: Bool
        let time: Double
        let duration: Double
    }

    private var tokens: [NSObjectProtocol] = []
    private var snapshot: NowPlayingSnapshot?
    private var artwork: ArtworkImage?
    private var location: Location?
    private var refreshTask: Task<Void, Never>?
    private var endTask: Task<Void, Never>?
    private var lastRefresh = Date.distantPast
    private var isRefreshing = false

    private static let minimumInterval: TimeInterval = 10

    func start() {
        guard tokens.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        tokens.append(center.addObserver(forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main) { [weak self] notification in
            let bundleID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated {
                guard let bundleID, Self.browser(for: bundleID) != nil else { return }
                self?.scheduleRefresh(after: .milliseconds(400), force: true)
            }
        })
        tokens.append(center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] notification in
            let bundleID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated {
                guard let self, bundleID == self.location?.browser else { return }
                self.clear()
            }
        })
        scheduleRefresh(after: .seconds(1), force: true)
    }

    func stop() {
        tokens.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        tokens.removeAll()
        refreshTask?.cancel()
        endTask?.cancel()
    }

    /// Lettura immediata (es. Spotify è appena partito o andato in pausa).
    func refreshNow() {
        scheduleRefresh(after: .milliseconds(300), force: true)
    }

    /// Lettura su richiesta (widget aperto): ignorata se l'ultima è più recente di 10 secondi.
    func requestRefresh() {
        scheduleRefresh(after: .zero, force: false)
    }

    func supports(_ command: MediaCommand) -> Bool {
        if case .toggleShuffle = command { return false }
        return true
    }

    func perform(_ command: MediaCommand, current: NowPlayingSnapshot?) {
        guard let location, let browser = Self.browser(for: location.browser) else { return }
        let media = "var m=Array.from(document.querySelectorAll('video,audio')).find(function(e){return !e.paused})||document.querySelector('video,audio');"
        let action: String
        switch command {
        case .togglePlayPause:
            action = "if(m){m.paused?m.play():m.pause()}"
        case .nextTrack:
            action = "var b=document.querySelector('.ytp-next-button');if(b){b.click()}else if(m){m.currentTime=Math.min(m.duration||1e9,m.currentTime+10)}"
        case .previousTrack:
            action = "if(m){m.currentTime=0}"
        case .seek(let time):
            action = "if(m){m.currentTime=\(Self.number(max(time, 0)))}"
        case .skip(let delta):
            action = "if(m){m.currentTime=Math.max(0,m.currentTime+(\(Self.number(delta))))}"
        case .toggleShuffle:
            return
        }
        let script = Self.commandScript(browser: browser, location: location, javascript: media + action)
        Task {
            _ = await AppleScriptRunner.shared.run(script)
            self.scheduleRefresh(after: .milliseconds(350), force: true)
        }
    }

    // MARK: Lettura

    private func scheduleRefresh(after delay: Duration, force: Bool) {
        guard force || Date.now.timeIntervalSince(lastRefresh) >= Self.minimumInterval else { return }
        refreshTask?.cancel()
        refreshTask = Task(priority: .utility) { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    private func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        lastRefresh = .now

        let running = Self.browsers.filter {
            !NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleID).isEmpty
        }
        var paused: (Browser, String)?
        var issue: String?
        defer { onIssue?(issue) }
        for browser in running {
            let value = await AppleScriptRunner.shared.run(Self.readScript(for: browser))
            if case .failure(let code, _) = value {
                // -1743: l'utente non ha consentito a NotchIsland di controllare il browser.
                if code == -1743 {
                    issue = "Consenti a NotchIsland di controllare \(browser.name) in Impostazioni di Sistema › Privacy › Automazione."
                }
                continue
            }
            guard let raw = value.string, !raw.isEmpty else { continue }
            if raw.hasPrefix("ERR|") {
                // Il browser rifiuta il JavaScript inviato con AppleScript: opzione da attivare.
                issue = browser.engine == .safari
                    ? "In Safari attiva Sviluppo › Consenti JavaScript dagli Apple Events (il menu Sviluppo si attiva in Impostazioni › Avanzate)."
                    : "In \(browser.name) attiva Visualizza › Sviluppatore › Consenti JavaScript dagli Apple Events."
                continue
            }
            if raw.contains("\"playing\":true") {
                apply(raw, browser: browser)
                return
            }
            if paused == nil { paused = (browser, raw) }
        }
        if let (browser, raw) = paused {
            apply(raw, browser: browser)
        } else {
            clear()
        }
    }

    /// Formato restituito dallo script: "finestra|scheda|{json}".
    private func apply(_ raw: String, browser: Browser) {
        let parts = raw.split(separator: "|", maxSplits: 2).map(String.init)
        guard parts.count == 3, let window = Int(parts[0]), let tab = Int(parts[1]),
              let data = parts[2].data(using: .utf8),
              let media = try? JSONDecoder().decode(PageMedia.self, from: data)
        else { return }

        location = Location(browser: browser.bundleID, window: window, tab: tab)
        let trackID = "\(browser.bundleID)|\(media.title)|\(media.artist)"
        let trackChanged = trackID != snapshot?.trackID
        let next = NowPlayingSnapshot(
            source: NowPlayingSource(bundleID: browser.bundleID, name: browser.name),
            trackID: trackID,
            title: media.title,
            artist: media.artist,
            album: media.album,
            duration: media.duration > 0 ? media.duration : nil,
            elapsed: media.time,
            elapsedTimestamp: .now,
            playbackRate: media.playing ? 1 : 0,
            isPlaying: media.playing,
            isLive: media.duration <= 0,
            kind: .music
        )
        snapshot = next
        if trackChanged {
            artwork = nil
            loadArtwork(media.artwork, trackID: trackID)
        }
        onUpdate?(next, artwork)
        scheduleEndRefresh(for: next)
    }

    /// Un solo risveglio alla fine prevista del contenuto (per il brano o video successivo).
    private func scheduleEndRefresh(for snapshot: NowPlayingSnapshot) {
        endTask?.cancel()
        guard snapshot.isPlaying, let duration = snapshot.duration else { return }
        let remaining = max(duration - snapshot.elapsed, 0) + 1.5
        endTask = Task(priority: .utility) { [weak self] in
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled else { return }
            self?.scheduleRefresh(after: .zero, force: true)
        }
    }

    private func loadArtwork(_ string: String, trackID: String) {
        guard let url = URL(string: string), url.scheme == "https" else { return }
        Task(priority: .utility) { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = NSImage(data: data),
                  let self, self.snapshot?.trackID == trackID
            else { return }
            self.artwork = ArtworkImage(id: trackID, image: image)
            self.onUpdate?(self.snapshot, self.artwork)
        }
    }

    private func clear() {
        endTask?.cancel()
        guard snapshot != nil else { return }
        snapshot = nil
        artwork = nil
        location = nil
        onUpdate?(nil, nil)
    }

    // MARK: Script

    private static func browser(for bundleID: String) -> Browser? {
        browsers.first { $0.bundleID == bundleID }
    }

    /// JavaScript della pagina: restituisce i dati del media in riproduzione (o in pausa ma avviato),
    /// oppure una stringa vuota. Solo apici singoli: viene inserito in una stringa AppleScript.
    private static let pageScript = """
    (function(){var l=Array.from(document.querySelectorAll('video,audio')).filter(function(e){return e.duration>0||e.currentTime>0});\
    if(!l.length){return ''}var m=l.find(function(e){return !e.paused})||l[0];if(m.paused&&m.currentTime<1){return ''}\
    var d=navigator.mediaSession&&navigator.mediaSession.metadata;var a='';\
    if(d&&d.artwork&&d.artwork.length){a=d.artwork[d.artwork.length-1].src}\
    return JSON.stringify({title:(d&&d.title)||document.title,artist:(d&&d.artist)||location.hostname,album:(d&&d.album)||'',\
    artwork:a,playing:!m.paused,time:m.currentTime,duration:isFinite(m.duration)?m.duration:0})})()
    """

    private static func readScript(for browser: Browser) -> String {
        let run = browser.engine == .safari
            ? "do JavaScript \"\(pageScript)\" in t"
            : "execute t javascript \"\(pageScript)\""
        // Gli errori del JavaScript (opzione "Consenti JavaScript dagli Apple Events" spenta)
        // vengono riportati come "ERR|…" solo se nessuna scheda ha restituito un media.
        return """
        tell application id "\(browser.bundleID)"
            set wi to 0
            set lastErr to ""
            repeat with w in windows
                set wi to wi + 1
                set ti to 0
                repeat with t in tabs of w
                    set ti to ti + 1
                    try
                        set r to \(run)
                        if r is not missing value and r is not "" then return (wi as text) & "|" & (ti as text) & "|" & r
                    on error errMsg number errNum
                        if errNum is not -1728 then set lastErr to (errNum as text) & ":" & errMsg
                    end try
                end repeat
            end repeat
            if lastErr is not "" then return "ERR|" & lastErr
            return ""
        end tell
        """
    }

    private static func commandScript(browser: Browser, location: Location, javascript: String) -> String {
        let tab = "tab \(location.tab) of window \(location.window)"
        let command = browser.engine == .safari
            ? "do JavaScript \"\(javascript)\" in \(tab)"
            : "execute \(tab) javascript \"\(javascript)\""
        return "tell application id \"\(browser.bundleID)\" to \(command)"
    }

    private static func number(_ value: Double) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}
