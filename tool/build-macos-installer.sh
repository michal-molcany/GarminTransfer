#!/usr/bin/env bash
# Builds the macOS release and packages it as:
#   releases/GarminTransfer-<version>-macos.dmg   (drag app to Applications)
#   releases/GarminTransfer-<version>-macos.pkg   (standard macOS installer)
# Unsigned (ad-hoc) — for distribution, re-sign with a Developer ID
# certificate and notarize (adds --sign / --timestamp flags in pkgbuild).
set -euo pipefail

cd "$(dirname "$0")/.."

VERSION=$(grep '^version:' pubspec.yaml | sed -E 's/^version:[[:space:]]*([0-9]+\.[0-9]+\.[0-9]+).*/\1/')
APP="build/macos/Build/Products/Release/GarminTransfer.app"
mkdir -p releases

echo "Building GarminTransfer $VERSION (macOS release)..."
flutter pub get >/dev/null
flutter build macos --release >/dev/null
test -d "$APP"

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/GarminTransfer.app"

DMG="releases/GarminTransfer-$VERSION-macos.dmg"
PKG="releases/GarminTransfer-$VERSION-macos.pkg"

echo "Creating $DMG ..."
if command -v create-dmg >/dev/null 2>&1; then
  # Styled DMG: generated background picture (660x400pt window @2x), fixed
  # Finder window/icon layout — app at (180,190), Applications link (480,190).
  # The background file lives OUTSIDE the staging folder so create-dmg does
  # not also copy it into the image root (which widened the scroll area).
  BGDIR=$(mktemp -d)
  BG="$BGDIR/background.png"
  swift tool/make-dmg-background.swift "$VERSION" "$BG" >/dev/null
  sips -z 800 1320 "$BG" --out "$BG" >/dev/null 2>&1
  rm -f "$DMG"
  create-dmg --volname "GarminTransfer" \
    --window-size 660 400 --icon-size 128 \
    --background "$BG" \
    --app-drop-link 480 190 \
    --icon "GarminTransfer.app" 180 190 \
    "$DMG" "$STAGE" >/dev/null
  rm -rf "$BGDIR"
else
  echo "  (create-dmg not found — plain DMG without styling; install with: brew install create-dmg)"
  ln -s /Applications "$STAGE/Applications"
  hdiutil create -volname "GarminTransfer" -srcfolder "$STAGE" \
    -ov -format UDZO "$DMG" >/dev/null
fi

echo "Creating $PKG ..."
pkgbuild --component "$APP" --install-location /Applications \
  --identifier com.garmintransfer.garminTransfer --version "$VERSION" \
  "$PKG" >/dev/null

echo ""
echo "Installer ready:"
ls -lh "$DMG" "$PKG"
