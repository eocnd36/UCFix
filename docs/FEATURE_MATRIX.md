# Feature matrix

Status values: **Implemented & Verified** (V) · **Implemented & Unverified** (U) · **Partially Implemented** (P) · **Blocked by OS Restrictions** (OS) · **Blocked by Environment** (ENV) · **Not Implemented** (N).

"Verified" means a test ran on real code: unit tests (Core logic), or a real-system self-test on this Mac (macOS 26.5.1, arm64). Anything that needs two Macs, a key press by a person, Intel, or macOS 12–15 is U at best. Supported OS for every row: 12.4+ (deployment target), verified only on 26.5.1. Test names refer to `Tests/UCFixCoreTests`.

## Core questions (§24)

| Question | Answer |
|---|---|
| Does Caps Lock Korean/English switching work? | The switching engine is **verified** against the real TIS API (20/20 explicit toggles, median ~1.5 ms). The physical-key path (IOHID) and the cross-Mac path over Universal Control are **unverified** (need a person and a second Mac). |
| Are characters lost right after switching? | UC Fix switches with an explicit target and verifies before returning; it never re-types keys. Whether the *first* key after a switch lands in the new language must be checked by typing (TEST_PLAN §2.1) — **unverified**. |
| Can mouse stutter causes be diagnosed? | Freezes are **measured** (unit-tested detector) and correlated with AWDL, load, Wi-Fi band/DFS, RTT/jitter; causes are reported as "likely", not proven. Live run with real mouse input: **unverified** (no display/input during tests). |
| Does Independent mode reduce input latency? | Not measured (needs two Macs). Own-path cost measured: 8 µs encrypt+decrypt+decode (debug), 0.25 ms loopback RTT. **Unverified** end to end. |
| Are duplicate and stuck keys prevented? | **Verified** in logic (dedupe, orphan drop, release-all, key-up routing, release on link loss over real TCP). On-screen effect between two Macs **unverified**. |
| Can each Mac still be used if the link drops? | By design (tap dies with the app; receiver releases on disconnect — verified over loopback). **Partially verified.** |
| Runs on different macOS versions? | Builds for 12.0+, universal; macOS-13 API weak-linked. **Verified running** on 26.5.1 (Apple silicon) and 12.7.6 (Intel), connected to each other. 13–15 unverified. |
| Does UC Fix add input latency? | Idle CPU 0.60 %, memory 18 MB measured. Per-event tap cost not measured here (no input device events during the run); shown live in the app. |
| Is privacy protected? | **Verified** for redaction and no-content logging (code + unit test); clipboard/file opt-in, Secure Input respected. |
| Does it build into a runnable app? | **Verified**: universal `.app` + `.dmg`, launched and stayed running. Not notarized (ENV). |

## Problems from §3

| ID | Problem | Status | Where / how | Notes |
|---|---|---|---|---|
| PTR-01 | Pointer move latency | P | Independent transport; diagnostics (RTT, jitter, freezes) | UC's own latency unreadable (OS) |
| PTR-02..05 | Periodic stutter, momentary stop, freezing, teleport | P | `StutterDetector` (gap + jump), correlation in `DiagnosticAnalyzer` | Diagnosis only for UC; own link may use AWDL since 0.1.6 |
| PTR-06 | Irregular movement | P | Linear pointer profile, no smoothing | |
| PTR-07 | Lost mouse input | U | Ordered TCP; buttons never merged | |
| PTR-08/09 | Click latency / missed clicks | U | Buttons flush pending move, ordered | |
| PTR-10 | Double-click recognition | U | Click count forwarded from source event | |
| PTR-11..13 | Sensitivity/acceleration mismatch | P | Mismatch shown (`mouseScaling` exchange, `Compatibility.check`); per-device profile in Independent | System settings not changed |
| PTR-14 | Extra mouse buttons | U | Button index 0–31 forwarded | |
| PTR-15 | Cursor not returning | U | World geometry crossing back to local (unit-tested), emergency key | |
| PTR-16 | Screen-edge crossing errors | V (logic) | `crossing` with min push, `EdgeResistance`, `snap` — tests | |
| PTR-17 | Drag released mid-way | P | Hop refused while a button is held | Cross-Mac drag N |
| PTR-18 | Stuck mouse button | V (logic) | `KeyStateTracker` buttons, release-all | |
| PTR-19 | HiDPI / high refresh mismatch | U | Point-space coordinates; scales exchanged | |
| PTR-20 | Multi-monitor coordinates | V (logic) | `ScreenWorld`, `clamp` gaps — tests | |
| KEY-01..03 | Keyboard latency / loss / duplication | P | Ordered encrypted TCP, input priority, dedupe; latency diagnosis | UC's own path OS |
| KEY-04 | Repeat errors | V (logic) | Repeat flag forwarded; repeat-without-down dropped | |
| KEY-05 | Key order | V | Order preserved over real TCP (self-test) | |
| KEY-06 | Key keeps repeating after release | V (logic) | Release on disconnect/timeout | |
| KEY-07/08 | Keyboard and mouse targeting different Macs | P | Independent: single control target, `KeyRouter`; Enhanced: explicit-target sync avoids needing the target | UC targeting OS |
| KEY-09..12 | Shift/Control/Option/Command stuck | V (logic) / U | `ModifierFlags`, release-all, `clearStuckModifiers` on wake/emergency | On-screen U |
| KEY-13 | Fn / Globe | P | Fn flag forwarded | Globe system actions OS |
| KEY-14 | Function keys | U | Virtual key codes | |
| KEY-15 | Media keys | U | NX_SYSDEFINED subtype 8 forwarded | |
| KEY-16 | Shortcut forwarding | U | Keys + flags forwarded; ⌃⌥⌘⎋ reserved | |
| KEY-17/18 | Layout mismatch, ANSI/ISO/JIS | U | Virtual key codes; receiver's layout applies | |
| KEY-19 | Built-in vs external keyboard | U | IOHID physical filter treats both as physical | |
| KEY-20 | Conflicts with keyboard utilities | P | Detection (UCF-701) | |
| IME-01..03 | Caps Lock switching impossible / slow / short press fails | V (engine) / U (key) | `CapsLockEngine` (tests), `LanguageEngine` + TIS (self-test), `CapsLockHID` | |
| IME-04 | Long press Caps Lock | V (logic) / U | Hold threshold, revert + Caps on | |
| IME-05/06 | First letter lost / typed in old language | U | Switch verified before returning; optimistic switch on key-down | Needs typing test |
| IME-07 | Input source mismatch between Macs | V (logic) / U | Explicit target + sequence + resync on connect (lower ID pushes) | |
| IME-08 | Reset after moving screens | U | Sync keeps all Macs on the same target | |
| IME-09 | Caps Lock LED mismatch | U | `IOHIDSetModifierLockState` + 30/120 ms re-assert; virtual (UC) press only fixes lock state | |
| IME-10/11 | Korean composition during screen move / switch | P | No key buffering/re-typing; composition handled by the IME as with the menu | Documented |
| IME-12 | Duplicate toggle handling | V | Explicit targets; duplicate remote request no-op (self-test) | |
| IME-13 | Globe-key switching | P | Followed via TIS change notification + sync | Globe press itself not intercepted |
| IME-14 | Control+Space compatibility | U | Followed via TIS notification | |
| IME-15 | Custom switching shortcut | N | — | Use system shortcut; it syncs |
| IME-16/17 | 2-Set Korean, ABC/U.S. | V | Classification + preference (tests, real TIS) | |
| IME-18 | Japanese/Chinese/others | P | Classified; Caps from them goes to Korean; sync maps by language | No third-language Caps shortcut |
| IME-19 | Tap/hold policy, user-selectable | V (logic) | Three policies, threshold, optimistic option | |
| SCR-01..04 | Scroll speed/direction/acceleration/latency | P | `ScrollProfile` (wheel vs continuous) in Enhanced/Independent | |
| SCR-05/06 | Smooth / momentum scrolling | U | Phases and momentum forwarded; continuous untouched unless scaled | |
| SCR-07/08 | Horizontal / precise scroll | U | Axis 2, point deltas | |
| SCR-09..11 | Magic Mouse / Trackpad / third-party mice | U | Continuous vs line handling | |
| SCR-12 | Multi-touch gestures | OS | — | KNOWN_LIMITATIONS |
| SCR-13 | Conflicts with Logi/BTT/LinearMouse/Mos/Karabiner | P | Detection + guidance | |
| NET-01 | Random disconnects | P | Heartbeat, timeout, backoff for UC Fix links | UC OS |
| NET-02 | Auto-reconnect failure | V (logic) / U | `Backoff` tests, loopback retry self-test, `recoverNow` | |
| NET-03 | Slow initial connection | U | Bonjour + direct dial, 5 s connect timeout | |
| NET-04 | Discovery failure | U | Bonjour + manual address | |
| NET-05..09 | After sleep / unlock / login / network change / Wi-Fi rejoin | U | `SystemMonitor` hooks → `recover` | Login = app start |
| NET-10 | VPN | P | Detection (UCF-504), manual address | |
| NET-11 | Firewall | P | Listener state shown; guidance | |
| NET-12/13 | Bluetooth / Wi-Fi channel interference | P | 2.4 GHz and DFS findings | |
| NET-14 | AWDL latency | P | awdl0 state, freeze correlation; own link may use P2P since 0.1.6 | Never modified (by requirement) |
| NET-15 | Arrangement reset | P | Independent arrangement persisted in config | UC arrangement OS |
| NET-16 | Not recovering until reboot | P | Recovery guide | UC OS |
| NET-17 | Degraded after OS update | P | Compatibility checks per peer | |
| NET-18 | Conflicts with several Macs | U | One link per peer, deterministic tie-break | |
| NET-19 | Conflict with UC process | P | Independent gate + UCF-201 | |
| CLP-01..03 | Copy/paste failure, delay, missing | U | `ClipboardService` 0.5 s poll | |
| CLP-04 | Infinite sync loop | V | `ClipboardSync` echo prevention test | |
| CLP-05 | Rich text loss | U | RTF + HTML forwarded | |
| CLP-06 | Images | U | PNG (TIFF converted) | |
| CLP-07 | Large clipboard | P | 900 KiB limit, counted | Chunked path N |
| CLP-08 | File drag and drop | N | — | Use file transfer |
| CLP-09/10 | Transfer failure / freeze during transfer | U | One bulk chunk in flight, off-main hashing | |
| CLP-11 | Integrity check | V | `FileAssembler` SHA-256 test | |
| CLP-12 | Consent-based transfer | U | Accept dialog per file | |

## Modules, modes and system features (§4–§18)

| ID | Feature | Status | Where | Verification |
|---|---|---|---|---|
| ARC-01 | 21 modules, testable seams | V | ARCHITECTURE.md | 44 tests |
| MOD-NAT | Native mode (diagnose only) | V | `AppModel.restartTap` (listen-only) | App run |
| MOD-ENH | Enhanced mode | U | Caps, sync, scroll | Needs input |
| MOD-IND | Independent mode | U | `InputPipeline`, `Injector` | Needs two Macs |
| MOD-GATE | No double input with UC; user must turn UC off | V (UI) | Gate toggle + UCF-201 | Render |
| INP-01 | Event typing/analysis, ordering, dedupe | V (logic) | Core | tests |
| INP-02 | Own-event re-processing / loop prevention | U | `eventSourceUserData` marker | |
| INP-03 | Release on disconnect | V | self-test | loopback |
| INP-04 | Processing latency measurement | U | `EventTap.Stats` | no events here |
| INP-05 | Tap disabled → safe recovery | U | callback re-enables, counts | |
| INP-06 | Secure Input → stop | U | Injector gate, UCF-105 | |
| INP-07 | Emergency hotkey ⌃⌥⌘⎋ | U | `InputPipeline.process` | |
| INP-08 | No guessing of missed keys | V | design, code review | |
| LNG-01..13 | Language engine items (§7) | V (logic + TIS) / U (HID, cross-Mac) | `LanguageEngine`, `CapsLockEngine` | tests + self-test |
| MSE-01..13 | Mouse/scroll correction (§8) | P | Profiles, scroll, geometry | tests |
| NETE-01 | Bonjour discovery | V | `PeerManager.startBrowser` | Mac mini ↔ iMac (`--peer-test`) |
| NETE-02 | Manual IP, IPv4/IPv6 | V (IPv4 loopback) | `connect(host:port:)` | self-test |
| NETE-03 | Wi-Fi/Ethernet, interface change | U | NWPathMonitor | |
| NETE-04 | RTT / jitter / loss | V | `LinkStats` tests + loopback + real LAN | median 6 ms / P95 68 ms with traffic |
| NETE-05 | Heartbeat, timeout, reconnect | V (logic) / U | | |
| NETE-06 | Version + capability negotiation | V | handshake tests | |
| NETE-07 | Sequences, priorities, congestion (coalescing) | V | scheduler/coalescer tests, self-test Σdx | |
| AWD-01 | AWDL/network diagnosis without changing settings | U | `SystemMonitor`, findings | awdl0 read verified |
| AWD-02 | Correlation network ↔ input | P | Freeze correlation with AWDL/load | RTT correlation N |
| REC-01..14 | Recovery engine | P | Backoff, sleep/lock/network hooks, manual button, guide | UC process control OS |
| CMP-01 | 12.4 → latest, availability checks | P | weak link, LaunchAgent fallback | only 26.5 run |
| CMP-02 | Device/OS compatibility profiles | V (logic) | `Compatibility` tests | |
| CMP-03 | Intel + Apple Silicon | P | universal binary | Runs/connects on Intel iMac (macOS 12.7.6); input features there unverified |
| SEC-01..14 | Encryption, pairing, mutual auth, trust list, Keychain, replay, validation, LAN scope, indicator, stop | V (protocol) / U (UI flows) | SECURITY.md | tests |
| SEC-15 | No logging of input content | V | code + redactor test | |
| PRM-01..03 | Accessibility / Input Monitoring / Local Network handling, no crash when denied | V (status), U (denied flow) | `Permissions`, findings | |
| UI-01 | Menu bar menu: status, mode, Caps Lock toggle, pause, release all, reconnect, settings, quit | V | `menuNeedsUpdate` | App run |
| UI-02 | Settings, simplified to 4 toolbar tabs (General, Devices, Input, Diagnostics) per HIG | V | `UI/Settings.swift` | 8 renders |
| UI-03 | Dashboard: measured values or "No data" | V | render | |
| UI-04 | Layout editor (drag, snap, buttons, target highlight) | U | `LayoutEditor` | no displays here |
| UI-05 | Light/Dark, accent color, SF Symbols | V | renders | |
| UI-06 | Korean + English | V | l10n check | |
| UI-07 | Keyboard access / VoiceOver | P | labels/values on custom views, standard controls; layout buttons as drag alternative | Not audited with VoiceOver |
| PRF-01 | Idle CPU < 1 % | V | 0.60 % | 120 s |
| PRF-02 | Idle memory < 50 MB | V | 18.3 MB footprint | |
| PRF-03 | Own processing < 1 ms | P | 8 µs crypto path; tap path unmeasured here | |
| PRF-04 | Bounded queues/logs | V | `SampleWindow`, 500-entry log, 4096 frame cap | code + tests |
| PRF-05 | 24 h stability | ENV | — | Not run |
| DIA-01..15 | Diagnostics checks, graphs, history, export, redaction, 3-way classification | V (logic/render) / P (graphs: RTT/CPU sparklines, no jitter graph) | | |
| UPD-01 | Login item | U | `LoginItem` | |
| UPD-02 | Settings persistence, export/import, migration | V (migration test) / U (panels) | | |
| UPD-03 | Update check + verification + safe failure | V | `UpdateService`, `UpdateVerifier` | unit tests (rollback, relabel, OS gate, tamper) + `--check-updates` against the real GitHub feed |
| DST-01 | Universal .app + .dmg + checksum | V | dist/ | |
| DST-02 | Developer ID signing + notarization | ENV | scripts/notarize.sh, CI job | no certificate/Xcode |
| TST-UI | XCUITest | ENV | Replaced by offscreen page rendering | no Xcode |
