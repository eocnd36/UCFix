# Changelog

## 0.1.6 — 2026-12-31

- Fix: Macs that work with Universal Control but don't see each other on the local network never appeared in Add Mac. UC Fix now also uses peer-to-peer Wi-Fi (AWDL), as Universal Control does. **Both Macs need 0.1.6.**
- Add Mac says what to check when no Mac appears.

## 0.1.5 — 2026-12-31

- Fix: Caps Lock Korean/English switching stopped working after the settings window had been opened once. macOS suspends distributed notifications for an app that loses focus, so UC Fix no longer heard macOS's own Caps Lock switching undo its choice, and input sources changed from the menu were no longer synced to other Macs. Screen lock/unlock notifications were affected the same way (only the 30 s fallback noticed).
- Fix: automatic reconnection stopped after the first failed attempt. It now keeps retrying with backoff as intended.
- Fix: Caps Lock could stay on after switching with macOS's own Caps Lock switching turned off, on keyboards where macOS turns Caps Lock on 75 ms after the key press.

## 0.1.4 — 2026-12-05

- Update check: UC Fix checks the signed `feed.json` of the latest GitHub release once a day (on by default, can be turned off in Settings › General) and shows "Update Available" in the menu bar menu and settings. "Download and Verify…" saves the DMG to Downloads only if it matches the signed hash, then opens it; UC Fix never replaces itself.
- Security: the update signature now covers version, SHA-256 and minimum macOS together, and only strictly newer versions are offered, so an older signed release can't be passed off as an update. Offline, missing feed, unverifiable feed and "needs newer macOS" are shown as such.
- `scripts/release.sh` publishes a release with its signed feed; `UCFix --check-updates` checks the live feed from Terminal.
- Fix: builds with Swift 6.1 again (CI).

## 0.1.3 — 2026-12-05

- Security: the pairing handshake now commits to each HELLO before revealing it (protocol v2), so a man in the middle can no longer grind its keys to make the 6-digit code match. **0.1.1/0.1.2 Macs can't connect to 0.1.3: update both Macs.** Existing pairings are kept.
- Security: clipboard data received from a peer is filtered to the same type allow-list as outgoing data.

## 0.1.2 — 2026-12-05

- Fix: Caps Lock Korean/English switching on a Mac with macOS's own “Use Caps Lock to switch to and from ABC” on (the default). UC Fix switched on key-down and macOS switched back on key-up, so nothing changed and the reverted source was broadcast to the other Mac. Now, until 0.5 s after Caps Lock is released, a change away from UC Fix's target is reverted once and not broadcast; the same applies to a target received from a peer during a Caps Lock press arriving through Universal Control. When it happens, diagnostics show UCF-301 and the event history says so. Verified on the Mac mini (macOS 26.5.1) with a real key press.

## 0.1.1 — 2026-12-03

Pre-release optimization (2026-12-04):
- Idle load: diagnostics are computed only while the settings window is on screen (2 s); otherwise a 30 s timer with tolerance (2 s while a needed permission is missing). Lock state follows notifications; Secure Input is checked when a remote key arrives. Network RTT snapshots go to the UI only while shown.
- Enhanced mode uses a listen-only event tap unless scroll correction is on, so input no longer passes through UC Fix.
- Hot paths: no per-event settings copy or median sort; menu bar icon redrawn only when it changes; heartbeat timer leeway 20 %.
- Keychain read off the main thread (a pending prompt no longer hangs the app); a denied read never replaces the device key.
- Secure Input blocks only key-downs (key-ups pass, nothing stays held); the lock gate refreshes when control begins.
- Release: binary stripped (5.1 → 2.8 MB), CFBundleVersion = UTC timestamp, log messages private, stable local signing.

- Simpler UI following the current HIG: the menu bar shows a short menu; settings are 4 toolbar tabs (General, Devices, Input, Diagnostics) with grouped forms. Linked against SDK 26.5 so macOS 26 uses Liquid Glass for standard controls.
- Keeps the link to the Mac you control awake (100 ms keepalive): real Mac mini ↔ iMac test showed 125–209 ms P95 on an idle Wi-Fi link vs 68 ms with traffic.
- A Mac that ignores a sync request (Native mode, paused, sync off) now says so instead of staying silent.
- Fewer false cursor-freeze reports: a freeze needs a catch-up jump.
- New `--peer-test` tool for testing against a real paired Mac.

## 0.1.0 — 2026-12-03

First build.

- Caps Lock Korean/English switching (every press, or tap/hold with adjustable threshold and optimistic switching), Shift+Caps toggles Caps Lock.
- Input-source sync between paired Macs with explicit targets and sequence numbers (works alongside Apple Universal Control without knowing its target).
- Native / Enhanced / Independent modes; Independent keyboard & mouse sharing with screen-edge switching, multi-display arrangement editor, per-device pointer profiles, key-up routing, emergency release ⌃⌥⌘⎋.
- Encrypted pairing (X25519/Ed25519, 6-digit SAS) and records (ChaCha20-Poly1305, replay protection); LAN-only connections; Bonjour + manual address.
- Heartbeat RTT/jitter/loss, automatic reconnection with backoff, recovery on wake/unlock/network change.
- Scroll correction (wheel vs trackpad), cursor-freeze detection with AWDL/load correlation, diagnostics with confirmed/likely/check findings and redacted export.
- Opt-in clipboard sync and consent-based file transfer with SHA-256 verification.
- Korean and English UI, light/dark, menu bar + 18-page settings.
- Universal binary (arm64 + x86_64), macOS 12.4+, ad-hoc signed DMG. Not notarized.
