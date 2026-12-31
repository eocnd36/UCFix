# Research notes

Collected 2026-12-02 before implementation. "Verified" means checked directly (source code read, API called on this Mac, or GitHub API queried); everything else is cited, not assumed.

## 1. Apple Universal Control — official facts

Source: Apple Support, *Universal Control: Use a single keyboard and mouse between Mac and iPad* — https://support.apple.com/en-us/102459 ; Mac User Guide — https://support.apple.com/guide/mac-help/keyboard-mouse-control-mac-ipad-mchl412faecf/mac ; Continuity requirements — https://support.apple.com/en-us/108046

- Mac requires **macOS Monterey 12.4 or later** (iPad: iPadOS 15.4+). One Mac plus up to two other Macs/iPads.
- Same Apple Account with two-factor authentication; devices within ~10 m; **Bluetooth, Wi-Fi and Handoff on**; the Mac must not be sharing its internet connection.
- MDM can disable Universal Control (Apple deployment guide, macOS 13+).
- **No public API** exists to read Universal Control's state, current target device, arrangement, or latency, or to enable/disable it. This drives the whole design (see §6).

Verified on this Mac (macOS 26.5.1, arm64): the agent runs as `/System/Library/CoreServices/UniversalControl.app/Contents/MacOS/UniversalControl`; the preferences domain `com.apple.universalcontrol` is not readable as a normal defaults domain. UC Fix therefore only *reports* whether the process runs (a hint), never infers the feature state from it.

## 2. User-reported problems (anecdotal, not treated as confirmed bugs)

- Caps Lock reaches the second Mac but does not switch the input language there (Monterey): https://discussions.apple.com/thread/253958880 ; same on Ventura: https://discussions.apple.com/thread/254700984
- Caps Lock through Universal Control produces alternating case on iPad: https://discussions.apple.com/thread/254765103
- Cursor freezes / keyboard lag with an M2 Mac mini: https://discussions-jp-prz.apple.com/en/thread/254595838
- Pointer stutter after Sonoma: https://forums.macrumors.com/threads/universal-control-stuttering.2405080 ; choppy tracking: https://forums.macrumors.com/threads/universal-control-extremely-laggy.2378019
- Breakage after Sequoia 15.0, lock-ups, recovery by toggling the feature: https://discussions-kr-prz.apple.com/thread/255764738
- Random disconnects between MacBooks: https://discussions-jp-prz.apple.com/thread/256158347

Reddit threads did not surface in the searches used; no Reddit claims are relied upon. None of these reports proves a cause; UC Fix reports *measured* symptoms and *correlations*.

## 3. Reference projects (verified via GitHub API on 2026-12-02 and by reading source)

| Project | License | Last push | What we learned | Code reused |
|---|---|---|---|---|
| [feelgom/universal-control-helper](https://github.com/feelgom/universal-control-helper) | MIT | 2026-10-25 | Detects the **physical** Caps Lock with IOHIDManager on the keyboard Mac and relays it to the target Mac. Filters HID devices whose product contains "Universal Control" or transport "virtual" — i.e. on the target Mac, Universal Control delivers keys through a virtual HID keyboard. Syncs ABC/2-Set state both ways. Its pairing code is *not* encryption (README says so). | None (ideas only) |
| [GST-Main/FOCD](https://github.com/GST-Main/FOCD) | **No license file** | 2025-11-12 | Caps Lock → TISSelectInputSource from an IOHID callback; resets the lock state with `IOHIDSetModifierLockState`; Shift+Caps toggles Caps Lock; notes on macOS 15.2 behavior change and that with Universal Control the switch happens on the keyboard Mac even when the iPad has focus. | **None** — no license means all rights reserved |
| [james-howard/AWDLControl](https://github.com/james-howard/AWDLControl) | MIT | 2026-10-29 | AWDL causes Wi-Fi latency spikes; `ifconfig awdl0 down` needs root and recent macOS brings it back up, so they ship a privileged SMAppService daemon. | None. UC Fix deliberately does **not** touch AWDL (requirement §10). |
| [deskflow/deskflow](https://github.com/deskflow/deskflow) | GPL-2.0 | 2026-12-01 (v1.27.0) | Mature software KVM (Synergy lineage): screen-edge switching, clipboard, TLS. | None — GPL-2.0 is incompatible with shipping UC Fix under MIT; architecture ideas only. |
| [pqrs-org/Karabiner-Elements](https://github.com/pqrs-org/Karabiner-Elements) | Unlicense | 2026-12-02 (v17.0.0) | Uses a DriverKit virtual HID device for remapping. That needs a system extension and user approval; UC Fix stays with event taps and IOHID input only. Listed as a potential conflict in diagnostics. | None |

All five projects exist and are maintained (FOCD's last push is ~1 year old).

## 4. API verification (on this Mac, macOS 26.5.1 / SDK 26.5, deployment target 12.0)

| API | Availability | Used for | Result |
|---|---|---|---|
| `TISCopyCurrentKeyboardInputSource`, `TISCreateInputSourceList`, `TISSelectInputSource`, `kTISNotifySelectedKeyboardInputSourceChanged` | 10.5+ | Language engine | **Verified**: 20 explicit toggles ABC↔2-Set Korean all verified, median 1.4–1.5 ms (`--selftest-tis`) |
| `IOHIDManager` + input value matching | 10.5+ | Physical/virtual Caps Lock down/up | Compiles, permission-gated; physical key press needs a human (unverified automatically) |
| `IOHIDGetModifierLockState` / `IOHIDSetModifierLockState` | 10.x+ (IOKit) | Undo/force Caps Lock state | Compiles; behavior on key press unverified automatically |
| `IOHIDCheckAccess` / `IOHIDRequestAccess` | 10.15+ | Input Monitoring status | Works |
| `AXIsProcessTrusted(WithOptions)` | 10.9+ | Accessibility status | Works |
| `CGEvent.tapCreate` (listenOnly / defaultTap), `tapDisabledByTimeout` | 10.4+ | Event processing | Listen-only tap created in Native mode during render runs |
| `CGEventPost`, `eventSourceUserData` | 10.4+ | Injection + loop marker | Compiles; injection needs a second Mac to verify end-to-end |
| `CGAssociateMouseAndMouseCursorPosition`, `CGWarpMouseCursorPosition` | 10.0+ | Freezing local cursor while controlling another Mac | Unverified (needs two Macs) |
| `IsSecureEventInputEnabled` (Carbon) | 10.3+ | Secure Input detection | Works |
| `CGSessionCopyCurrentDictionary` | 10.3+ | Lock state. Key `CGSSessionScreenIsLocked` is widely used but not formally documented → treated as best effort together with `NSWorkspace` session notifications | Works |
| Network.framework `NWListener`/`NWConnection`/`NWBrowser`, `NWTXTRecord` | 10.14 / 10.15+ | Transport, Bonjour | **Verified** over loopback (`--selftest-network`) |
| `SMAppService.mainApp` | **13.0+** | Login item | Weak-linked (`nm` shows `weak external _OBJC_CLASS_$_SMAppService`); macOS 12 uses a per-user LaunchAgent |
| CryptoKit (Curve25519, ChaChaPoly, HKDF) | 10.15+ | Security | Unit-tested |
| CoreWLAN `CWWiFiClient` | 10.10+ | Channel/RSSI (may need Location Services on 14+) | Works when readable; otherwise "No data" |
| `getifaddrs` flags on `awdl0` | POSIX | AWDL up/down | Works (awdl0 reported active on this Mac) |

## 5. Transport choice

| Option | Pros | Cons | Decision |
|---|---|---|---|
| UDP for pointer, TCP for keys | No head-of-line blocking for moves | Two channels to secure, NAT/firewall handling, custom loss handling for buttons | Not chosen for v0.1 |
| QUIC (Network.framework, macOS 12+) | Streams avoid HOL | Requires TLS identities/certs; heavier | Possible later |
| **TCP (Nagle off) + priority scheduler + pointer coalescing** | One encrypted ordered stream; keys can't be lost or reordered; simple | A lost segment delays everything behind it (HOL) | **Chosen.** On a LAN, loss is rare; moves are merged rather than queued, bulk data is sent one 64 KB chunk at a time behind input |

`includePeerToPeer = true` (since 0.1.6): UC Fix is also found over AWDL, like Universal Control, when two Macs share no network. Before, such Macs never appeared. Trade-off: AWDL can add Wi-Fi latency spikes; the system chooses the interface.

## 6. Design consequences

1. **Which Mac is Universal Control driving?** Not observable. So the keyboard Mac computes an explicit target language and *every* paired Mac selects exactly that source. No guessing, and duplicate messages are idempotent.
2. On the target Mac, Caps Lock arrives via Universal Control's virtual HID keyboard (from universal-control-helper's device filter). UC Fix there only fixes the Caps Lock lock state and lets the keyboard Mac decide the language.
3. Universal Control can't be disabled programmatically → Independent mode is locked behind an explicit user confirmation, and diagnostics warn when the process is still running.
4. AWDL is reported, correlated with freezes, never modified.
