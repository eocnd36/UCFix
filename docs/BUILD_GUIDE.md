# Build guide

Requirements: macOS 13+ to build (deploys to 12.4+), Swift 5.9+ (tested with Swift 6.3.2), Command Line Tools or Xcode. No third-party dependencies.

```bash
swift build                      # or scripts/swiftpm.sh build (see note)
swift test                       # 44 unit/protocol tests
scripts/test.sh                  # + localization, UI render, real network and input-source self tests
UNIVERSAL=1 scripts/build-app.sh # dist/UC Fix.app (arm64 + x86_64), ad-hoc signed
scripts/make-dmg.sh              # dist/UC Fix <version>.dmg + .sha256
```

`scripts/swiftpm.sh` wraps SwiftPM with a small toolchain overlay for Command Line Tools installs whose `PackageDescription` interfaces are stale (manifest fails to load). If `swift build` works on your machine, set `SWIFTPM=swift` for the scripts (CI does).

Version: `VERSION` file (override with `VERSION=1.2.3`). Bundle ID: `app.ucfix.UCFix` (override `BUNDLE_ID`).

## Local signing (keeps permissions across rebuilds)

`build-app.sh` signs with `~/.ucfix/ucfix-codesign.p12` (self-signed, password in `~/.ucfix/ucfix-codesign.pass`) when it exists, through a temporary keychain. The designated requirement is then `identifier "app.ucfix.UCFix" and certificate leaf = …`, so macOS keeps Accessibility, Input Monitoring and Keychain access after a rebuild. Ad-hoc signing (no p12) changes identity on every build. Don't regenerate the p12, or permissions must be granted again. Other Macs still see an unnotarized app.

## Localization

UI keys are the English strings. Korean lives in `scripts/strings_ko.py`; regenerate with `python3 scripts/gen-strings.py`, then check coverage with `python3 scripts/l10n-keys.py` (exit 1 if anything is missing).

## Icon

`swift scripts/make-icon.swift Resources/AppIcon.iconset && iconutil -c icns Resources/AppIcon.iconset -o Resources/AppIcon.icns`

## Release signing and notarization (requires an Apple Developer account)

```bash
SIGN_ID="Developer ID Application: Your Name (TEAMID)" UNIVERSAL=1 scripts/build-app.sh   # hardened runtime + timestamp
SIGN_ID="Developer ID Application: Your Name (TEAMID)" scripts/make-dmg.sh
xcrun notarytool store-credentials UCFIX_NOTARY --apple-id you@example.com --team-id TEAMID --password <app-specific>
scripts/notarize.sh                                                                         # submit, wait, staple, spctl check
```

`notarytool`/`stapler` come with Xcode. Entitlements (`Resources/UCFix.entitlements`) are empty on purpose: the app is not sandboxed (event taps, CGEventPost and IOHID keyboard access are not allowed in the App Sandbox) and needs no hardened-runtime exceptions.

CI (`.github/workflows/ci.yml`) builds, tests, makes an ad-hoc universal DMG on every push, and runs the signed + notarized release job only for `v*` tags when the repository variable `HAS_DEVELOPER_ID=true` and the secrets `DEVELOPER_ID_P12`, `DEVELOPER_ID_P12_PASSWORD`, `DEVELOPER_ID_NAME`, `NOTARY_APPLE_ID`, `NOTARY_TEAM_ID`, `NOTARY_PASSWORD` exist.

## Releases and the update feed

The app checks `https://github.com/eocnd36/UCFix/releases/latest/download/feed.json` (daily, if enabled) and verifies it with the release public key built into `scripts/build-app.sh`.

```bash
swift scripts/sign-update.swift keygen   # once: writes ~/.ucfix/update-signing.key (0600) — never commit it, back it up
scripts/release.sh                       # build, DMG, sign feed.json, tag, gh release with DMG/sha256/zip/feed.json
```

- The release key signs `version + sha256 + minimumOS` together, so an old DMG can't be relabelled as a newer version; the app also never offers a version that isn't strictly newer than itself.
- `releases/latest` ignores drafts and pre-releases, so only a normal release reaches users. Every latest release must carry `feed.json`; without it apps report "no update information yet".
- Losing the private key means existing installs can't verify new releases: ship a build with a new public key and tell users to download it manually.
- `UPDATE_FEED_URL= scripts/build-app.sh` builds without update checking (no network request at all).
- `UCFix --check-updates` checks the real feed from the command line, and downloads + verifies (then deletes) a newer DMG.

## Developer flags

| Flag | Purpose |
|---|---|
| `UCFix --render-pages <dir> [--dark]` | Render every settings tab to PNG (ephemeral identity/config, no Keychain, no Bonjour) |
| `UCFix --peer-test [seconds] [--interval s]` | Quit the app first. Connects to paired Macs with the real identity: handshake, device info, RTT/jitter, input-source sync round trip (restores the peer's source) |
| `UCFix --check-updates` | Checks the real GitHub feed; if newer, downloads to a temp file, verifies hash + signature and deletes it. Exit 0 = up to date or verified |
| `UCFix --selftest-network` | Real loopback TCP test of pairing, ordering, coalescing, RTT, release on disconnect |
| `UCFix --selftest-tis` | Real Korean/English switching test; restores your current input source |
