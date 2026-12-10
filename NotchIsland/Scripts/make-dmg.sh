#!/bin/zsh
# Crea il .dmg di installazione con la finestra personalizzata (sfondo, icone grandi, freccia
# verso Applicazioni). Lo sfondo è una risorsa dell'app: compilare prima l'app.
# Uso: Scripts/make-dmg.sh <percorso/NotchIsland.app> <percorso/output.dmg>
# La prima volta macOS chiede di consentire il controllo del Finder (serve a disporre la finestra).
set -euo pipefail

APP="$1"
OUT="$2"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VOLUME="NotchIsland"
WORK="$(mktemp -d)"
RW="$WORK/rw.dmg"
trap 'hdiutil detach "/Volumes/$VOLUME" -quiet 2>/dev/null || true; rm -rf "$WORK"' EXIT

# Un volume con lo stesso nome già montato confonderebbe il Finder.
hdiutil detach "/Volumes/$VOLUME" -quiet 2>/dev/null || true

hdiutil create -size 60m -fs HFS+ -volname "$VOLUME" -type UDIF "$RW" -quiet
hdiutil attach "$RW" -mountpoint "/Volumes/$VOLUME" -nobrowse -quiet

MOUNT="/Volumes/$VOLUME"
ditto "$APP" "$MOUNT/NotchIsland.app"
ln -s /Applications "$MOUNT/Applicazioni"
# Nessun file nascosto nel volume: lo sfondo è dentro l'app (Contents/Resources) e il volume
# usa l'icona standard. Così anche chi mostra i file nascosti vede solo app e Applicazioni,
# e la finestra non ha nulla fuori vista da far scorrere.

osascript <<OSA
tell application "Finder"
    tell disk "$VOLUME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        try
            set pathbar visible of container window to false
        end try
        set the bounds of container window to {200, 140, 860, 588}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 112
        set text size of viewOptions to 13
        set background picture of viewOptions to file "NotchIsland.app:Contents:Resources:DMGBackground.tiff"
        set position of item "NotchIsland.app" of container window to {180, 250}
        set position of item "Applicazioni" of container window to {480, 250}
        update without registering applications
        delay 1
        close
    end tell
end tell
OSA

rm -rf "$MOUNT/.fseventsd" "$MOUNT/.Trashes" 2>/dev/null || true
sync
hdiutil detach "$MOUNT" -quiet
rm -f "$OUT"
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$OUT" -quiet
echo "Creato: $OUT"
