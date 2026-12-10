import AppKit
import Observation
import SwiftUI

/// Riproduzione corrente da Spotify e Musica (i media dei browser sono disattivati). Vince la sorgente che sta riproducendo;
/// a parità di stato, quella aggiornata più di recente.
@MainActor
@Observable
final class NowPlayingEngine {
    private(set) var snapshot: NowPlayingSnapshot?
    private(set) var artwork: ArtworkImage?
    /// Posizione 0…1 mentre l'utente trascina la barra di avanzamento (`nil` = nessun trascinamento).
    var scrubFraction: Double?
    /// Una sorgente con un brano caricato (Spotify, Musica).
    struct Source: Identifiable, Equatable {
        let id: String
        let snapshot: NowPlayingSnapshot
        let artwork: ArtworkImage?
        /// Volume del lettore (0…1), letto quando si apre la vista con entrambe le sorgenti.
        var volume: Double?
    }

    /// Tutte le sorgenti con un brano caricato: con due o più, il widget offre la vista doppia.
    private(set) var sources: [Source] = []

    /// Perché i video del browser non si possono leggere (`nil` = tutto a posto).
    private(set) var browserIssue: String?
    /// Contatori dei salti di brano (pulsante o swipe): fanno partire l'animazione delle frecce.
    private(set) var nextTrackCount = 0
    private(set) var previousTrackCount = 0

    @ObservationIgnored private let model: NotchViewModel
    @ObservationIgnored private let preferences: NotchPreferences
    @ObservationIgnored private let providers: [NowPlayingProvider]
    @ObservationIgnored private let browser: BrowserMediaProvider
    @ObservationIgnored private var states: [String: ProviderState] = [:]
    @ObservationIgnored private var activeProviderID: String?
    @ObservationIgnored private var pausedRemovalTask: Task<Void, Never>?
    @ObservationIgnored private var isRunning = false

    private struct ProviderState {
        var snapshot: NowPlayingSnapshot?
        var artwork: ArtworkImage?
        var updatedAt: Date
    }

    init(model: NotchViewModel, preferences: NotchPreferences) {
        self.model = model
        self.preferences = preferences
        let browser = BrowserMediaProvider()
        self.browser = browser
        // I media dei browser (Safari, Chrome…) sono disattivati: solo Spotify e Musica.
        providers = [
            ScriptedPlayerProvider(player: .spotify),
            ScriptedPlayerProvider(player: .music)
        ]
    }

    private var activeProvider: NowPlayingProvider? {
        providers.first { $0.identifier == activeProviderID }
    }

    func supports(_ command: MediaCommand) -> Bool {
        snapshot != nil && (activeProvider?.supports(command) ?? false)
    }

    func start() {
        isRunning = true
        for provider in providers {
            let id = provider.identifier
            provider.onUpdate = { [weak self] snapshot, artwork in
                self?.providerDidUpdate(id: id, snapshot: snapshot, artwork: artwork)
            }
            provider.start()
        }
        browser.onIssue = { [weak self] issue in
            guard let self, self.browserIssue != issue else { return }
            self.browserIssue = issue
        }
        model.trackSwipeHandler = { [weak self] forward in
            self?.perform(forward ? .nextTrack : .previousTrack)
        }
        observeWidgetOpening()
    }

    func stop() {
        isRunning = false
        providers.forEach { $0.stop() }
        pausedRemovalTask?.cancel()
        model.trackSwipeHandler = nil
    }

    /// Comando a una sorgente precisa (vista con entrambe le sorgenti).
    func perform(_ command: MediaCommand, on sourceID: String) {
        guard let provider = providers.first(where: { $0.identifier == sourceID }) else { return }
        provider.perform(command, current: states[sourceID]?.snapshot)
    }

    /// Legge il volume di ogni lettore (solo quando serve: apertura della vista doppia).
    func refreshSourceVolumes() {
        for provider in providers.compactMap({ $0 as? ScriptedPlayerProvider }) {
            let id = provider.identifier
            Task { [weak self] in
                guard let volume = await provider.readVolume(), let self,
                      let index = self.sources.firstIndex(where: { $0.id == id }) else { return }
                self.sources[index].volume = volume
            }
        }
    }

    @ObservationIgnored private var volumeTasks: [String: Task<Void, Never>] = [:]

    /// Mentre si trascina lo slider si invia solo l'ultimo valore ogni 80 ms (un comando AppleScript
    /// per ogni pixel di trascinamento sarebbe lento e inutile).
    func setVolume(_ level: Double, on sourceID: String) {
        guard let provider = providers.first(where: { $0.identifier == sourceID }) as? ScriptedPlayerProvider else { return }
        if let index = sources.firstIndex(where: { $0.id == sourceID }) { sources[index].volume = level }
        volumeTasks[sourceID]?.cancel()
        volumeTasks[sourceID] = Task {
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            provider.setVolume(level)
        }
    }

    func perform(_ command: MediaCommand) {
        switch command {
        case .nextTrack: nextTrackCount += 1
        case .previousTrack: previousTrackCount += 1
        default: break
        }
        activeProvider?.perform(command, current: snapshot)
    }

    /// Aprendo il widget musica si chiede ai browser una lettura (ignorata se recente).
    private func observeWidgetOpening() {
        guard isRunning else { return }
        let isMediaOpen = withObservationTracking {
            model.isExpanded && model.selectedModule?.id == NotchViewModel.mediaModuleID
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeWidgetOpening() }
        }
        _ = isMediaOpen
    }

    // MARK: Arbitraggio

    private func providerDidUpdate(id: String, snapshot: NowPlayingSnapshot?, artwork: ArtworkImage?) {
        let wasPlaying = states[id]?.snapshot?.isPlaying
        states[id] = ProviderState(snapshot: snapshot, artwork: artwork, updatedAt: .now)
        _ = wasPlaying
        let candidates = states.filter { $0.value.snapshot != nil }
        let playing = candidates.filter { $0.value.snapshot?.isPlaying == true }
        let winner = (playing.isEmpty ? candidates : playing).max { $0.value.updatedAt < $1.value.updatedAt }

        activeProviderID = winner?.key
        let nextSources = providers.compactMap { provider -> Source? in
            guard let state = states[provider.identifier], let snapshot = state.snapshot else { return nil }
            let volume = sources.first { $0.id == provider.identifier }?.volume
            return Source(id: provider.identifier, snapshot: snapshot, artwork: state.artwork, volume: volume)
        }
        if nextSources != sources { sources = nextSources }
        let next = winner?.value.snapshot
        let nextArtwork = winner?.value.artwork
        if next != self.snapshot { self.snapshot = next }
        if nextArtwork != self.artwork { self.artwork = nextArtwork }
        publishActivity()
    }

    private func publishActivity() {
        guard let snapshot else {
            pausedRemovalTask?.cancel()
            model.removeActivity(id: NotchViewModel.mediaActivityID)
            return
        }

        model.upsert(LiveActivity(
            id: NotchViewModel.mediaActivityID,
            kind: .media,
            symbol: snapshot.isPodcastLike ? "mic.fill" : "music.note",
            tint: .white,
            accessory: snapshot.isPlaying ? .waveform : .symbol("pause.fill"),
            priority: snapshot.isPlaying ? 20 : 5,
            artwork: artwork
        ))

        // Come la Dynamic Island: dopo un minuto di pausa l'attività scompare dall'isola compatta.
        pausedRemovalTask?.cancel()
        if !snapshot.isPlaying {
            pausedRemovalTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, let self, self.snapshot?.isPlaying == false else { return }
                self.model.removeActivity(id: NotchViewModel.mediaActivityID)
            }
        }
    }
}
