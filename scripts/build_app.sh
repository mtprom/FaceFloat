#!/bin/bash
# Builds FaceFloat.app in this folder. Pass --install to also copy it to ~/Applications.
# Needs Xcode or the Command Line Tools (xcode-select --install).
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release

APP="FaceFloat.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/FaceFloat" "$APP/Contents/MacOS/FaceFloat"
cp scripts/Info.plist "$APP/Contents/Info.plist"
# App icon (pixel-art amber CRT, drawn in code by scripts/make_icon.py).
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Ad-hoc signature. Every build gets a new one, so macOS treats each build as a new app
# for Screen Recording; the old grant is cleared below so it asks again cleanly.
codesign --force --deep --sign - "$APP"

pkill -x FaceFloat 2>/dev/null && sleep 1 || true
tccutil reset ScreenCapture local.facefloat >/dev/null 2>&1 || true

if [[ "${1:-}" == "--install" ]]; then
  # Install to ~/Applications (shows up in Launchpad/Spotlight).
  DEST="$HOME/Applications"
  mkdir -p "$DEST"
  rm -rf "$DEST/$APP"
  cp -R "$APP" "$DEST/"
  echo "Installed $DEST/$APP"
else
  echo "Built $(pwd)/$APP (not installed; run with --install to copy to ~/Applications)"
fi
