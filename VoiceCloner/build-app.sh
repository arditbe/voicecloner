#!/bin/zsh
# Builds VoiceCloner.app next to this script.  Usage: ./build-app.sh [--open]
set -euo pipefail
HERE="${0:A:h}"
ENGINE="${VOICE_CLONER_ENGINE:-${HERE:h}/VoiceEngine/indextts2}"
APP="$HERE/VoiceCloner.app"
cd "$HERE"

[[ -x "$ENGINE/cloner.sh" ]] || { print -u2 "Voice engine not found at $ENGINE (set VOICE_CLONER_ENGINE)."; exit 1; }

swift build -c release --product VoiceCloner
BIN="$(swift build -c release --show-bin-path)/VoiceCloner"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/VoiceCloner"

# App icon, rendered from the same orb the app uses.
ICONWORK="$(mktemp -d)"
if "$BIN" --snapshot "$ICONWORK" >/dev/null 2>&1 && [[ -f "$ICONWORK/icon.png" ]]; then
  SET="$ICONWORK/AppIcon.iconset"; mkdir -p "$SET"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$ICONWORK/icon.png" --out "$SET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$ICONWORK/icon.png" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$SET" -o "$APP/Contents/Resources/AppIcon.icns" || true
fi
rm -rf "$ICONWORK"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Voice Cloner</string>
  <key>CFBundleDisplayName</key><string>Voice Cloner</string>
  <key>CFBundleIdentifier</key><string>local.voicecloner.app</string>
  <key>CFBundleExecutable</key><string>VoiceCloner</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>Voice Cloner listens while you read a few lines so it can learn your voice. Recordings stay on this Mac.</string>
  <key>VCEnginePath</key><string>${ENGINE}</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP" >/dev/null
print "Built $APP"
[[ "${1:-}" == "--open" ]] && open "$APP"
exit 0
