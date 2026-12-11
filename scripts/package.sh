#!/bin/bash
# Builds a clean, release-ready FaceFloat.app (Apple Silicon + Intel) and a zip for
# GitHub Releases, in dist/. Doesn't touch an installed copy or its permissions.
# Needs Xcode or the Command Line Tools (xcode-select --install).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" scripts/Info.plist)
DIST="dist"
APP="$DIST/FaceFloat.app"
rm -rf "$DIST"
mkdir -p "$DIST"

# Build each architecture separately, then merge them into one universal binary.
BINS=()
for ARCH in arm64 x86_64; do
  echo "Building ${ARCH}..."
  SCRATCH=".build/release-$ARCH"
  if swift build -c release --triple "$ARCH-apple-macosx13.0" --scratch-path "$SCRATCH" \
      > "$DIST/build-$ARCH.log" 2>&1; then
    BINS+=("$(swift build -c release --triple "$ARCH-apple-macosx13.0" --scratch-path "$SCRATCH" --show-bin-path)/FaceFloat")
  else
    echo "  ${ARCH} build failed (see $DIST/build-$ARCH.log); continuing without it"
  fi
done
if [[ ${#BINS[@]} -eq 0 ]]; then
  echo "No architecture built. See $DIST/build-*.log"; exit 1
fi

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create "${BINS[@]}" -output "$APP/Contents/MacOS/FaceFloat"
strip -x "$APP/Contents/MacOS/FaceFloat"
cp scripts/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Remove extended attributes (Finder info, quarantine) before signing, then sign ad hoc.
xattr -cr "$APP"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --strict --verbose=1 "$APP"

ZIP="$DIST/FaceFloat-$VERSION-macOS.zip"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
shasum -a 256 "$ZIP" | tee "$ZIP.sha256"
rm -f "$DIST"/build-*.log

echo
echo "Architectures: $(lipo -archs "$APP/Contents/MacOS/FaceFloat")"
echo "App: $(pwd)/$APP"
echo "Zip: $(pwd)/$ZIP"
