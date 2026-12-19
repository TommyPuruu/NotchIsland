# NotchIsland

<p align="center">
  <img src="Docs/icon-default.png" width="180" alt="Icona di NotchIsland, aspetto chiaro">
  <img src="Docs/icon-dark.png" width="180" alt="Icona di NotchIsland, aspetto scuro">
</p>

<p align="center">
  <a href="https://github.com/TommyPuruu/NotchIsland/releases/latest/download/NotchIsland.dmg"><b>Scarica NotchIsland per macOS (DMG)</b></a><br>
  macOS 15 o successivo · Apple Silicon
</p>

**NotchIsland** è un'app nativa che porta la Dynamic Island sul Mac. A riposo l'isola si confonde con il notch; quando serve si allarga per mostrare musica, timer e avvisi, e con un clic si apre in un pannello di widget: player per Spotify e Musica, timer e cronometro, file in sospeso, appunti, calendario, meteo e prestazioni del Mac. Sostituisce anche gli indicatori di volume e luminosità di macOS. Sui display senza notch diventa una pillola flottante.

Scritta interamente in **Swift 6** con **SwiftUI** e **AppKit**, è pensata per consumare il meno possibile: lavora solo quando c'è qualcosa da mostrare. Niente account, pubblicità o telemetria.

<p align="center">
  <img src="Docs/island.png" width="800" alt="L'isola compatta con un brano in riproduzione e la bolla del timer">
</p>

| Musica | Timer |
| :---: | :---: |
| <img src="Docs/music.png" width="440" alt="Player con copertina, avanzamento e controlli"> | <img src="Docs/timer.png" width="440" alt="Timer con conto alla rovescia"> |
| **Meteo** | **Prestazioni** |
| <img src="Docs/weather.png" width="440" alt="Meteo con le prossime ore"> | <img src="Docs/stats.png" width="440" alt="CPU, GPU, RAM, disco, rete e temperatura"> |

<p align="center"><sub>Immagini con dati di esempio.</sub></p>

---

## Indice

- [Funzionalità](#funzionalità)
- [Requisiti](#requisiti)
- [Installazione](#installazione)
- [Compilare dal codice](#compilare-dal-codice)
- [Permessi richiesti](#permessi-richiesti)
- [Privacy e sicurezza](#privacy-e-sicurezza)
- [Consumi ed efficienza](#consumi-ed-efficienza)
- [Struttura del progetto](#struttura-del-progetto)
- [Limitazioni note](#limitazioni-note)
- [Licenza](#licenza)

---

## Funzionalità

### L'isola

- **Tre stati**: a riposo (grande quanto il notch), compatta (con le "ali" ai lati per musica,
  timer e avvisi) e aperta (pannello con un widget alla volta).
- **Bolle**: oltre alla pillola, fino a tre bolle accanto con altre attività (es. il timer
  mentre suona la musica). Un clic scambia bolla e pillola; trascinata nel notch, la bolla si chiude.
- **Animazioni morbide**: forma che si trasforma con continuità dal notch alla pillola, dissolvenze
  incrociate tra gli stati, leggero ingrandimento e feedback aptico al passaggio del cursore.
- **Rispetto del sistema**: non copre i menu delle app che arrivano fino al notch, a tutto
  schermo può restare grande quanto il notch, ombra discreta attorno all'isola aperta.
- **Display esterni**: sui monitor senza notch l'isola è una pillola flottante.
- **Calibrazione**: larghezza e altezza regolabili per far combaciare l'isola con il notch.

### HUD di sistema

- **Volume e luminosità** al posto degli indicatori di macOS, con barra trascinabile e numero
  facoltativo. Premendo ancora al minimo o al massimo, l'isola si allunga di lato (effetto elastico).
- **Retroilluminazione della tastiera**, **Blocco maiuscole** (indicatore blu).
- **Batteria**: avvisi brevi con batteria verde in carica, gialla con il Risparmio energetico,
  bianca staccando l'alimentatore, rossa quando è scarica.
- **AirPods e accessori Bluetooth**: livello di batteria alla connessione.
- **Privacy**: indicatore quando microfono o fotocamera sono in uso.

### Musica

- **Spotify e Musica**: copertina, titolo, artista, barra di avanzamento trascinabile, casuale,
  indietro / play-pausa / avanti, scelta dell'uscita audio.
- **Waveform** animata del colore della copertina; copertina che ruota al cambio brano.
- **Due sorgenti insieme**: con Spotify e Musica entrambi attivi, una vista mostra le due
  sorgenti con controlli e volume separati.
- **Gesture**: con il widget aperto, swipe a destra per il brano successivo, a sinistra per il precedente.

### Widget

| Widget | Cosa fa |
| --- | --- |
| **Timer** | Durate rapide configurabili, rotelle stile iOS per minuti e secondi (fino a 599 min), cronometro, modalità **Studio** a sessioni. Alla fine suona la suoneria del Timer di macOS finché non la si ferma. |
| **File Tray** | Area di parcheggio per file con anteprime reali; li si trascina fuori con il loro nome. Comprimi in zip, AirDrop, unisci PDF, converti formati. |
| **Appunti** | Cronologia delle ultime 30 cose copiate (testi, immagini, file), da ricopiare con un clic. |
| **Calendario** | Mese con eventi; clic su un giorno per vederne gli eventi. Link per entrare nelle videochiamate. |
| **Meteo** | Temperatura, condizioni, località e prossime ore. Un clic apre l'app Meteo. |
| **Prestazioni** | CPU, GPU, RAM, disco, rete e temperatura del chip. Un clic apre Monitoraggio Attività. |

Le icone dei widget possono stare a sinistra, a destra, in alto o essere nascoste; si cambia
widget con lo swipe a due dita o con un clic sull'icona.

### Schermata di blocco

- Pillola con lucchetto attaccata al notch e animazione di sblocco in tre tempi.
- Widget in **Liquid Glass** (macOS 26 e successivi): batteria, uscita audio, meteo e un player
  completo posizionato sopra l'immagine del profilo. Anteprima disponibile dalle Impostazioni.

### Impostazioni

Finestra con barra laterale per tutte le opzioni: comportamento, gesture, HUD, batteria,
widget e loro ordine, timer e studio rapidi, calendari da mostrare, meteo, schermata di blocco,
esportazione e importazione delle impostazioni in JSON. Tasto destro sull'isola per aprirle.

---

## Requisiti

- **macOS 15** o successivo (Liquid Glass della schermata di blocco: macOS 26 o successivo).
- Un Mac con notch per l'esperienza completa; sugli altri display l'isola è una pillola.
- Per compilare: **Xcode** (le viste usano le macro di SwiftUI, assenti nei soli Command Line
  Tools) e **XcodeGen** per generare il progetto.

---

## Installazione

1. [Scarica `NotchIsland.dmg`](https://github.com/TommyPuruu/NotchIsland/releases/latest/download/NotchIsland.dmg), aprilo e trascina **NotchIsland** nella cartella **Applicazioni**.
2. Avvia l'app: compare nella barra dei menu (non nel Dock).
3. Concedi i permessi quando richiesti (vedi [Permessi richiesti](#permessi-richiesti)).

L'app non è autenticata da Apple, quindi al primo avvio macOS la blocca: apri **Impostazioni di
Sistema › Privacy e sicurezza** e scegli **Apri comunque**.

---

## Compilare dal codice

```bash
brew install xcodegen
```

1. **Firma**: copia `NotchIsland/Config/Signing.local.xcconfig.example` in
   `NotchIsland/Config/Signing.local.xcconfig` e inserisci il tuo Team ID
   (Xcode › Impostazioni › Account). Questo file è escluso da git: il Team ID non finisce mai
   nel repository.
2. **Progetto**:

   ```bash
   cd NotchIsland
   xcodegen generate
   open NotchIsland.xcodeproj
   ```

3. **Release e .dmg** (dalla cartella `NotchIsland`):

   ```bash
   xcodebuild -project NotchIsland.xcodeproj -scheme NotchIsland -configuration Release -derivedDataPath build/Release build
   ```

   ```bash
   Scripts/make-dmg.sh build/Release/Build/Products/Release/NotchIsland.app NotchIsland.dmg
   ```

   Lo script crea il .dmg con la finestra di installazione personalizzata (la prima volta macOS
   chiede di consentire il controllo del Finder, che serve a disporre la finestra).

Con un account Apple Developer a pagamento si può usare `Resources/NotchIsland.entitlements`
(WeatherKit e sincronizzazione iCloud); con un account gratuito si usa
`Resources/NotchIsland.personal.entitlements` e il meteo arriva da Open-Meteo.

---

## Permessi richiesti

Ogni permesso serve a una funzione precisa; senza di esso l'app continua a funzionare, solo
senza quella funzione.

| Permesso | A cosa serve |
| --- | --- |
| **Accessibilità** | Intercettare i tasti di volume e luminosità (per sostituire gli indicatori di macOS e l'effetto elastico), rilevare il Blocco maiuscole e capire fin dove arrivano i menu dell'app in primo piano. |
| **Automazione (Spotify, Musica)** | Leggere il brano in riproduzione e inviare i comandi (play, avanti, volume del lettore). |
| **Calendari** | Mostrare eventi e link delle videochiamate. Sola lettura. |
| **Posizione** | Meteo locale. Precisione approssimativa (~1 km, Wi-Fi), mai GPS. |
| **Bluetooth** | Livello di batteria di AirPods e accessori. |
| **Notifiche** | Fine del timer e avvisi. |

Non vengono mai richiesti: registrazione dello schermo, microfono, fotocamera, contatti,
promemoria, foto, Accesso completo al disco.

---

## Privacy e sicurezza

- **Niente analytics, telemetria o account.** Le sole connessioni di rete, tutte in HTTPS,
  servono a funzioni visibili:
  - **meteo** (Open-Meteo, o WeatherKit con un account a pagamento), con le coordinate arrotondate
    a circa 1 km;
  - **copertina del brano** di Spotify, scaricata dall'indirizzo che fornisce Spotify stesso;
  - **nome della località** e **tempo di viaggio** per l'avviso di partenza, calcolati dai
    servizi di mappe di Apple (CoreLocation e MapKit), come fanno le app di sistema.
- **Microfono e fotocamera**: l'app vede solo *se* sono in uso (proprietà di sistema di
  CoreAudio e CoreMediaIO) e non ha le autorizzazioni per registrare audio o video.
- **Appunti**: la cronologia resta solo in memoria e si cancella alla chiusura dell'app. I
  contenuti marcati come riservati o temporanei (password manager) vengono ignorati. Il controllo
  si sospende con lo schermo spento o il Mac bloccato.
- **File Tray**: l'app conserva solo i riferimenti ai file che gli trascini, non ne fa copie.
  L'unico programma esterno usato è `/usr/bin/zip`, con argomenti passati come array (nessuna shell).
- **Hardened Runtime** attivo; nella build Release nessun debugger può collegarsi all'app
  (niente `get-task-allow`). I comandi di test esistono solo nella build Debug.
- **Entitlements minimi**: solo Automazione, Calendari, Posizione, Bluetooth e App Group per i
  widget. Nessuna eccezione per la registrazione audio/video.
- **Niente avvio automatico**: l'app si apre al login solo se lo si attiva nelle Impostazioni e
  non installa servizi o agenti in background.
- **Dati di firma esclusi dal repository**: il Team ID è in un file locale ignorato da git.

**Perché l'app non è in App Sandbox.** Intercettare i tasti di sistema, sostituire gli
indicatori di volume e luminosità e mostrare finestre sopra la schermata di blocco non è
possibile dentro la sandbox. Per compensare, l'app chiede solo i permessi indispensabili e usa
l'Hardened Runtime.

**API private.** Per luminosità, retroilluminazione della tastiera, temperatura del chip e finestre sulla schermata di
blocco l'app usa framework di sistema non documentati (DisplayServices, CoreBrightness,
SkyLight), caricati dal loro percorso di sistema. Se un aggiornamento di macOS li cambia, la
funzione corrispondente smette di funzionare senza influire sul resto dell'app.

---

## Consumi ed efficienza

- **Event-driven**: l'app reagisce a notifiche di sistema (tasti, audio, batteria, calendario,
  cambio app) invece di controllare a intervalli.
- **A riposo**: 0% di CPU e circa 40–50 MB di RAM.
- **Animazioni** affidate a Core Animation (la waveform gira nel render server di sistema) e
  limitate a 30 fps, 24 con il Risparmio energetico.
- **Prestazioni** lette dai contatori del kernel ogni 2 secondi (5 con il Risparmio energetico) e solo
  mentre il widget è aperto: a isola chiusa non c'è nessun timer.
- **Meteo** aggiornato al massimo ogni 45 minuti (90 con il Risparmio energetico); posizione
  solo quando ci si sposta di almeno 1 km.
- **Viste nascoste distrutte**: le finestre della schermata di blocco e i widget chiusi non
  restano attivi in background.

---

## Struttura del progetto

```
NotchIsland/
├── project.yml                  Progetto Xcode (XcodeGen): app + estensione widget
├── Config/                      Firma (Signing.xcconfig + file locale ignorato da git)
├── Resources/                   Info.plist, entitlements, icona, sfondo del .dmg
├── Scripts/
│   ├── build-app.sh             Build con Swift Package Manager (senza widget)
│   └── make-dmg.sh              .dmg con finestra di installazione personalizzata
├── Widgets/NotchIslandWidgets/  Estensione WidgetKit
└── Sources/NotchIsland/
    ├── App/                     Avvio, menu nella barra, icona, comandi di test (solo Debug)
    ├── Core/                    Stato dell'isola, preferenze, permessi, batteria, sistema
    ├── Geometry/                Misura del notch, profili hardware, layout per stato
    ├── Window/                  Pannelli, ombra, gesture, tutto schermo, menu delle app
    ├── Views/                   Viste dell'isola (riposo, compatta, HUD, aperta, bolle)
    ├── Visual/                  Forma dell'isola, molle, effetto elastico
    ├── HUD/                     Volume, luminosità, tastiera, batteria, Bluetooth, privacy
    ├── NowPlaying/              Spotify e Musica, waveform, widget musica
    ├── Utilities/               Timer e Studio, File Tray, convertitore, Appunti, notifiche
    ├── Productivity/            Calendario, meteo, posizione, avviso di partenza
    ├── LockScreen/              Pillola e widget della schermata di blocco
    ├── Settings/                Finestra delle Impostazioni
    └── Shared/                  Dati condivisi con l'estensione widget
```

---

## Limitazioni note

- **Musica**: sono supportati Spotify e Musica. I media dei browser sono disattivati.
- **Full immersione**: macOS non permette di leggere la modalità attiva senza l'Accesso
  completo al disco, quindi non viene mostrata.
- **Distribuzione**: senza un account Apple Developer a pagamento l'app non può essere
  autenticata (notarizzata) né usare WeatherKit e iCloud.
- **Finestra del .dmg**: il Finder non permette di renderla non ridimensionabile; lo sfondo è
  esteso perché anche allargandola resti coerente.

---

## Licenza

© 2026 TommyPuruu. Tutti i diritti riservati. Puoi scaricare e usare l'app gratuitamente e leggere il codice, ma non copiarlo, modificarlo, ridistribuirlo o venderlo senza permesso scritto. Testo completo in [LICENSE](LICENSE).
