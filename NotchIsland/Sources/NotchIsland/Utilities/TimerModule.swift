import SwiftUI

enum TimerModule {
    @MainActor
    static func descriptor(engine: TimerEngine, model: NotchViewModel) -> NotchModuleDescriptor {
        NotchModuleDescriptor(
            id: "utility.timer",
            title: "Timer",
            systemImage: "timer",
            contentSize: { NotchViewModel.defaultContentSize },
            content: { AnyView(TimerModuleView(engine: engine, model: model)) },
            onScroll: { delta in engine.handleScroll(delta) }
        )
    }
}

private struct TimerModuleView: View {
    let engine: TimerEngine
    let model: NotchViewModel

    var body: some View {
        HStack(spacing: 16) {
            TimerDial(engine: engine, model: model, size: 104)
                .id(engine.mode)
                .modifier(FadeInOnAppear(reduced: false))
            VStack(alignment: .leading, spacing: 9) {
                ModePicker(engine: engine)
                // Cambiando modalità i controlli entrano in dissolvenza scorrendo appena dal basso.
                Group {
                    switch engine.mode {
                    case .timer: TimerControls(engine: engine)
                    case .stopwatch: StopwatchControls(engine: engine)
                    case .pomodoro: PomodoroControls(engine: engine)
                    }
                }
                .id(engine.mode)
                .modifier(SlideInOnAppear())
            }
            // Colonna allineata in alto: il selettore resta fermo anche quando i controlli sotto
            // cambiano altezza passando da Timer a Cronometro a Studio.
            .padding(.top, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxHeight: .infinity)
    }
}

// MARK: - Ghiera

/// Anello di avanzamento con il tempo al centro. A timer fermo minuti e secondi sono due rotelle
/// come nel Timer di iPhone: con il cursore sopra compaiono i valori vicini e lo scorrimento a due
/// dita li fa girare (i minuti vanno oltre 60, fino a 599).
private struct TimerDial: View {
    let engine: TimerEngine
    let model: NotchViewModel
    let size: CGFloat

    var body: some View {
        let isStopwatch = engine.mode == .stopwatch
        let animating = isStopwatch ? engine.isStopwatchRunning : engine.isCountdownRunning
        let isEditing = !isStopwatch && !engine.isCountdownActive
        // Un aggiornamento al secondo solo mentre il conteggio scorre; altrimenti la vista è in pausa.
        TimelineView(.animation(minimumInterval: 1, paused: !animating)) { timeline in
            let tint: Color = engine.isPomodoroSession ? engine.pomodoroPhase.tint : .orange
            let progress = isStopwatch
                ? (engine.stopwatchElapsed(at: timeline.date).truncatingRemainder(dividingBy: 60)) / 60
                : engine.progress(at: timeline.date)
            ZStack {
                Circle().stroke(Color.white.opacity(0.12), lineWidth: 5)
                // L'anello colorato compare solo con un timer avviato (o in pausa): mentre si imposta
                // la durata non direbbe nulla (60 e 300 minuti sembrerebbero uguali). Il cronometro
                // non ha anello.
                if !isStopwatch, engine.isCountdownActive {
                    Circle()
                        .trim(from: 0, to: min(max(progress, 0.001), 1))
                        .stroke(tint, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: animating ? 1 : 0.25), value: progress)
                        .modifier(FadeInOnAppear(reduced: false))
                }
                if isEditing {
                    HStack(spacing: 1) {
                        TimeWheel(id: "minutes", model: model, range: 0...TimerEngine.maximumDraftMinutes,
                                  value: { engine.draftMinutesPart }) { engine.setDraft(minutes: $0, seconds: engine.draftSecondsPart) }
                        Text(":").padding(.bottom, 2)
                        TimeWheel(id: "seconds", model: model, range: 0...59,
                                  value: { engine.draftSecondsPart }) { engine.setDraft(minutes: engine.draftMinutesPart, seconds: $0) }
                    }
                    .font(.system(size: 19, weight: .semibold, design: .rounded))
                } else {
                    VStack(spacing: 0) {
                        RollingTime(
                            seconds: isStopwatch ? engine.stopwatchElapsed(at: timeline.date) : engine.remaining(at: timeline.date),
                            countsDown: !isStopwatch
                        )
                        .font(.system(size: 19, weight: .semibold, design: .rounded))
                        if engine.isPomodoroSession {
                            Text(engine.pomodoroPhase.title)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(tint)
                        }
                    }
                }
            }
            .frame(width: size, height: size)
        }
    }
}

/// Rotella verticale in stile iOS: valore centrale evidenziato, vicini inclinati e sfumati sopra e
/// sotto (visibili solo con il cursore sopra). Mentre il cursore è sulla rotella lo scorrimento è
/// catturato (`scrollCaptureHandler`): il menu non si chiude e non cambia widget.
private struct TimeWheel: View {
    let id: String
    let model: NotchViewModel
    let range: ClosedRange<Int>
    let value: () -> Int
    let onChange: (Int) -> Void

    @State private var isHovering = false
    @State private var scroll = WheelScrollState()

    private let rowHeight: CGFloat = 20
    private let visibleNeighbors = 2

    var body: some View {
        let current = value()
        ZStack {
            // Banda di selezione, come nel selettore del Timer di iPhone.
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.white.opacity(isHovering ? 0.12 : 0))
                .frame(height: rowHeight)
            ForEach(rows(around: current), id: \.self) { number in
                let distance = CGFloat(number - current)
                Text(Self.label(number))
                    .monospacedDigit()
                    .scaleEffect(distance == 0 ? 1 : 0.82)
                    .rotation3DEffect(.degrees(Double(-distance) * 26), axis: (x: 1, y: 0, z: 0), perspective: 0.5)
                    .opacity(distance == 0 ? 1 : (isHovering ? (abs(distance) == 1 ? 0.45 : 0.18) : 0))
                    .offset(y: distance * rowHeight * 0.92)
                    .transition(.opacity)
            }
        }
        .frame(width: current > 99 ? 40 : 28, height: rowHeight * CGFloat(2 * visibleNeighbors + 1) * 0.8)
        .clipped()
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.18)) { isHovering = hovering }
            if hovering {
                scroll.reset()
                model.scrollCaptureOwner = id
                model.scrollCaptureHandler = { [scroll] sample in
                    let steps = scroll.steps(for: sample, rowHeight: rowHeight)
                    guard steps != 0 else { return }
                    let next = min(max(value() + steps, range.lowerBound), range.upperBound)
                    guard next != value() else { return }
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) { onChange(next) }
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                }
            } else if model.scrollCaptureOwner == id {
                model.scrollCaptureOwner = nil
                model.scrollCaptureHandler = nil
            }
        }
        .onDisappear {
            if model.scrollCaptureOwner == id {
                model.scrollCaptureOwner = nil
                model.scrollCaptureHandler = nil
            }
        }
    }

    private func rows(around current: Int) -> [Int] {
        let lower = max(current - visibleNeighbors, range.lowerBound)
        let upper = min(current + visibleNeighbors, range.upperBound)
        return Array(lower...upper)
    }

    private static func label(_ number: Int) -> String {
        String(format: "%02d", number)
    }
}

/// Accumula lo scorrimento e lo converte in scatti della rotella. Dita verso l'alto = valori più
/// alti (la rotella sale), come su iPhone; anche l'inerzia fa girare la rotella.
@MainActor
final class WheelScrollState {
    private var accumulated: CGFloat = 0

    func reset() { accumulated = 0 }

    func steps(for sample: ScrollSample, rowHeight: CGFloat) -> Int {
        guard sample.hasPreciseDeltas else {
            // Rotella del mouse: uno scatto per tacca.
            return sample.deltaY > 0 ? 1 : (sample.deltaY < 0 ? -1 : 0)
        }
        if sample.phase == .began { accumulated = 0 }
        // Delta nella direzione delle dita (positivo = verso il basso).
        let fingerDelta = sample.deltaY * (sample.isDirectionInverted ? 1 : -1)
        accumulated -= fingerDelta
        let threshold = rowHeight * 0.6
        let steps = Int(accumulated / threshold)
        accumulated -= CGFloat(steps) * threshold
        return steps
    }
}

// MARK: - Controlli

/// Selettore Timer / Cronometro / Studio: la capsula chiara scorre sotto la voce scelta.
private struct ModePicker: View {
    let engine: TimerEngine

    private let segmentWidth: CGFloat = 66
    private let modes = TimerEngine.Mode.allCases

    var body: some View {
        let index = CGFloat(modes.firstIndex(of: engine.mode) ?? 0)
        ZStack(alignment: .leading) {
            Capsule()
                .fill(Color.white.opacity(0.2))
                .frame(width: segmentWidth, height: 22)
                .offset(x: index * segmentWidth)
            HStack(spacing: 0) {
                ForEach(modes) { mode in
                    Text(mode.title)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(engine.mode == mode ? .white : .white.opacity(0.55))
                        .frame(width: segmentWidth, height: 22)
                        .contentShape(Capsule())
                        .onTapGesture {
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                                engine.mode = mode
                            }
                        }
                }
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: engine.mode)
    }
}

/// Comparsa con dissolvenza e un piccolo scorrimento dal basso (guidata dallo stato della vista).
private struct SlideInOnAppear: ViewModifier {
    @State private var isVisible = false

    func body(content: Content) -> some View {
        content
            .opacity(isVisible ? 1 : 0)
            .offset(y: isVisible ? 0 : 6)
            .onAppear {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) { isVisible = true }
            }
    }
}

private struct TimerControls: View {
    let engine: TimerEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if engine.isRinging {
                // Timer scaduto: si ferma la suoneria da qui, dal notch o dalla bolla.
                Button { engine.stopRinging() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                        Text("Ferma suoneria").font(.system(size: 11, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(Color(red: 1, green: 0.27, blue: 0.23))
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(Capsule().fill(Color(red: 1, green: 0.27, blue: 0.23).opacity(0.24)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            if !engine.isCountdownActive {
                HStack(spacing: 5) {
                    ForEach(engine.timerPresets, id: \.self) { minutes in
                        PillButton(title: "\(Int(minutes))′", highlighted: engine.draftDuration == minutes * 60) {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                                engine.draftDuration = minutes * 60
                            }
                        }
                    }
                }
            } else {
                HStack(spacing: 5) {
                    PillButton(title: "−1′", highlighted: false) { engine.adjust(minutes: -1) }
                    PillButton(title: "+1′", highlighted: false) { engine.adjust(minutes: 1) }
                    PillButton(title: "+5′", highlighted: false) { engine.adjust(minutes: 5) }
                }
            }
            HStack(spacing: 8) {
                PrimaryButton(engine: engine)
                if engine.isCountdownActive {
                    IconButton(symbol: "xmark") { engine.cancelCountdown() }
                }
            }
        }
    }
}

private struct StopwatchControls: View {
    let engine: TimerEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                PrimaryButton(engine: engine)
                IconButton(symbol: "flag.fill") { engine.lap() }
                    .disabled(!engine.isStopwatchRunning)
                IconButton(symbol: "arrow.counterclockwise") { engine.resetStopwatch() }
                    .disabled(!engine.hasStopwatchTime)
            }
            ForEach(Array(engine.laps.prefix(3).enumerated()), id: \.offset) { index, lap in
                HStack {
                    Text("Giro \(engine.laps.count - index)")
                    Spacer()
                    Text(TimerEngine.format(lap)).monospacedDigit()
                }
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.6))
                .frame(width: 180)
            }
        }
    }
}

private struct PomodoroControls: View {
    let engine: TimerEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(0..<4, id: \.self) { index in
                    Circle()
                        .fill(index < engine.completedPomodoros % 4 ? Color.red : Color.white.opacity(0.18))
                        .frame(width: 8, height: 8)
                }
                Text("\(engine.completedPomodoros) sessioni")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
            }
            HStack(spacing: 8) {
                if engine.isPomodoroSession {
                    PrimaryButton(engine: engine)
                    IconButton(symbol: "forward.end.fill") { engine.skipPomodoroPhase() }
                    IconButton(symbol: "xmark") { engine.cancelCountdown() }
                } else {
                    // Sessioni rapide scelte nelle Impostazioni: un clic avvia lo studio con quella durata.
                    ForEach(engine.studyPresets, id: \.self) { minutes in
                        Button {
                            engine.startStudy(minutes: minutes)
                        } label: {
                            Label("\(Int(minutes))′", systemImage: "play.fill")
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(Color.red.opacity(0.85)))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("Inizia una sessione di studio da \(Int(minutes)) minuti")
                    }
                }
            }
        }
    }
}

/// Avvia / pausa / riprendi in base alla modalità corrente.
private struct PrimaryButton: View {
    let engine: TimerEngine

    var body: some View {
        let (symbol, action) = resolved
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.orange))
                .foregroundStyle(.black)
                .contentTransition(.symbolEffect(.replace))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }

    private var resolved: (String, () -> Void) {
        switch engine.mode {
        case .stopwatch:
            return (engine.isStopwatchRunning ? "pause.fill" : "play.fill", { engine.toggleStopwatch() })
        case .timer, .pomodoro:
            if engine.isCountdownRunning { return ("pause.fill", { engine.pauseCountdown() }) }
            if engine.isCountdownActive { return ("play.fill", { engine.resumeCountdown() }) }
            if engine.mode == .pomodoro { return ("play.fill", { engine.startPomodoro() }) }
            return ("play.fill", { engine.startCountdown() })
        }
    }
}

struct PillButton: View {
    let title: String
    let highlighted: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(highlighted ? Color.orange.opacity(0.35) : Color.white.opacity(0.1)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct IconButton: View {
    let symbol: String
    var help: String = ""
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color.white.opacity(0.12)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
