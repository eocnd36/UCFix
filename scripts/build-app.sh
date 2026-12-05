#!/usr/bin/env bash
# Builds "dist/UC Fix.app".
#   scripts/build-app.sh                 # this Mac's architecture
#   UNIVERSAL=1 scripts/build-app.sh     # arm64 + x86_64 (Universal Binary)
#   SIGN_ID="Developer ID Application: …" scripts/build-app.sh   # Developer ID + hardened runtime (else ad-hoc)
# Update check: defaults to this repo's latest GitHub release feed and its release public key (public, safe to commit).
#   UPDATE_FEED_URL= scripts/build-app.sh   # empty: a build with update checking disabled
set -euo pipefail
cd "$(dirname "$0")/.."

REPO_URL="${REPO_URL:-https://github.com/eocnd36/UCFix}"
UPDATE_FEED_URL="${UPDATE_FEED_URL-$REPO_URL/releases/latest/download/feed.json}"
UPDATE_PUBLIC_KEY="${UPDATE_PUBLIC_KEY-zMbaDM+Kwh7WCUkQ1jGfOpDtfgxnL8sMNSM8qZsk1Fs=}"
APP_NAME="UC Fix"
PRODUCT="UCFix"
BUNDLE_ID="${BUNDLE_ID:-app.ucfix.UCFix}"
VERSION="${VERSION:-$(cat VERSION)}"
# CFBundleVersion must only grow: one scheme everywhere (UTC timestamp), whether or not the tree is in git.
BUILD="${BUILD:-$(date -u +%Y%m%d%H%M)}"
SWIFTPM="${SWIFTPM:-scripts/swiftpm.sh}"   # CI uses plain `swift`
if [[ "${UNIVERSAL:-0}" == "1" ]]; then ARCHS=(arm64 x86_64); else ARCHS=("$(uname -m)"); fi
# Record the real SDK in LC_BUILD_VERSION (SwiftPM writes the deployment target there). macOS 26 only gives
# standard controls the current design (Liquid Glass) when the app is linked against its SDK; 12.0 stays the minimum.
SDK_VER="$(xcrun --show-sdk-version 2>/dev/null || echo 12.0)"
LINK=(-Xlinker -platform_version -Xlinker macos -Xlinker 12.0 -Xlinker "$SDK_VER")

APP="dist/$APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

BINARIES=()
for arch in "${ARCHS[@]}"; do
  echo "▸ Building $arch"
  $SWIFTPM build -c release --arch "$arch" --product "$PRODUCT" "${LINK[@]}"
  BINARIES+=("$($SWIFTPM build -c release --arch "$arch" --show-bin-path)/$PRODUCT")
done
lipo -create "${BINARIES[@]}" -output "$APP/Contents/MacOS/$PRODUCT"
# Drop local symbols (~45 % smaller). Exported symbols stay, so crash reports still name public functions.
strip -x "$APP/Contents/MacOS/$PRODUCT"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp -R Resources/en.lproj Resources/ko.lproj "$APP/Contents/Resources/"

sed -e "s|__VERSION__|$VERSION|g" -e "s|__BUILD__|$BUILD|g" -e "s|__BUNDLE_ID__|$BUNDLE_ID|g" \
    -e "s|__FEED__|${UPDATE_FEED_URL:-}|g" -e "s|__PUBKEY__|${UPDATE_PUBLIC_KEY:-}|g" -e "s|__RELEASES__|$REPO_URL/releases|g" \
    Resources/Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# Signing, in order: Developer ID (SIGN_ID), else the local self-signed certificate ~/.ucfix/ucfix-codesign.p12, else
# ad-hoc. Ad-hoc identity is the binary hash, so macOS forgets Accessibility/Input Monitoring and Keychain access
# after every rebuild; a fixed certificate keeps them. The p12 goes into a throwaway keychain, never the login one.
CODESIGN_P12="${CODESIGN_P12:-$HOME/.ucfix/ucfix-codesign.p12}"
if [[ -n "${SIGN_ID:-}" ]]; then
  codesign --force --options runtime --timestamp --entitlements Resources/UCFix.entitlements --sign "$SIGN_ID" "$APP"
elif [[ -f "$CODESIGN_P12" ]]; then
  P12_PASSWORD="${CODESIGN_P12_PASSWORD:-$(cat "$HOME/.ucfix/ucfix-codesign.pass" 2>/dev/null || true)}"
  SIGN_DIR="$(mktemp -d)"
  KEYCHAIN="$SIGN_DIR/ucfix-sign.keychain-db"
  SEARCH_LIST=()
  while IFS= read -r line; do SEARCH_LIST+=("$(echo "$line" | tr -d ' "')"); done < <(security list-keychains -d user)
  trap 'security list-keychains -d user -s "${SEARCH_LIST[@]}"; security delete-keychain "$KEYCHAIN" 2>/dev/null || true; rm -rf "$SIGN_DIR"' EXIT
  security create-keychain -p ucfix "$KEYCHAIN"
  security set-keychain-settings "$KEYCHAIN"
  security unlock-keychain -p ucfix "$KEYCHAIN"
  security import "$CODESIGN_P12" -k "$KEYCHAIN" -P "$P12_PASSWORD" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple: -s -k ucfix "$KEYCHAIN" >/dev/null
  security list-keychains -d user -s "$KEYCHAIN" "${SEARCH_LIST[@]}"
  SIGN_HASH="$(security find-identity "$KEYCHAIN" | awk '/\)/ {print $2; exit}')"
  [[ -n "$SIGN_HASH" ]] || { echo "No signing identity in $CODESIGN_P12" >&2; exit 1; }
  codesign --force --keychain "$KEYCHAIN" --entitlements Resources/UCFix.entitlements --sign "$SIGN_HASH" "$APP"
else
  codesign --force --entitlements Resources/UCFix.entitlements --sign - "$APP"
fi
codesign --verify --strict "$APP"
lipo -info "$APP/Contents/MacOS/$PRODUCT"
vtool -show-build "$APP/Contents/MacOS/$PRODUCT" | grep -E "minos|sdk" | sort -u | xargs echo "build version:"
echo "✓ $APP ($VERSION)"
