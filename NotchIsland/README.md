# NotchIsland

Dynamic Island nativa per macOS: si fonde con il notch del MacBook Air M5 e diventa una pillola
flottante sui display senza notch. Swift 6, SwiftUI + AppKit, event-driven, zero rendering a riposo.

## Compilare ed eseguire

```bash
Scripts/build-app.sh release
open build/NotchIsland.app
```

Serve Xcode (anche su un disco esterno): le viste usano le macro SwiftUI (`@State`, `@Environment`),
che i soli Command Line Tools non includono. Lo script trova Xcode da solo con Spotlight.
Nota: ogni build firmata ad-hoc ha un hash diverso e macOS revoca l'Accessibilità; firmando con
un'identità stabile (`SIGN_IDENTITY`) il permesso resta valido tra una build e l'altra.

Per la distribuzione: `SIGN_IDENTITY="Developer ID Application: …" Scripts/build-app.sh` (usa
`Resources/NotchIsland.entitlements`, che richiede un provisioning profile per WeatherKit e iCloud).

## Progetto Xcode completo (con widget)

SwiftPM non costruisce estensioni WidgetKit. Per app + widget firmati con il tuo Team ID:

```bash
brew install xcodegen
```

```bash
xcodegen generate && open NotchIsland.xcodeproj
```

Imposta `DEVELOPMENT_TEAM` in `project.yml` (o in Xcode) per abilitare WeatherKit, iCloud e App Group.

## Albero del progetto (✅ = scritto e compilato)

```
NotchIsland/
├── Package.swift                                  ✅ Swift 6, macOS 15+
├── Scripts/build-app.sh                           ✅ build → .app → codesign (hardened runtime)
├── Resources/
│   ├── Info.plist                                 ✅ LSUIElement + tutte le usage description
│   ├── NotchIsland.entitlements                   ✅ distribuzione (Developer ID, non sandboxed)
│   └── NotchIsland.dev.entitlements               ✅ sviluppo (firma ad-hoc)
└── Sources/NotchIsland/
    ├── App/
    │   ├── NotchIslandApp.swift                   ✅ entry point, AppDelegate (.accessory)
    │   └── StatusMenuController.swift             ✅ menu barra di stato + anteprima stati
    ├── Core/
    │   ├── NotchViewModel.swift                   ✅ macchina a stati, HUD, Live Activities, moduli
    │   ├── NotchPreferences.swift                 ✅ preferenze (UserDefaults)
    │   ├── SystemActivityMonitor.swift            ✅ Low Power, schermi in stop, lock, Riduci movimento
    │   ├── PowerSourceMonitor.swift               ✅ batteria via notifiche IOKit
    │   ├── PermissionsCenter.swift                ✅ Accessibilità, Automazione, Bluetooth (F2)
    │   └── ICloudSettingsSync.swift               ✅ NSUbiquitousKeyValueStore (F4)
    ├── Geometry/NotchGeometryEngine.swift         ✅ misura notch, profili M5, pillola, layout
    ├── Window/NotchPanelController.swift          ✅ NSPanel, livelli, hit-test, hover, gesture
    ├── Visual/NotchVisualEffects.swift            ✅ squircle, blur progressivo, contorno, molle
    ├── Views/NotchContainerView.swift             ✅ Idle / Compact / HUD / Duo / Expanded
    ├── Views/PermissionsWindow.swift              ✅ finestra guida permessi (F2)
    ├── Modules/SystemModules.swift                ✅ Orologio, Batteria
    ├── HUD/                                       ✅ Fase 2
    │   ├── MediaKeyInterceptor.swift              ✅ CGEventTap NX_SYSDEFINED, soppressione OSD
    │   ├── CoreAudioSupport.swift                 ✅ volume/mute + microfono in uso (listener)
    │   ├── BrightnessControllers.swift            ✅ DisplayServices + KeyboardBrightnessClient
    │   ├── PrivacyAndBluetoothMonitors.swift      ✅ fotocamera (CoreMediaIO), batteria Bluetooth
    │   └── HUDCoordinator.swift                   ✅ tasti → HUD, privacy → Live Activities
    ├── NowPlaying/                                ✅ Fase 2
    │   ├── NowPlayingModels.swift                 ✅ snapshot, badge qualità, comandi
    │   ├── MediaRemoteProvider.swift              ✅ sorgente universale (se il sistema la consente)
    │   ├── ScriptablePlayerProviders.swift        ✅ Musica, Spotify, velocità nei browser
    │   ├── NowPlayingEngine.swift                 ✅ arbitraggio, colore copertina, Live Activity
    │   ├── AudioWaveformMonitor.swift             ✅ Core Audio process tap, attivazione on-demand
    │   ├── LiveWaveformView.swift                 ✅ barre a 30/60 fps, 0 fps in pausa
    │   └── NowPlayingModule.swift                 ✅ player espanso / Duo, scrubbing, AirPlay
    ├── Utilities/                                 ✅ Fase 3
    │   ├── TimerEngine.swift / TimerModule.swift  ✅ timer (ghiera + rotella), cronometro, Pomodoro
    │   ├── FileTrayStore.swift / FileTrayModule.swift ✅ dropzone, zip, condividi, AirDrop, drag out
    │   ├── FormatConverter.swift                  ✅ ImageIO / PDFKit / AVFoundation
    │   ├── LocalPlayer.swift / PlayerModule.swift ✅ AVPlayer file locali e stream, Centro di Controllo
    │   └── UserAlerts.swift                       ✅ notifiche locali + suono
    ├── Productivity/                              ✅ Fase 4
    │   ├── LocationProvider.swift                 ✅ posizione ±1 km, solo cambi significativi
    │   ├── WeatherEngine.swift                    ✅ WeatherKit + fallback Open-Meteo, pioggia imminente
    │   ├── CalendarEngine.swift                   ✅ EventKit, promemoria, link Zoom/Meet/Teams/Webex
    │   ├── TimeToLeaveEngine.swift                ✅ MapKit ETA con traffico, avviso di partenza
    │   ├── FocusMonitor.swift                     ✅ modalità Full Immersion (DispatchSource sui file)
    │   └── ProductivityModules.swift              ✅ moduli Calendario e Meteo
    ├── LockScreen/LockScreenOverlayController.swift ✅ overlay Lock Screen + dati per WidgetKit
    ├── Shared/WidgetSnapshot.swift                ✅ dati condivisi app ↔ widget (App Group)
    └── Settings/SettingsWindow.swift              ✅ Impostazioni, 7 sezioni
Widgets/NotchIslandWidgets/                        ✅ estensione WidgetKit (target Xcode, vedi project.yml)
project.yml                                        ✅ progetto Xcode app + widget per XcodeGen
```
