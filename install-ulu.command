#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
APP="$HOME/Applications/Ulu.app"
test -x "$HOME/ulu-voice/.venv/bin/python" || { echo 'Kokoro installation is missing.'; exit 1; }
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library -O -target x86_64-apple-macos13.0 Ulu.swift -o "$TMP/Ulu"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Ulu</string>
<key>CFBundleIdentifier</key><string>net.thinkingrocks.ulu.local</string>
<key>CFBundleName</key><string>Ulu</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>16</string>
<key>CFBundleShortVersionString</key><string>0.6.10</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSMicrophoneUsageDescription</key><string>Ulu uses the microphone to transcribe your speech locally.</string>
</dict></plist>
PLIST
cp "$TMP/Ulu" "$APP/Contents/MacOS/Ulu"
cp voice_worker.py "$APP/Contents/Resources/voice_worker.py"
cp UluKnowledge.txt "$APP/Contents/Resources/UluKnowledge.txt"
/usr/bin/codesign --force --sign - "$APP"
open "$APP"
echo "Installed: $APP"
