import AppKit
import SwiftUI

/// Gestisce la visibilità nel Dock: l'app è un agente (`LSUIElement`) e diventa "regolare" solo
/// mentre la finestra Impostazioni è aperta, così si porta in primo piano e compare nel Dock.
@MainActor
enum SettingsActivation {
    static func willOpen() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    static func didClose() {
        NSApp.setActivationPolicy(.accessory)
    }

    /// Fuori da una vista SwiftUI non c'è `openSettings`: si attiva la voce "Impostazioni…" (⌘,)
    /// che SwiftUI genera nel menu dell'app, presente quando l'app è `.regular`.
    static func openFromAppKit() {
        willOpen()
        DispatchQueue.main.async {
            guard let appMenu = NSApp.mainMenu?.items.first?.submenu,
                  let index = appMenu.items.firstIndex(where: { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command })
            else { return }
            appMenu.performActionForItem(at: index)
        }
    }
}

/// Menu della barra di stato (`MenuBarExtra` in stile menu).
struct StatusMenuContent: View {
    let services: AppServices

    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button(services.model.isExpanded ? "Comprimi isola" : "Espandi isola") {
            services.model.toggleExpansion()
        }

        Divider()

        Button("Impostazioni…") {
            SettingsActivation.willOpen()
            openSettings()
        }
        .keyboardShortcut(",", modifiers: .command)

        Button(services.permissions.isAccessibilityTrusted ? "Permessi…" : "Permessi… (Accessibilità richiesta)") {
            services.showPermissions()
        }

        Menu("Anteprima") {
            Button("HUD volume") {
                services.model.showHUD(kind: .volume, level: services.controls.volume, isMuted: services.controls.isMuted)
            }
            Button("HUD luminosità") {
                services.controls.refreshBrightness()
                services.model.showHUD(kind: .brightness, level: services.controls.brightness)
            }
            Button("Batteria: alimentatore collegato") {
                services.model.showHUD(kind: .battery(.pluggedIn), level: services.power.snapshot.level, duration: .milliseconds(3500))
            }
            Button("Batteria: Risparmio energetico") {
                services.model.showHUD(kind: .battery(.lowPowerModeOn), level: services.power.snapshot.level, duration: .milliseconds(3500))
            }
            Button("Batteria scarica") {
                services.model.showHUD(kind: .battery(.lowLevel), level: services.power.snapshot.level, duration: .milliseconds(3500))
            }
        }

        Divider()

        Button("Esci da NotchIsland") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
    }
}
