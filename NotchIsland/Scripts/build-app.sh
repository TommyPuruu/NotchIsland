#!/bin/zsh
# Compila il pacchetto e lo impacchetta in build/NotchIsland.app con Info.plist ed entitlements.
# Uso: Scripts/build-app.sh [debug|release]
# Variabile opzionale SIGN_IDENTITY="Developer ID Application: …" (default: firma ad-hoc "-").
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-release}"
IDENTITY="${SIGN_IDENTITY:--}"

if [[ "$IDENTITY" == "-" ]]; then
  ENTITLEMENTS="$ROOT/Resources/NotchIsland.dev.entitlements"
else
  ENTITLEMENTS="$ROOT/Resources/NotchIsland.entitlements"
fi

# Le viste usano le macro SwiftUI (@State, @Environment): servono i plugin della toolchain di Xcode,
# assenti nei soli Command Line Tools. Se xcode-select non punta a Xcode, lo si cerca con Spotlight.
if [[ -z "${DEVELOPER_DIR:-}" && "$(xcode-select -p)" == *CommandLineTools* ]]; then
  XCODE_APP="$(mdfind "kMDItemCFBundleIdentifier == 'com.apple.dt.Xcode'" | head -1)"
  if [[ -z "$XCODE_APP" ]]; then
    echo "Serve Xcode installato (le macro SwiftUI non sono nei Command Line Tools)." >&2
    exit 1
  fi
  export DEVELOPER_DIR="$XCODE_APP/Contents/Developer"
fi

swift build -c "$CONFIG" --package-path "$ROOT"
BIN_DIR="$(swift build -c "$CONFIG" --package-path "$ROOT" --show-bin-path)"

APP="$ROOT/build/NotchIsland.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/NotchIsland" "$APP/Contents/MacOS/NotchIsland"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

codesign --force --options runtime --timestamp=none \
  --entitlements "$ENTITLEMENTS" \
  --sign "$IDENTITY" "$APP"

echo "$APP"
