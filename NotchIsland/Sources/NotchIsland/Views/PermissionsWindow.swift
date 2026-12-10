import AppKit
import SwiftUI

/// Finestra guida ai permessi. È una normale finestra titolata: l'app (agent) si attiva solo
/// mentre è aperta, poi torna in background senza icona nel Dock.
@MainActor
final class PermissionsWindowController: NSObject, NSWindowDelegate {
    private let permissions: PermissionsCenter
    private var window: NSWindow?

    init(permissions: PermissionsCenter) {
        self.permissions = permissions
    }

    func show() {
        if window == nil {
            let hosting = NSHostingView(rootView: PermissionsView(permissions: permissions))
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 520, height: 470),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = "Permessi di NotchIsland"
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            window.delegate = self
            window.center()
            self.window = window
        }
        permissions.refreshAccessibility()
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        permissions.refreshAccessibility()
    }
}

private struct PermissionsView: View {
    let permissions: PermissionsCenter

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Configura i permessi")
                    .font(.title2.weight(.semibold))
                Text("NotchIsland funziona interamente in locale. Ogni permesso abilita una funzione precisa e puoi revocarlo in qualsiasi momento da Impostazioni di Sistema › Privacy e sicurezza.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            PermissionRow(
                symbol: "accessibility",
                title: "Accessibilità",
                detail: "Necessaria per intercettare i tasti volume, luminosità e retroilluminazione e sostituire l'OSD di sistema.",
                state: permissions.isAccessibilityTrusted ? .granted : .required
            ) {
                if permissions.isAccessibilityTrusted {
                    permissions.openAccessibilitySettings()
                } else {
                    permissions.requestAccessibility()
                    permissions.openAccessibilitySettings()
                }
            }

            PermissionRow(
                symbol: "applescript",
                title: "Automazione",
                detail: automationDetail,
                state: automationState
            ) {
                Task {
                    for target in PermissionsCenter.automationTargets {
                        await permissions.checkAutomation(for: target.bundleID, askIfNeeded: true)
                    }
                }
            }

            PermissionRow(
                symbol: "headphones",
                title: "Bluetooth",
                detail: "Per mostrare la batteria di AirPods e accessori quando si collegano.",
                state: BluetoothBatteryMonitor.isAuthorized ? .granted : .optional
            ) {
                if BluetoothBatteryMonitor.isAuthorized {
                    permissions.openBluetoothSettings()
                } else {
                    permissions.onRequestBluetooth?()
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 26)
        .padding(.top, 36)
        .padding(.bottom, 22)
        .frame(width: 520, height: 470)
        .task {
            for target in PermissionsCenter.automationTargets {
                await permissions.checkAutomation(for: target.bundleID, askIfNeeded: false)
            }
        }
    }

    private var automationDetail: String {
        let parts = PermissionsCenter.automationTargets.compactMap { target -> String? in
            switch permissions.automation[target.bundleID] {
            case .granted: "\(target.name) ✓"
            case .denied: "\(target.name) ✕"
            case .notDetermined: "\(target.name) da confermare"
            case .appNotRunning, .none: nil
            }
        }
        let base = "Per leggere e controllare Spotify, Musica e i video nei browser."
        return parts.isEmpty ? base + " Apri le app per verificarne lo stato." : base + " " + parts.joined(separator: " · ")
    }

    private var automationState: PermissionRow.State {
        let values = permissions.automation.values
        if values.contains(.denied) { return .required }
        if values.contains(.granted) { return .granted }
        return .optional
    }
}

private struct PermissionRow: View {
    enum State {
        case granted
        case required
        case optional
    }

    let symbol: String
    let title: String
    let detail: String
    let state: State
    let action: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.tint)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.tint.opacity(0.12)))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title).font(.headline)
                    badge
                }
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Button(state == .granted ? "Apri" : "Concedi", action: action)
                .controlSize(.regular)
        }
    }

    @ViewBuilder
    private var badge: some View {
        switch state {
        case .granted:
            Label("Concesso", systemImage: "checkmark.circle.fill")
                .labelStyle(.iconOnly)
                .foregroundStyle(.green)
        case .required:
            Text("Richiesto")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color.orange.opacity(0.2)))
                .foregroundStyle(.orange)
        case .optional:
            Text("Facoltativo")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
    }
}
