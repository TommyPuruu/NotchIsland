import AVKit
import SwiftUI

enum NowPlayingModule {
    static let baseSize = NotchViewModel.defaultContentSize
    static let slidersHeight: CGFloat = 22

    @MainActor
    static func descriptor(
        engine: NowPlayingEngine,
        controls: SystemControls,
        preferences: NotchPreferences,
        system: SystemActivityMonitor
    ) -> NotchModuleDescriptor {
        NotchModuleDescriptor(
            id: NotchViewModel.mediaModuleID,
            title: "In riproduzione",
            systemImage: "music.note",
            contentSize: {
                var size = baseSize
                if preferences.spotifyShowsSystemSliders, engine.snapshot != nil {
                    size.height += slidersHeight
                }
                return size
            },
            content: {
                AnyView(SpotifyCard(
                    engine: engine,
                    controls: controls,
                    preferences: preferences,
                    system: system
                ))
            }
        )
    }
}

/// Scheda musica compatta: copertina, titolo, artista, waveform, avanzamento e una riga di controlli.
private struct SpotifyCard: View {
    let engine: NowPlayingEngine
    let controls: SystemControls
    let preferences: NotchPreferences
    let system: SystemActivityMonitor

    @State private var showsAllSources = false

    var body: some View {
        if showsAllSources, engine.sources.count >= 2 {
            DualSourceView(engine: engine, tint: NotchPalette.fill(preferences)) {
                withAnimation(.smooth(duration: 0.3)) { showsAllSources = false }
            }
            .modifier(FadeInOnAppear(reduced: false))
        } else if let snapshot = engine.snapshot {
            // 56 + 10 + 12 + 10 + 24 = 112: la scheda riempie esattamente l'area del widget, così il
            // margine sotto i pulsanti è uguale a quello a sinistra della copertina.
            VStack(spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    FlippingArtwork(
                        artwork: engine.artwork,
                        size: 56,
                        cornerRadius: 11,
                        flipEnabled: preferences.spotifyFlipAnimationEnabled && !system.prefersReducedEffects
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(snapshot.title)
                            .font(.system(size: 15, weight: .bold))
                            .lineLimit(1)
                        Text(snapshot.artist.uppercased())
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.5))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    // Solo con due sorgenti attive (es. Spotify e Musica): apre la vista con entrambe.
                    if engine.sources.count >= 2 {
                        Button {
                            engine.refreshSourceVolumes()
                            withAnimation(.smooth(duration: 0.3)) { showsAllSources = true }
                        } label: {
                            Image(systemName: "rectangle.split.1x2")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.75))
                                .frame(width: 26, height: 24)
                                .background(Circle().fill(Color.white.opacity(0.1)))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Mostra entrambe le sorgenti")
                    }
                    waveformBadge(isPlaying: snapshot.isPlaying)
                }

                PlaybackScrubber(engine: engine, snapshot: snapshot, tint: NotchPalette.fill(preferences))

                TransportRow(engine: engine, snapshot: snapshot, controls: controls, accent: NotchPalette.fill(preferences))

                if preferences.spotifyShowsSystemSliders {
                    HStack(spacing: 16) {
                        if controls.supportsVolume {
                            CompactSlider(
                                symbol: controls.isMuted || controls.volume <= 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                value: controls.isMuted ? 0 : controls.volume,
                                tint: NotchPalette.fill(preferences)
                            ) { controls.setVolume($0) }
                        }
                        if controls.supportsBrightness {
                            CompactSlider(symbol: "sun.max.fill", value: controls.brightness, tint: NotchPalette.fill(preferences)) {
                                controls.setBrightness($0)
                            }
                        }
                    }
                    .frame(height: NowPlayingModule.slidersHeight - 10)
                    .onAppear { controls.refreshBrightness() }
                }
            }
        } else {
            SpotifyEmptyView(issue: engine.browserIssue)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func waveformBadge(isPlaying: Bool) -> some View {
        if preferences.liveWaveformsEnabled && !system.isLowPowerModeEnabled {
            LiveWaveformView(
                tint: tint,
                barCount: 4,
                isPlaying: isPlaying && !system.isRenderingSuspended,
                frameRate: system.microAnimationFrameRate
            )
            .frame(width: 18, height: 14)
        } else {
            Image(systemName: "waveform")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
        }
    }

    /// La waveform prende il colore della copertina.
    private var tint: Color {
        engine.artwork.map { Color(nsColor: $0.accent) } ?? .white.opacity(0.9)
    }
}

/// Due sorgenti insieme (es. Spotify e Musica), nella stessa misura della scheda normale: per
/// ciascuna copertina, titolo, indietro / play-pausa / avanti e il suo volume.
private struct DualSourceView: View {
    let engine: NowPlayingEngine
    let tint: Color
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(engine.sources.prefix(2).enumerated()), id: \.element.id) { index, source in
                if index > 0 {
                    Divider().overlay(Color.white.opacity(0.08)).padding(.vertical, 5)
                }
                SourceRow(source: source, engine: engine, tint: tint)
            }
        }
        .frame(maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(Color.white.opacity(0.1)))
            }
            .buttonStyle(.plain)
            .offset(x: 6, y: -8)
            .help("Torna alla scheda normale")
        }
    }
}

private struct SourceRow: View {
    let source: NowPlayingEngine.Source
    let engine: NowPlayingEngine
    let tint: Color

    var body: some View {
        HStack(spacing: 9) {
            ArtworkTile(artwork: source.artwork, size: 36, cornerRadius: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(source.snapshot.title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Text(source.snapshot.source.name)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 2) {
                control("backward.fill", 11) { engine.perform(.previousTrack, on: source.id) }
                control(source.snapshot.isPlaying ? "pause.fill" : "play.fill", 14) { engine.perform(.togglePlayPause, on: source.id) }
                control("forward.fill", 11) { engine.perform(.nextTrack, on: source.id) }
            }
            HStack(spacing: 4) {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55))
                CompactLevelBar(level: source.volume ?? 0.5, tint: tint, reducedEffects: false) { value in
                    engine.setVolume(value, on: source.id)
                }
                .frame(width: 46, height: 12)
                .opacity(source.volume == nil ? 0.4 : 1)
            }
        }
        .frame(height: 44)
    }

    private func control(_ symbol: String, _ size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 22, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct SpotifyEmptyView: View {
    let issue: String?

    var body: some View {
        HStack(spacing: 11) {
            ArtworkTile(artwork: nil, size: 56, cornerRadius: 11)
            VStack(alignment: .leading, spacing: 3) {
                Text("In riproduzione")
                    .font(.system(size: 14, weight: .bold))
                if let issue {
                    // Perché un video nel browser non compare (es. opzione di Safari spenta).
                    Text(issue)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("NESSUN BRANO IN RIPRODUZIONE")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.45))
                }
            }
        }
    }
}

/// "0:00 ──────── -1:44": tempo calcolato dal timestamp; la `TimelineView` è in pausa quando
/// Spotify non riproduce o mentre l'utente trascina.
private struct PlaybackScrubber: View {
    let engine: NowPlayingEngine
    let snapshot: NowPlayingSnapshot
    let tint: Color

    var body: some View {
        let isScrubbing = engine.scrubFraction != nil
        TimelineView(.animation(minimumInterval: 1, paused: !snapshot.isPlaying || isScrubbing)) { timeline in
            let duration = snapshot.duration ?? 0
            let elapsed = snapshot.elapsed(at: timeline.date)
            let fraction = engine.scrubFraction ?? (duration > 0 ? elapsed / duration : 0)

            HStack(spacing: 8) {
                RollingTime(seconds: engine.scrubFraction.map { $0 * duration } ?? elapsed, countsDown: false)
                    .frame(width: 34, alignment: .leading)
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.2))
                        Capsule()
                            .fill(tint)
                            .frame(width: max(3, proxy.size.width * min(max(fraction, 0), 1)))
                    }
                    .frame(height: isScrubbing ? 6 : 4)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                engine.scrubFraction = min(max(value.location.x / max(proxy.size.width, 1), 0), 1)
                            }
                            .onEnded { _ in
                                if let fraction = engine.scrubFraction, duration > 0 {
                                    engine.perform(.seek(to: fraction * duration))
                                }
                                engine.scrubFraction = nil
                            }
                    )
                }
                .frame(height: 12)
                RollingTime(seconds: max(duration - elapsed, 0), prefix: "-")
                    .frame(width: 38, alignment: .trailing)
            }
            .font(.system(size: 10, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.5))
            .animation(.snappy(duration: 0.2), value: isScrubbing)
        }
    }
}

/// Cinque controlli distribuiti sulla larghezza: casuale, indietro, play/pausa, avanti, uscita audio.
private struct TransportRow: View {
    let engine: NowPlayingEngine
    let snapshot: NowPlayingSnapshot
    let controls: SystemControls
    let accent: Color

    var body: some View {
        HStack(spacing: 0) {
            if engine.supports(.toggleShuffle) {
                control(snapshot.isShuffling ? "shuffle.circle.fill" : "shuffle", size: 14, tint: snapshot.isShuffling ? accent : .white) {
                    engine.perform(.toggleShuffle)
                }
                .help("Casuale")
            } else {
                // Sorgente senza "Casuale" (es. un video nel browser): si mostra l'app di provenienza.
                Group {
                    if let icon = snapshot.source.icon {
                        Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                    }
                }
                .frame(maxWidth: .infinity)
                .help(snapshot.source.name)
            }
            if snapshot.isPodcastLike {
                control("gobackward.15", size: 16) { engine.perform(.skip(by: -15)) }
            } else {
                SkipTrackButton(forward: false, size: 16, trigger: engine.previousTrackCount) {
                    engine.perform(.previousTrack)
                }
            }
            control(snapshot.isPlaying ? "pause.fill" : "play.fill", size: 22) {
                engine.perform(.togglePlayPause)
            }
            if snapshot.isPodcastLike {
                control("goforward.30", size: 16) { engine.perform(.skip(by: 30)) }
            } else {
                SkipTrackButton(forward: true, size: 16, trigger: engine.nextTrackCount) {
                    engine.perform(.nextTrack)
                }
            }
            OutputDeviceButton(symbol: controls.outputSymbol, name: controls.outputName)
                .frame(maxWidth: .infinity)
        }
        .frame(height: 24)
    }

    private func control(_ symbol: String, size: CGFloat, tint: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(tint)
                .contentTransition(.symbolEffect(.replace))
                .frame(maxWidth: .infinity, minHeight: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
    }
}

/// Avanti / indietro come in Musica: al salto i due triangoli scorrono come un treno nella
/// direzione del salto — il primo esce rimpicciolendosi, uno nuovo entra crescendo dall'altro lato —
/// mentre il pulsante resta fermo. Parte sia dal clic sia dallo swipe (`trigger`).
private struct SkipTrackButton: View {
    let forward: Bool
    let size: CGFloat
    let trigger: Int
    let action: () -> Void

    /// 0 → 1 durante lo scorrimento; poi torna a 0 senza animazione (posizione identica).
    @State private var progress: CGFloat = 0

    var body: some View {
        Button(action: action) {
            let step = size * 0.62
            ZStack {
                ForEach(0..<3, id: \.self) { index in
                    // Posizioni: -1.5, -0.5, +0.5 passi; avanzano di un passo con `progress`.
                    let position = (CGFloat(index) - 1.5 + progress) * step
                    let scale: CGFloat = switch index {
                    case 0: progress
                    case 2: 1 - progress
                    default: 1
                    }
                    Image(systemName: "play.fill")
                        .font(.system(size: size * 0.78, weight: .semibold))
                        .scaleEffect(max(scale, 0.001))
                        .opacity(Double(scale))
                        .offset(x: position)
                }
            }
            .scaleEffect(x: forward ? 1 : -1, y: 1)
            .frame(maxWidth: .infinity, minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .onChange(of: trigger) {
            var reset = Transaction()
            reset.disablesAnimations = true
            withTransaction(reset) { progress = 0 }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                progress = 1
            } completion: {
                withTransaction(reset) { progress = 0 }
            }
        }
    }
}

/// Icona del dispositivo di uscita (AirPods, cuffie, Mac…); il clic apre il selettore AirPlay di
/// sistema, il cui pulsante trasparente sta sotto l'icona.
private struct OutputDeviceButton: View {
    let symbol: String
    let name: String

    var body: some View {
        ZStack {
            AudioRoutePicker()
                .frame(width: 26, height: 24)
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .allowsHitTesting(false)
        }
        .help(name.isEmpty ? "Uscita audio" : name)
    }
}

private struct AudioRoutePicker: NSViewRepresentable {
    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.isRoutePickerButtonBordered = false
        view.setRoutePickerButtonColor(.clear, for: .normal)
        view.setRoutePickerButtonColor(.clear, for: .normalHighlighted)
        view.setRoutePickerButtonColor(.clear, for: .active)
        view.setRoutePickerButtonColor(.clear, for: .activeHighlighted)
        return view
    }

    func updateNSView(_ nsView: AVRoutePickerView, context: Context) {}
}
