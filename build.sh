#!/bin/bash
# Builds Sift.app (optimized, signed for this Mac only) and installs it as /Applications/Sift.app.
set -euo pipefail
cd "$(dirname "$0")"

if [[ -z "${DEVELOPER_DIR:-}" ]] && ! xcrun --find xcodebuild >/dev/null 2>&1; then
  for x in /Applications/Xcode.app /Applications/Xcode-beta.app /Applications/Xcode*.app; do
    if [[ -d "$x/Contents/Developer" ]]; then export DEVELOPER_DIR="$x/Contents/Developer"; break; fi
  done
fi

echo "Building Sift (release)…"
swift build -c release --product Sift

APP=build/Sift.app
BIN="$(swift build -c release --product Sift --show-bin-path)/Sift"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Sift"
# SwiftPM records the deployment target (15.0) as the SDK version, which makes newer macOS draw the app in
# its old compatibility style. Record the real SDK so the app gets the current system look and animations.
SDK_VERSION="$(xcrun --show-sdk-version)"
xcrun vtool -set-build-version macos 27.0 "$SDK_VERSION" -replace -output "$APP/Contents/MacOS/Sift" "$APP/Contents/MacOS/Sift"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# App icon from the PNG set.
ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  cp "Resources/icon-${s}@1x.png" "$ICONSET/icon_${s}x${s}.png"
  cp "Resources/icon-${s}@2x.png" "$ICONSET/icon_${s}x${s}@2x.png"
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# Sign with an Apple Development certificate when there is one, so macOS keeps Sift's Photos access
# across rebuilds. Without one, an ad-hoc signature works but macOS asks for Photos access again each build.
IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/ { print $2; exit }')
if [ -n "$IDENTITY" ] && codesign --force --sign "$IDENTITY" "$APP" 2>/dev/null; then
  echo "Signed with Apple Development certificate"
else
  codesign --force --sign - "$APP"
fi

# `bash build.sh --no-install` leaves the app in build/ for testing.
if [ "${1:-}" = "--no-install" ]; then
  rm -rf build/test.noindex && mkdir -p build/test.noindex && mv "$APP" build/test.noindex/Sift.app
  echo "Built $(pwd)/build/test.noindex/Sift.app"
  exit 0
fi

# Install into Applications. Never replaces a running copy or a different app that happens to be called Sift.
DEST=/Applications/Sift.app
BUNDLE_ID=app.sift.photocleaner
if pgrep -f "^$DEST/Contents/MacOS/Sift" >/dev/null; then
  echo "Sift is open, so it wasn't updated. Quit Sift and run this again. New build: $(pwd)/$APP"
  exit 1
fi
if [ -e "$DEST" ] && [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$DEST/Contents/Info.plist" 2>/dev/null)" != "$BUNDLE_ID" ]; then
  echo "$DEST is a different app, so it was left alone. New build: $(pwd)/$APP"
  exit 1
fi
rm -rf "$DEST"
mv "$APP" "$DEST"
echo "Installed $DEST"
