#!/usr/bin/env bash
# Notarize + staple the DMG. Requires an Apple Developer ID and a notarytool keychain profile:
#   xcrun notarytool store-credentials UCFIX_NOTARY --apple-id <id> --team-id <TEAM> --password <app-specific-password>
#   SIGN_ID="Developer ID Application: Name (TEAM)" UNIVERSAL=1 scripts/build-app.sh
#   SIGN_ID="…" scripts/make-dmg.sh && scripts/notarize.sh
# Note: notarytool/stapler ship with Xcode, not the Command Line Tools alone.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${VERSION:-$(cat VERSION)}"
DMG="dist/UC Fix $VERSION.dmg"
PROFILE="${NOTARY_PROFILE:-UCFIX_NOTARY}"
xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$DMG"
spctl -a -t open --context context:primary-signature -v "$DMG"
( cd dist && shasum -a 256 "UC Fix $VERSION.dmg" > "UC Fix $VERSION.dmg.sha256" )
echo "✓ notarized $DMG"
