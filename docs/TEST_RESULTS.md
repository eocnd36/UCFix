# Test results

Environment: one Mac, macOS 26.5.1 (25F80), Apple Silicon (arm64), Swift 6.3.2, Command Line Tools (no Xcode), macOS SDK 26.5. No active display was attached during the run (`CGGetActiveDisplayList` returned 0). Date: 2026-12-03.

**Compiling is not the same as working between two Macs.** Rows marked *Unverified* were not run.

## Automated

| Suite | Result |
|---|---|
| Unit/protocol tests (`swift test`, 44 tests) | **44/44 passed** |
| UI render after redesign, 4 tabs × light/dark | 8/8 rendered |
| Localization coverage (`scripts/l10n-keys.py`) | 216 keys (after redesign), 0 missing Korean, 0 missing English finding texts |
| Clean build, debug and release | 0 errors, 0 warnings |
| Universal app (`UNIVERSAL=1 scripts/build-app.sh`) | `x86_64 arm64`, `minos 12.0` both slices, `codesign --verify --strict` OK (ad-hoc) |
| DMG (`scripts/make-dmg.sh`) | `hdiutil verify` OK, SHA-256 written next to the DMG |
| UI render (before the redesign), 18 pages × light/dark | 36/36 rendered |
| Real network (`--selftest-network`, loopback TCP via Network.framework) | **PASS** — pairing with matching SAS; key/button order preserved; 300 pointer moves merged into 3 frames with Σdx = 300 and final x = 299; RTT median 0.249–0.257 ms, P95 0.27 ms, jitter 0.017 ms (n = 5); held Shift released on the receiver after disconnect |
| Real input-source switching (`--selftest-tis`) | **PASS** (two runs) — 20/20 explicit Korean↔English toggles verified by reading back the current source; duplicate remote request was a no-op; original source restored. Toggle+verify: median 1.39–1.53 ms, P95 1.82–3.02 ms, P99 6.7–46 ms, max 46 ms |

Bugs found and fixed by these tests: IPv6 `::` addresses not redacted in diagnostic reports; first network-path callback counted as a "network change" recovery; heartbeat test setup; Keychain access prompt when a differently-signed binary read the identity (render/test mode now uses an ephemeral identity and never touches the Keychain).

## Real two-Mac run (2026-12-03)

Mac mini (this Mac): macOS 26.5.1, Apple silicon, Ethernet. iMac: **macOS 12.7.6 Monterey, Intel x86_64**, running UC Fix 0.1.0 (the universal build) in Native mode. Paired by the user in the app. Tool: `UCFix --peer-test <s> [--interval <s>]` with the real Keychain identity.

| Check | Result |
|---|---|
| UC Fix runs on macOS 12.7.6 / Intel | **Verified** — the iMac advertised via Bonjour, completed the encrypted handshake (protocol v1, all 4 capabilities) and sent its device info |
| Bonjour discovery + reconnect with a stored pairing | **Verified** (connect 0.2–2.4 s) |
| Compatibility check | Reported `largeOSGap(26.5.1, 12.7.6)` as expected |
| Link RTT, heartbeat every 1 s (idle link) | median 5.2–68 ms · P95 125–209 ms · P99 179–218 ms · jitter 21–74 ms · loss 0 % (3 runs, n = 22–32) |
| Link RTT, ping every 50 ms (continuous traffic) | median **6.0 ms** · P95 68 ms · P99 81 ms · max 88 ms · jitter 12 ms · loss 0 % (n = 337) |
| Input-source sync to the iMac | **Not verified** — the iMac is in Native mode, and the 0.1.0 build there silently ignores requests. Fixed: the receiver now answers `applied=false` with its current source. Needs the new build + Enhanced mode on the iMac |
| ICMP ping to the iMac | blocked (iMac firewall); comparison not possible |

Findings and fixes from this run:
1. **Wi-Fi power save causes the first input after a pause to be late** (idle P95 up to 209 ms vs 68 ms with traffic). While this Mac controls another Mac, UC Fix now pings it every 100 ms (`PeerManager.keepWarm`); otherwise the 1 s heartbeat stays (battery). Effect on real input not yet measured.
2. Sync requests that a peer ignores were invisible to the sender → peer now replies "not applied".
3. Cursor-freeze detector counted slow/paused hand movement as freezes (13 in a few seconds during a render run). Now a freeze also needs a catch-up jump ≥ max(10 pt, 3 × the usual step); unit test added.

## Pre-release optimization pass (2026-12-03/04)

Release universal build on the Mac mini, Enhanced mode, connected to the iMac, settings window closed. The user was actively using the Mac during the before/after runs, so input-tap work is included in both.

| Metric | Before | After | Method |
|---|---|---|---|
| CPU, 120 s | 1.70 % | **0.60 %** | `ps -o time=` delta |
| Physical footprint at start | 16.4 MB | 16.0 MB | `vmmap --summary` |
| Threads | 7 | 6 | `top` |
| Idle wakeups | not comparable (method differed) | ≈ 0.4 /s | `top` IDLEW delta over 110 s |
| Binary (universal) | 5.08 MB | 2.76 MB | `strip -x` |
| Footprint after 4 h 14 m running (first fix set) | — | 22.0 MB (peak 23.4) from 16.0 | `vmmap`; leaks: 335 objects / 17.7 KB, all framework one-offs (NSXPCConnection cycle, TSMInputSource); TSMInputSource count unchanged after 11 input-source switches |
| Final build after review fixes | — | **not measured with networking**: the build waits for the user to answer the Keychain prompt (see below) | — |

Profile of the old build (20 s `sample`): `AppModel.sample` 40 ms (WindowServer lock query every 2 s, LaunchServices running-apps query every 10 s, Wi-Fi/process scans, findings), event-tap re-posting ~50 ms (Enhanced tap was active even without scroll correction), icon redraw 14 ms.

Keychain: the item's partition list is per-cdhash for builds without a Team ID, so each new non-Developer-ID build asks once. Before this pass the read ran on the main thread and the app hung (no menu bar icon) until answered; a denial could have led to a new device key overwriting the old one. Now the read is off the main thread (verified: main thread in `NSApplication run` while the read waits), and a denied read leaves the key untouched and keeps networking off.

## Performance (measured)

| Metric | Target | Measured | Method |
|---|---|---|---|
| Idle CPU (Native mode, after start) | < 1 % | **0.60 %** (0.90 % before moving process/Wi-Fi scans to every 10 s) | CPU time delta over 120 s via `ps -o time=` on the release universal app |
| Idle memory | < 50 MB | **18.3 MB** physical footprint (RSS 47.6 MB incl. shared frameworks) | `vmmap --summary` |
| Encrypt + decrypt + decode one pointer message | < 1 ms | median 8.3 µs, P95 9.5 µs, P99 10.2 µs, max 468 µs (n = 20 000, **debug build**) | `hotPathBenchmarks` |
| Key-state tracking per event | — | median 0.04 µs, P99 0.08 µs (debug) | `hotPathBenchmarks` |
| Event-tap processing per event | < 1 ms | **Not measured** — no physical input/display during the run. Shown live on the Performance page. | `EventTap.Stats` |
| Network input delivery between two Macs | minimal | **Not measured** (one Mac) | — |
| 24 h stability | stable | **Not run** | — |

## Feature checks requiring hardware — status

| Check | Status |
|---|---|
| Physical Caps Lock tap/hold via IOHID; LED/lock state | Unverified (needs a person pressing the key) |
| Caps Lock arriving through Universal Control's virtual keyboard on the target Mac | Unverified (needs two Macs) |
| Input-source sync between two Macs during Universal Control | Unverified |
| Independent mode edge crossing, injection, multi-display, scrolling, media keys | Unverified |
| Sleep/wake, lock/unlock, Wi-Fi change recovery | Unverified |
| Clipboard and file transfer between Macs | Unverified (logic unit-tested) |
| Intel Mac, macOS 12 | Runs and connects on macOS 12.7.6 Intel (iMac); input features there not exercised |
| macOS 13–15 | Unverified |
| Developer ID signing / notarization | Not possible here (no certificate, no Xcode) |

## Caps Lock on the Mac mini (0.1.2, 2026-12-05)

Reproduced with a TIS change watcher and the WindowServer HID log, user pressing Caps Lock on the Mac mini's USB keyboard (pointer on the Mac mini, Enhanced, switchOnly):
- 0.1.1: key-down → ABC after ~20 ms; key-up → back to 2-Set Korean ~15 ms later (macOS's own Caps Lock switching, setting key absent = on). Net: no change, every press.
- 0.1.2: macOS's key-up switch is reverted ~5 ms later; the user confirmed each press alternates Korean/English when typing.
- 44 unit tests, `scripts/test.sh` (network + TIS self tests, renders) pass. **Not verified:** the iMac (0.1.2 not installed there) and the guard for a peer's Caps press arriving via Universal Control.

## Lost notifications and reconnection (0.1.5, 2026-12-31)

Found in one day of real use of 0.1.4 on the Mac mini (macOS 26.5), from the unified log:
- Three presses in a row (14:41:13–14:41:16) selected Korean, macOS switched back to ABC ~100 ms later, and UC Fix did not react. Cause reproduced with a small background app: after its window was opened and closed, `DistributedNotificationCenter.suspended` is true and a source change made by another process was not delivered (0 of 8 on time); with `.deliverImmediately` 8 of 8 were.
- After a disconnect at 13:59:51 one dial failed (14:00:02) and none followed until a network change at 14:29. Dials that failed before the handshake had no device ID, so no retry was scheduled.
- In those presses the system set Caps Lock 75 ms after the key-down, later than UC Fix's last re-assert (30 ms).
- `--selftest-tis` and `--selftest-network` now cover the first two and fail without the fixes. **Not verified:** a physical key press with 0.1.5; the 75 ms case with macOS's own switching off (derived from the log).
