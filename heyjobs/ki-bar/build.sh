#!/bin/bash
# Builds "HeyJobs KI-Bar.app" (needs the Xcode Command Line Tools: xcode-select --install).
set -euo pipefail
cd "$(dirname "$0")"

# One architecture per build: building both at once needs the full Xcode (xcbuild).
swift build -c release --triple arm64-apple-macosx13.0
swift build -c release --triple x86_64-apple-macosx13.0

APP="build/HeyJobs KI-Bar.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create \
  ".build/arm64-apple-macosx/release/HeyJobsKIBar" \
  ".build/x86_64-apple-macosx/release/HeyJobsKIBar" \
  -output "$APP/Contents/MacOS/HeyJobsKIBar"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>HeyJobs KI-Bar</string>
  <key>CFBundleDisplayName</key><string>HeyJobs KI-Bar</string>
  <key>CFBundleIdentifier</key><string>de.heyjobs.kibar</string>
  <key>CFBundleExecutable</key><string>HeyJobsKIBar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# Ad-hoc signature so macOS runs it on this Mac. For the team: sign with a Developer ID and notarize.
codesign --force --deep --sign - "$APP"
echo "Fertig: $APP"
echo "Nach /Programme kopieren und einmal öffnen (Rechtsklick › Öffnen beim ersten Mal)."
