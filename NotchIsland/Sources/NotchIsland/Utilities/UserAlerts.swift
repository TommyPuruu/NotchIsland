import AppKit
import UserNotifications

/// Notifiche locali per timer completati e conversioni terminate.
/// Il permesso viene chiesto alla prima notifica, non all'avvio.
@MainActor
final class UserAlerts {
    static let shared = UserAlerts()

    private var authorizationRequested = false

    /// `UNUserNotificationCenter` richiede un bundle: eseguito come binario nudo (`swift run`) l'app
    /// userebbe solo il suono.
    private var canUseNotificationCenter: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    func post(title: String, body: String, sound: Bool) {
        if sound {
            NSSound(named: NSSound.Name("Glass"))?.play()
        }
        guard canUseNotificationCenter else { return }
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = nil
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        let needsAuthorization = !authorizationRequested
        authorizationRequested = true
        Task {
            if needsAuthorization {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
            try? await center.add(request)
        }
    }
}
