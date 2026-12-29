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
ln -s /Applications "$STAGE/Applications"

DMG="releases/GarminTransfer-$VERSION-macos.dmg"
PKG="releases/GarminTransfer-$VERSION-macos.pkg"

echo "Creating $DMG ..."
hdiutil create -volname "GarminTransfer" -srcfolder "$STAGE" \
  -ov -format UDZO "$DMG" >/dev/null

echo "Creating $PKG ..."
pkgbuild --component "$APP" --install-location /Applications \
  --identifier com.garmintransfer.garminTransfer --version "$VERSION" \
  "$PKG" >/dev/null

echo ""
echo "Installer ready:"
ls -lh "$DMG" "$PKG"
