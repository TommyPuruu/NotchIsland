#if DEBUG
import AppKit
import SwiftUI

/// Solo build Debug: comandi di test inviati con una notifica distribuita, per riprodurre le
/// transizioni dell'isola da terminale e registrarle fotogramma per fotogramma.
/// `object` è il comando: expand, collapse, hud-volume, hud-brightness, battery, swipe-up,
/// swipe-down, swipe-left, swipe-right, timer, timer-stop, info.
@MainActor
final class DebugCommands {
    static let notification = Notification.Name("app.notchisland.debug")

    private let services: AppServices
    private var token: NSObjectProtocol?

    init(services: AppServices) {
        self.services = services
    }

    func start() {
        token = DistributedNotificationCenter.default().addObserver(forName: Self.notification, object: nil, queue: .main) { [weak self] notification in
            let command = notification.object as? String ?? ""
            MainActor.assumeIsolated { self?.run(command) }
        }
    }

    private func run(_ command: String) {
        let model = services.model
        switch command {
        case "expand": model.expand()
        case "collapse": model.collapse()
        case "hud-volume": model.showHUD(kind: .volume, level: services.controls.volume)
        case "hud-brightness": model.showHUD(kind: .brightness, level: 0.6)
        case "limit-up": model.showHUD(kind: .volume, level: 1, pushedLimit: .upper)
        case "limit-down": model.showHUD(kind: .volume, level: 0, pushedLimit: .lower)
        case "bright-limit": model.showHUD(kind: .brightness, level: 1, pushedLimit: .upper)
        case "battery": model.showHUD(kind: .battery(.pluggedIn), level: services.power.snapshot.level, duration: .seconds(3))
        case "swipe-up": model.handle(.swipe(.up))
        case "swipe-down": model.handle(.swipe(.down))
        case "swipe-left": model.handle(.swipe(.left))
        case "swipe-right": model.handle(.swipe(.right))
        case "timer": services.timer.startCountdown(minutes: 5)
        case "timer-stop": services.timer.cancelCountdown()
        case "timer-long": services.timer.startCountdown(minutes: 330)
        case let command where command.hasPrefix("timer-mode-"):
            if let mode = TimerEngine.Mode(rawValue: String(command.dropFirst("timer-mode-".count))) {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { services.timer.mode = mode }
            }
        case "timer-short": services.timer.startCountdown(minutes: 3.0 / 60)
        case "timer-ring-stop": services.timer.stopRinging()
        case let command where command.hasPrefix("module-"): model.selectModule(id: String(command.dropFirst("module-".count)))
        case "info": model.setCompactInfoVisible(true)
        case "fake-activity":
            model.upsert(LiveActivity(id: "debug.fake", kind: .custom, symbol: "cloud.rain.fill", tint: .cyan, accessory: .text("15:30"), priority: 14))
        case "fake-remove": model.removeActivity(id: "debug.fake")
        case "menuquiet-off": model.setMenuBarQuiet(false)
        case "dismiss-fake": model.dismissActivity(id: "debug.fake")
        case "lock-misplace": services.settingsDependencies.previewLockScreen(); services.debugMisplaceLockIsland()
        case "settings": SettingsActivation.openFromAppKit()
        case "lock-preview": services.settingsDependencies.previewLockScreen()
        case let command where command.hasPrefix("settings-"):
            NotificationCenter.default.post(name: SettingsDebug.selectSection, object: String(command.dropFirst("settings-".count)))
        case let command where command.hasPrefix("tabs-"):
            if let position = TabIndicatorPosition(rawValue: String(command.dropFirst("tabs-".count))) {
                services.preferences.tabIndicatorPosition = position
            }
        case "ax":
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("notchisland-debug.txt")
            let state = "trusted=\(AXIsProcessTrusted()) phase=\(model.presentation.phase) quiet=\(model.isFullscreenQuiet) menuQuiet=\(model.isMenuBarQuiet) held=\(model.isRevealHeld) near=\(model.isPointerNearIsland?() ?? false) mouse=\(NSEvent.mouseLocation) expanded=\(model.isExpanded) shown=\(model.displayedActivities.map(\.id)) statsSamples=\(services.stats.sampleCount) stats=\(String(describing: services.stats.stats))\n"
            try? state.write(to: url, atomically: true, encoding: .utf8)
        case "dump":
            NSLog("[NotchIsland] attività: %@ | mostrate: %@ | bolla: %@ | brano: %@",
                  model.activities.map(\.id).joined(separator: ","),
                  model.displayedActivities.map(\.id).joined(separator: ","),
                  model.bubbleActivity?.id ?? "-",
                  services.nowPlaying.snapshot.map { "\($0.source.name): \($0.title) playing=\($0.isPlaying)" } ?? "nessuno")
        default: break
        }
    }
}
#endif
