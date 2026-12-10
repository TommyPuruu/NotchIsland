import AppKit
import Foundation
import Observation
import SwiftUI

/// Timer, cronometro e Studio (sessioni a intervalli). Nessun `Timer` ricorrente: si memorizzano le date di fine/inizio,
/// il testo nell'isola si aggiorna da solo (`Text(timerInterval:)`) e il completamento è un unico
/// risveglio programmato.
@MainActor
@Observable
final class TimerEngine {
    static let activityID = "utility.timer"
    static let alertActivityID = "utility.timer.alert"
    /// Durate rapide in minuti; qualsiasi altra durata si imposta con le rotelle.
    static let presets: [Double] = [5, 15, 30, 45]
    /// Limite delle rotelle: fino a 599 minuti e 59 secondi.
    static let maximumDraftMinutes = 599

    enum Mode: String, CaseIterable, Identifiable {
        case timer
        case stopwatch
        case pomodoro

        var id: String { rawValue }

        var title: String {
            switch self {
            case .timer: "Timer"
            case .stopwatch: "Cronometro"
            case .pomodoro: "Studio"
            }
        }
    }

    enum PomodoroPhase: Equatable {
        case work
        case shortBreak
        case longBreak

        var title: String {
            switch self {
            case .work: "Studio"
            case .shortBreak: "Pausa"
            case .longBreak: "Pausa lunga"
            }
        }

        var symbol: String { self == .work ? "brain.head.profile" : "cup.and.saucer.fill" }
        var tint: Color { self == .work ? .red : .green }
    }

    var mode: Mode = .timer
    /// Durata impostata (preset o rotelle) prima di avviare il timer, in secondi.
    var draftDuration: TimeInterval = 5 * 60

    var draftMinutesPart: Int { Int(draftDuration) / 60 }
    var draftSecondsPart: Int { Int(draftDuration) % 60 }

    /// Rotelle del timer: imposta minuti e secondi (i secondi restano tra 0 e 59).
    func setDraft(minutes: Int, seconds: Int) {
        let m = min(max(minutes, 0), Self.maximumDraftMinutes)
        let s = min(max(seconds, 0), 59)
        draftDuration = TimeInterval(m * 60 + s)
    }

    // Countdown (timer e Pomodoro)
    private(set) var countdownEnd: Date?
    private(set) var pausedRemaining: TimeInterval?
    private(set) var countdownDuration: TimeInterval = 0
    private(set) var pomodoroPhase: PomodoroPhase = .work
    private(set) var completedPomodoros = 0
    private(set) var isPomodoroSession = false

    /// La suoneria del timer sta suonando (finché l'utente non la ferma).
    private(set) var isRinging = false

    // Cronometro
    private(set) var stopwatchStart: Date?
    private(set) var stopwatchAccumulated: TimeInterval = 0
    private(set) var laps: [TimeInterval] = []

    @ObservationIgnored private let model: NotchViewModel
    @ObservationIgnored private let preferences: NotchPreferences
    @ObservationIgnored private var completionTask: Task<Void, Never>?
    @ObservationIgnored private var alertTask: Task<Void, Never>?
    @ObservationIgnored private var ringtone: NSSound?
    @ObservationIgnored private var ringTimeoutTask: Task<Void, Never>?

    /// Suoneria del Timer di Apple ("Radiale"), con ripiego su "Radar" e su un suono di sistema.
    private static let ringtoneURLs = [
        "/System/Library/PrivateFrameworks/ToneLibrary.framework/Versions/A/Resources/Ringtones/Radial-EncoreInfinitum.m4r",
        "/System/Library/PrivateFrameworks/ToneLibrary.framework/Versions/A/Resources/Ringtones/Radar.m4r"
    ].map { URL(fileURLWithPath: $0) }

    init(model: NotchViewModel, preferences: NotchPreferences) {
        self.model = model
        self.preferences = preferences
    }

    // MARK: Stato derivato

    var isCountdownActive: Bool { countdownEnd != nil || pausedRemaining != nil }

    /// Durate rapide scelte nelle Impostazioni.
    var timerPresets: [Double] { preferences.timerPresets }
    var studyPresets: [Double] { preferences.studyPresets }

    /// Avvia una sessione di studio con la durata scelta (pulsante rapido).
    func startStudy(minutes: Double) {
        preferences.pomodoroWorkMinutes = minutes
        startPomodoro()
    }
    var isCountdownRunning: Bool { countdownEnd != nil }
    var isStopwatchRunning: Bool { stopwatchStart != nil }
    var hasStopwatchTime: Bool { isStopwatchRunning || stopwatchAccumulated > 0 }

    func remaining(at date: Date) -> TimeInterval {
        if let countdownEnd { return max(countdownEnd.timeIntervalSince(date), 0) }
        return pausedRemaining ?? draftDuration
    }

    func progress(at date: Date) -> Double {
        guard isCountdownActive, countdownDuration > 0 else { return min(draftDuration / 3600, 1) }
        return remaining(at: date) / countdownDuration
    }

    func stopwatchElapsed(at date: Date) -> TimeInterval {
        stopwatchAccumulated + (stopwatchStart.map { date.timeIntervalSince($0) } ?? 0)
    }

    // MARK: Timer

    func startCountdown(minutes: Double? = nil) {
        let duration = max(minutes.map { $0 * 60 } ?? draftDuration, 1)
        isPomodoroSession = mode == .pomodoro
        beginCountdown(duration: duration)
    }

    func pauseCountdown() {
        guard let countdownEnd else { return }
        pausedRemaining = max(countdownEnd.timeIntervalSinceNow, 0)
        self.countdownEnd = nil
        completionTask?.cancel()
        publish()
    }

    func resumeCountdown() {
        guard let pausedRemaining else { return }
        self.pausedRemaining = nil
        let end = Date.now.addingTimeInterval(pausedRemaining)
        countdownEnd = end
        scheduleCompletion(at: end)
        publish()
    }

    func cancelCountdown() {
        completionTask?.cancel()
        countdownEnd = nil
        pausedRemaining = nil
        countdownDuration = 0
        isPomodoroSession = false
        pomodoroPhase = .work
        publish()
    }

    /// Aggiunge (o toglie) minuti al timer in corso, o alla ghiera se fermo.
    func adjust(minutes delta: Double) {
        if let countdownEnd {
            let end = max(countdownEnd.addingTimeInterval(delta * 60), .now.addingTimeInterval(1))
            countdownDuration = max(countdownDuration + delta * 60, end.timeIntervalSinceNow)
            self.countdownEnd = end
            scheduleCompletion(at: end)
            publish()
        } else if let pausedRemaining {
            self.pausedRemaining = max(pausedRemaining + delta * 60, 1)
            countdownDuration = max(countdownDuration + delta * 60, self.pausedRemaining ?? 1)
            publish()
        } else {
            setDraft(minutes: draftMinutesPart + Int(delta), seconds: draftSecondsPart)
        }
    }

    /// Gestione della rotella dal modulo aperto: un minuto per scatto.
    func handleScroll(_ delta: CGFloat) -> Bool {
        guard mode != .stopwatch, delta != 0 else { return false }
        adjust(minutes: delta > 0 ? 1 : -1)
        return true
    }

    // MARK: Pomodoro

    func startPomodoro() {
        mode = .pomodoro
        completedPomodoros = 0
        pomodoroPhase = .work
        isPomodoroSession = true
        beginCountdown(duration: preferences.pomodoroWorkMinutes * 60)
    }

    func skipPomodoroPhase() {
        guard isPomodoroSession else { return }
        advancePomodoro(notify: false)
    }

    // MARK: Cronometro

    func toggleStopwatch() {
        if let stopwatchStart {
            stopwatchAccumulated += Date.now.timeIntervalSince(stopwatchStart)
            self.stopwatchStart = nil
        } else {
            stopwatchStart = .now
        }
        publish()
    }

    func lap() {
        guard isStopwatchRunning else { return }
        laps.insert(stopwatchElapsed(at: .now), at: 0)
        if laps.count > 20 { laps.removeLast() }
    }

    func resetStopwatch() {
        stopwatchStart = nil
        stopwatchAccumulated = 0
        laps.removeAll()
        publish()
    }

    // MARK: Interno

    private func beginCountdown(duration: TimeInterval) {
        stopRinging()
        pausedRemaining = nil
        countdownDuration = duration
        let end = Date.now.addingTimeInterval(duration)
        countdownEnd = end
        scheduleCompletion(at: end)
        publish()
    }

    private func scheduleCompletion(at end: Date) {
        completionTask?.cancel()
        completionTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(end.timeIntervalSinceNow, 0)))
            guard !Task.isCancelled, let self, self.countdownEnd == end else { return }
            self.countdownDidFinish()
        }
    }

    private func countdownDidFinish() {
        if isPomodoroSession {
            advancePomodoro(notify: true)
            return
        }
        // Se il timer era nella bolla, la suoneria resta nella bolla; se era nella pillola, resta lì.
        let wasInPill = model.currentActivity?.id == Self.activityID
        countdownEnd = nil
        pausedRemaining = nil
        countdownDuration = 0
        publish()
        startRinging(inPill: wasInPill)
    }

    // MARK: Suoneria

    /// Come il Timer del Mac: la suoneria continua finché non la si ferma (pulsante rosso nel
    /// notch, nella bolla o nel widget); per sicurezza si ferma comunque dopo 5 minuti.
    private func startRinging(inPill: Bool) {
        UserAlerts.shared.post(title: "Timer terminato", body: "Sono trascorsi \(Self.format(draftDuration)).", sound: false)
        isRinging = true
        if preferences.timerSoundEnabled {
            let sound = Self.ringtoneURLs.lazy.compactMap { NSSound(contentsOf: $0, byReference: true) }.first
                ?? NSSound(named: NSSound.Name("Glass"))
            sound?.loops = true
            sound?.play()
            ringtone = sound
        }
        model.setActivityAction(id: Self.alertActivityID) { [weak self] in self?.stopRinging() }
        model.upsert(LiveActivity(
            id: Self.alertActivityID,
            kind: .timer,
            symbol: "timer",
            tint: .orange,
            accessory: .stopButton,
            priority: 90
        ))
        if inPill {
            model.focusActivity(id: Self.alertActivityID)
        }
        ringTimeoutTask?.cancel()
        ringTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(300))
            guard !Task.isCancelled else { return }
            self?.stopRinging()
        }
    }

    func stopRinging() {
        ringTimeoutTask?.cancel()
        ringtone?.stop()
        ringtone = nil
        guard isRinging else { return }
        isRinging = false
        model.setActivityAction(id: Self.alertActivityID, nil)
        model.removeActivity(id: Self.alertActivityID)
    }

    private func advancePomodoro(notify: Bool) {
        let finished = pomodoroPhase
        if finished == .work {
            completedPomodoros += 1
            pomodoroPhase = completedPomodoros % 4 == 0 ? .longBreak : .shortBreak
        } else {
            pomodoroPhase = .work
        }
        let minutes: Double = switch pomodoroPhase {
        case .work: preferences.pomodoroWorkMinutes
        case .shortBreak: preferences.pomodoroBreakMinutes
        case .longBreak: preferences.pomodoroLongBreakMinutes
        }
        beginCountdown(duration: minutes * 60)
        if notify {
            alert(
                title: finished == .work ? "Sessione di studio completata" : "Pausa terminata",
                body: "Ora: \(pomodoroPhase.title) per \(Int(minutes)) min."
            )
        }
    }

    private func alert(title: String, body: String) {
        UserAlerts.shared.post(title: title, body: body, sound: preferences.timerSoundEnabled)
        model.upsert(LiveActivity(
            id: Self.alertActivityID,
            kind: .timer,
            symbol: "bell.fill",
            tint: .orange,
            accessory: .text(title),
            priority: 90
        ))
        alertTask?.cancel()
        alertTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.model.removeActivity(id: Self.alertActivityID)
        }
    }

    private func publish() {
        if let countdownEnd {
            model.upsert(LiveActivity(
                id: Self.activityID,
                kind: .timer,
                symbol: isPomodoroSession ? pomodoroPhase.symbol : "timer",
                tint: isPomodoroSession ? pomodoroPhase.tint : .orange,
                accessory: .countdown(until: countdownEnd),
                priority: 15,
                progressWindow: countdownEnd.addingTimeInterval(-countdownDuration)...countdownEnd
            ))
        } else if let pausedRemaining {
            model.upsert(LiveActivity(
                id: Self.activityID,
                kind: .timer,
                symbol: "pause.circle.fill",
                tint: .orange,
                accessory: .text(Self.format(pausedRemaining)),
                priority: 12
            ))
        } else if let stopwatchStart {
            model.upsert(LiveActivity(
                id: Self.activityID,
                kind: .timer,
                symbol: "stopwatch.fill",
                tint: .orange,
                accessory: .stopwatch(since: stopwatchStart.addingTimeInterval(-stopwatchAccumulated)),
                priority: 15
            ))
        } else {
            model.removeActivity(id: Self.activityID)
        }
    }

    static func format(_ interval: TimeInterval) -> String {
        let total = Int(interval.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%02d:%02d", minutes, seconds)
    }
}
