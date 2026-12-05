#!/usr/bin/env bash
# Publishes a GitHub release that the in-app update check can use:
#   scripts/release.sh            # version from VERSION; needs gh login and ~/.ucfix/update-signing.key
# Builds the universal app + DMG, signs feed.json (version + sha256 + minimumOS) and uploads DMG, sha256, app zip and
# feed.json. Apps look for releases/latest/download/feed.json, so the newest release must always carry one.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="$(cat VERSION)"; TAG="v$VERSION"
git diff --quiet HEAD || { echo "commit your changes first" >&2; exit 1; }
! git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || { echo "$TAG already exists" >&2; exit 1; }
REPO="${REPO:-eocnd36/UCFix}"; MIN_OS="${MIN_OS:-12.4}"
UNIVERSAL=1 scripts/build-app.sh
scripts/make-dmg.sh
OUT="dist/release-$VERSION"; rm -rf "$OUT"; mkdir -p "$OUT"
DMG="$OUT/UCFix-$VERSION.dmg"                     # no spaces: GitHub would rename the asset and break the feed URL
cp "dist/UC Fix $VERSION.dmg" "$DMG"
(cd "$OUT" && shasum -a 256 "UCFix-$VERSION.dmg" > "UCFix-$VERSION.dmg.sha256")
ditto -c -k --keepParent "dist/UC Fix.app" "$OUT/UCFix-$VERSION.app.zip"
swiftc -O scripts/sign-update.swift -o "$OUT/sign-update"
"$OUT/sign-update" "$DMG" "$VERSION" "https://github.com/$REPO/releases/download/$TAG/UCFix-$VERSION.dmg" "$MIN_OS" > "$OUT/feed.json"
rm "$OUT/sign-update"
git push -q   # the release tags the pushed HEAD; no tag is left behind if creation fails
gh release create "$TAG" -R "$REPO" --target "$(git rev-parse HEAD)" -t "UC Fix $VERSION" -F <(awk -v v="## $VERSION " 'index($0,v)==1{p=1;next} /^## /{p=0} p' CHANGELOG.md) \
  "$DMG" "$OUT/UCFix-$VERSION.dmg.sha256" "$OUT/UCFix-$VERSION.app.zip" "$OUT/feed.json"
