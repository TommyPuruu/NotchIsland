import Foundation

/// Replica le preferenze `notch.*` su `NSUbiquitousKeyValueStore`.
/// Richiede l'entitlement `com.apple.developer.ubiquity-kvstore-identifier` (firma con Team ID):
/// con la firma ad-hoc lo store non sincronizza e la classe resta inerte senza errori.
@MainActor
final class ICloudSettingsSync {
    private let preferences: NotchPreferences
    private let defaults: UserDefaults
    private let store = NSUbiquitousKeyValueStore.default
    private var tokens: [NSObjectProtocol] = []
    private var isApplyingRemote = false
    private var pushTask: Task<Void, Never>?
    private var lastPushed: [String: String] = [:]

    init(preferences: NotchPreferences, defaults: UserDefaults = .standard) {
        self.preferences = preferences
        self.defaults = defaults
    }

    func start() {
        guard tokens.isEmpty else { return }
        tokens.append(NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: store,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.pullRemote() }
        })
        tokens.append(NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: defaults,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedulePush() }
        })
        guard preferences.iCloudSyncEnabled else { return }
        store.synchronize()
        if store.dictionaryRepresentation.keys.contains(where: { $0.hasPrefix(NotchPreferences.keyPrefix) }) {
            pullRemote()
        } else {
            push()
        }
    }

    func stop() {
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens.removeAll()
        pushTask?.cancel()
    }

    /// Le modifiche locali vengono raggruppate: trascinare uno slider produce un solo invio.
    private func schedulePush() {
        guard preferences.iCloudSyncEnabled, !isApplyingRemote else { return }
        pushTask?.cancel()
        pushTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.push()
        }
    }

    private func push() {
        let values = preferences.exportableValues()
        var changed = false
        for (key, value) in values {
            let fingerprint = "\(value)"
            guard lastPushed[key] != fingerprint else { continue }
            lastPushed[key] = fingerprint
            store.set(value, forKey: key)
            changed = true
        }
        if changed {
            store.synchronize()
        }
    }

    private func pullRemote() {
        guard preferences.iCloudSyncEnabled else { return }
        let remote = store.dictionaryRepresentation.filter { $0.key.hasPrefix(NotchPreferences.keyPrefix) }
        guard !remote.isEmpty else { return }
        isApplyingRemote = true
        preferences.apply(remote)
        for (key, value) in remote {
            lastPushed[key] = "\(value)"
        }
        // La notifica UserDefaults generata da apply() arriva in modo sincrono: ora si può ripristinare.
        isApplyingRemote = false
    }
}
