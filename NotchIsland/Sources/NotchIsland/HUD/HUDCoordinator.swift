import AppKit
import Observation
import SwiftUI

/// Collega le sorgenti hardware all'isola: tasti → controller → HUD, listener di sistema → HUD,
/// privacy microfono/fotocamera → Live Activities persistenti.
@MainActor
final class HUDCoordinator {
    private let model: NotchViewModel
    private let preferences: NotchPreferences
    private let permissions: PermissionsCenter
    private let audio: AudioOutputController
    private let microphone: MicrophoneActivityMonitor
    private let camera: CameraActivityMonitor
    private let bluetooth: BluetoothBatteryMonitor
    private let display: DisplayBrightnessController
    private let keyboard: KeyboardBacklightController
    private let interceptor: MediaKeyInterceptor

    private var isRunning = false

    init(
        model: NotchViewModel,
        preferences: NotchPreferences,
        permissions: PermissionsCenter,
        audio: AudioOutputController,
        microphone: MicrophoneActivityMonitor,
        camera: CameraActivityMonitor,
        bluetooth: BluetoothBatteryMonitor,
        display: DisplayBrightnessController = DisplayBrightnessController(),
        keyboard: KeyboardBacklightController = KeyboardBacklightController(),
        interceptor: MediaKeyInterceptor = MediaKeyInterceptor()
    ) {
        self.model = model
        self.preferences = preferences
        self.permissions = permissions
        self.audio = audio
        self.microphone = microphone
        self.camera = camera
        self.bluetooth = bluetooth
        self.display = display
        self.keyboard = keyboard
        self.interceptor = interceptor
    }

    var isInterceptingKeys: Bool { interceptor.isRunning }

    func start() {
        guard !isRunning else { return }
        isRunning = true

        audio.onChange = { [weak self] state in
            guard let self, self.preferences.hudVolumeEnabled else { return }
            self.model.showHUD(kind: .volume, level: Double(state.volume), isMuted: state.isMuted)
        }
        microphone.onChange = { [weak self] inUse in
            self?.privacyDidChange(kind: .microphone, inUse: inUse)
        }
        camera.onChange = { [weak self] inUse in
            self?.privacyDidChange(kind: .camera, inUse: inUse)
        }
        bluetooth.onBatteryReport = { [weak self] name, level in
            guard let self, self.preferences.hudBluetoothEnabled else { return }
            self.model.showHUD(
                kind: .bluetoothBattery(deviceName: name),
                level: level,
                duration: .milliseconds(Int(self.preferences.bluetoothAlertDuration * 1000))
            )
        }
        interceptor.handler = { [weak self] press in
            self?.handle(press) ?? false
        }
        interceptor.releaseHandler = { [weak self] _ in
            self?.model.releaseLimit()
        }
        model.scrollAdjustmentHandler = { [weak self] delta in
            self?.scrollVolume(delta)
        }
        permissions.onRequestBluetooth = { [weak self] in
            self?.bluetooth.requestAuthorization()
        }
        display.onChange = { [weak self] level in
            self?.brightnessDidChange(level)
        }
        lastObservedBrightness = display.level()
        display.startObservingChanges()
        startCapsLockMonitor()

        audio.start()
        microphone.start()
        camera.start()
        bluetooth.start()
        permissions.start()

        syncPrivacyActivities()
        updateInterceptor()
        observePermissions()
    }

    func stop() {
        isRunning = false
        interceptor.stop()
        audio.stop()
        microphone.stop()
        camera.stop()
        bluetooth.stop()
        permissions.stop()
        display.stopObservingChanges()
        display.onChange = nil
        for monitor in capsLockMonitors { NSEvent.removeMonitor(monitor) }
        capsLockMonitors.removeAll()
        model.scrollAdjustmentHandler = nil
    }

    // MARK: Blocco maiuscole

    private var capsLockMonitors: [Any] = []
    private var isCapsLockOn = NSEvent.modifierFlags.contains(.capsLock)

    /// Solo eventi dei tasti modificatori (nessun polling): globale per le altre app, locale per
    /// quando NotchIsland è in primo piano (es. finestra Impostazioni).
    private func startCapsLockMonitor() {
        guard capsLockMonitors.isEmpty else { return }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
            let on = event.modifierFlags.contains(.capsLock)
            MainActor.assumeIsolated { self?.capsLockChanged(on) }
        }) {
            capsLockMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
            let on = event.modifierFlags.contains(.capsLock)
            MainActor.assumeIsolated { self?.capsLockChanged(on) }
            return event
        }) {
            capsLockMonitors.append(local)
        }
    }

    private func capsLockChanged(_ on: Bool) {
        guard on != isCapsLockOn else { return }
        isCapsLockOn = on
        model.showHUD(kind: .capsLock, level: 1, isActive: on)
    }

    /// Ultimo cambio di luminosità fatto dall'app (tasto intercettato o barra trascinata): la
    /// notifica di sistema che ne segue non deve mostrare l'HUD una seconda volta.
    private var lastOwnBrightnessChange = Date.distantPast
    private var lastObservedBrightness: Float?

    /// Inizio della finestra in cui si sommano le variazioni (livello e istante).
    private var brightnessAnchor: (date: Date, level: Float)?
    /// Vero dopo il primo tasto luminosità intercettato: da lì in poi i tasti bastano a sapere
    /// quando l'utente cambia la luminosità, e i cambi notificati senza tasto sono automatici.
    private var receivesBrightnessKeys = false

    /// Cambio di luminosità notificato dal sistema: l'HUD compare solo per i cambi fatti
    /// dall'utente, mai per la luminosità automatica.
    /// - Se i tasti arrivano all'app, l'HUD lo mostra già il tasto: le notifiche servono solo ad
    ///   aggiornare un HUD già visibile (es. Centro di Controllo mentre è aperto).
    /// - Altrimenti si riconosce il passo del tasto (1/16) compiuto in meno di 0,35 s: alzando,
    ///   macOS ci arriva a piccoli passi, quindi si sommano; la luminosità automatica è più lenta.
    private func brightnessDidChange(_ level: Float) {
        let previous = lastObservedBrightness ?? level
        lastObservedBrightness = level
        let now = Date.now
        if brightnessAnchor == nil || now.timeIntervalSince(brightnessAnchor!.date) > 0.35 {
            brightnessAnchor = (now, previous)
        }
        guard preferences.hudBrightnessEnabled,
              now.timeIntervalSince(lastOwnBrightnessChange) > 0.6
        else { return }
        if model.hud?.kind == .brightness {
            guard abs(level - previous) > 0.001 else { return }
        } else {
            guard !receivesBrightnessKeys,
                  abs(level - (brightnessAnchor?.level ?? previous)) >= 0.055
            else { return }
            // Il passo è stato riconosciuto: la finestra riparte, un secondo passo va misurato da qui.
            brightnessAnchor = (now, level)
        }
        model.showHUD(kind: .brightness, level: Double(level))
    }

    // MARK: Tasti

    private func handle(_ press: MediaKeyPress) -> Bool {
        let step: Float = press.isFineStep ? 1 / 64 : 1 / 16
        switch press.key {
        case .volumeUp, .volumeDown:
            guard preferences.hudVolumeEnabled, audio.supportsVolume else { return false }
            let result = audio.adjust(by: press.key == .volumeUp ? step : -step)
            // Se il valore è cambiato il listener CoreAudio mostra l'HUD; al limite lo mostriamo
            // qui, con l'isola che si allunga verso il lato spinto (effetto elastico).
            if !result.changed {
                model.showHUD(
                    kind: .volume,
                    level: Double(result.state.volume),
                    isMuted: result.state.isMuted,
                    pushedLimit: press.key == .volumeUp ? .upper : .lower
                )
            }
            return true
        case .mute:
            guard preferences.hudVolumeEnabled, audio.supportsVolume else { return false }
            audio.toggleMute()
            return true
        case .brightnessUp, .brightnessDown:
            guard preferences.hudBrightnessEnabled,
                  let result = display.adjust(by: press.key == .brightnessUp ? step : -step)
            else { return false }
            receivesBrightnessKeys = true
            lastOwnBrightnessChange = .now
            lastObservedBrightness = result.level
            model.showHUD(
                kind: .brightness,
                level: Double(result.level),
                pushedLimit: result.changed ? nil : (press.key == .brightnessUp ? .upper : .lower)
            )
            return true
        case .illuminationUp, .illuminationDown:
            guard preferences.hudKeyboardEnabled,
                  let result = keyboard.adjust(by: press.key == .illuminationUp ? step : -step)
            else { return false }
            model.showHUD(kind: .keyboardBacklight, level: Double(result.level))
            return true
        case .illuminationToggle:
            guard preferences.hudKeyboardEnabled, let level = keyboard.toggle() else { return false }
            model.showHUD(kind: .keyboardBacklight, level: Double(level))
            return true
        }
    }

    /// Rotella sull'isola compatta: un passo di volume per scatto.
    private func scrollVolume(_ delta: CGFloat) {
        guard preferences.scrollAdjustsVolume, audio.supportsVolume, delta != 0 else {
            model.cycleActivity(forward: delta < 0)
            return
        }
        let result = audio.adjust(by: delta > 0 ? 1 / 16 : -1 / 16)
        if !result.changed {
            model.showHUD(
                kind: .volume,
                level: Double(result.state.volume),
                isMuted: result.state.isMuted,
                pushedLimit: delta > 0 ? .upper : .lower
            )
            // La rotella non ha un "rilascio": l'isola torna a posto poco dopo l'ultimo scatto.
            model.releaseLimit(after: .milliseconds(250))
        }
    }

    // MARK: Permessi

    private func observePermissions() {
        guard isRunning else { return }
        withObservationTracking {
            _ = permissions.isAccessibilityTrusted
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.updateInterceptor()
                self?.observePermissions()
            }
        }
    }

    private func updateInterceptor() {
        if permissions.isAccessibilityTrusted {
            interceptor.start()
        } else {
            interceptor.stop()
        }
    }

    // MARK: Privacy

    private enum PrivacyKind {
        case microphone
        case camera

        var activityID: String { self == .microphone ? "privacy.microphone" : "privacy.camera" }
    }

    private func privacyDidChange(kind: PrivacyKind, inUse: Bool) {
        guard preferences.hudPrivacyEnabled else { return }
        syncPrivacyActivities()
        switch kind {
        case .microphone: model.showHUD(kind: .microphone, level: 1, isActive: inUse)
        case .camera: model.showHUD(kind: .camera, level: 1, isActive: inUse)
        }
    }

    private func syncPrivacyActivities() {
        let enabled = preferences.hudPrivacyEnabled
        sync(.microphone, active: enabled && microphone.isInUse, symbol: "mic.fill", tint: .orange)
        sync(.camera, active: enabled && camera.isInUse, symbol: "video.fill", tint: .green)
    }

    private func sync(_ kind: PrivacyKind, active: Bool, symbol: String, tint: Color) {
        if active {
            model.upsert(LiveActivity(
                id: kind.activityID,
                kind: .custom,
                symbol: symbol,
                tint: tint,
                accessory: .symbol("circle.fill"),
                priority: 50
            ))
        } else {
            model.removeActivity(id: kind.activityID)
        }
    }
}
