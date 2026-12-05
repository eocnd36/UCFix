#!/usr/bin/env bash
# dist/UC Fix <version>.dmg + SHA-256 checksum. Run scripts/build-app.sh (UNIVERSAL=1) first.
# With SIGN_ID set, the DMG is signed too; notarize with scripts/notarize.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${VERSION:-$(cat VERSION)}"
APP="dist/UC Fix.app"
DMG="dist/UC Fix $VERSION.dmg"
[[ -d "$APP" ]] || { echo "missing $APP — run scripts/build-app.sh"; exit 1; }
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "UC Fix $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
[[ -n "${SIGN_ID:-}" ]] && codesign --force --timestamp --sign "$SIGN_ID" "$DMG"
hdiutil verify "$DMG" >/dev/null
( cd dist && shasum -a 256 "UC Fix $VERSION.dmg" > "UC Fix $VERSION.dmg.sha256" && cat "UC Fix $VERSION.dmg.sha256" )
echo "✓ $DMG"
