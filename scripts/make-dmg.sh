#!/usr/bin/env bash
# Build a distributable disk image.
#
#   ./scripts/make-dmg.sh [version]
#
# Signing note: this signs with whatever identity the project is configured for.
# An "Apple Development" certificate is enough to run the app on this Mac, but
# NOT to distribute it: macOS Gatekeeper blocks downloaded apps that are not
# signed with a "Developer ID Application" certificate AND notarized by Apple,
# both of which require the paid Apple Developer Program. See DISTRIBUTION.md.
set -euo pipefail

cd "$(dirname "$0")/.."
VERSION="${1:-$(grep -m1 'MARKETING_VERSION' project.yml | sed 's/.*: *"*\([0-9.]*\)"*.*/\1/')}"
STAGING="build/dmg-staging"
DMG="build/Notula-${VERSION}.dmg"

echo "==> Building Release"
CONFIG=Release ./scripts/build.sh >/dev/null

APP="build/Build/Products/Release/Notula.app"
[ -d "$APP" ] || { echo "Release build missing at $APP"; exit 1; }

echo "==> Verifying signature"
codesign --verify --deep --strict "$APP"
codesign -dv --verbose=2 "$APP" 2>&1 | grep -E "Authority=|TeamIdentifier=" || true

echo "==> Staging"
rm -rf "$STAGING" "$DMG"
mkdir -p "$STAGING"
cp -R "$APP" "$STAGING/"
# The drag-to-install convention: an Applications alias beside the app.
ln -s /Applications "$STAGING/Applications"
cp DISTRIBUTION.md "$STAGING/READ ME FIRST.md" 2>/dev/null || true

echo "==> Creating disk image"
hdiutil create \
  -volname "Notula" \
  -srcfolder "$STAGING" \
  -ov -format UDZO \
  "$DMG" >/dev/null

rm -rf "$STAGING"
SIZE=$(du -h "$DMG" | cut -f1)
echo
echo "==> $DMG ($SIZE)"
echo
if security find-identity -v -p codesigning | grep -q "Developer ID Application"; then
  echo "Signed for distribution. Notarize before sharing:"
  echo "  xcrun notarytool submit \"$DMG\" --keychain-profile notary --wait"
  echo "  xcrun stapler staple \"$DMG\""
else
  echo "NOT distributable as-is: no Developer ID certificate on this machine."
  echo "Anyone who downloads this will be blocked by Gatekeeper."
  echo "See DISTRIBUTION.md for the workaround and the proper fix."
fi
