# Architecture

Two Swift targets plus tests:

- **UCFixCore** — pure logic, no AppKit/CoreGraphics. Every state machine, codec, crypto and geometry routine lives here and is unit-tested.
- **UCFix** — the macOS app: system adapters (event tap, IOHID, TIS, Network.framework, Keychain), engines that wire Core to the system, and the UI.

System APIs are behind small seams so Core can be tested with fakes (`InputSourceSystem` protocol → `TISInputSources` in the app, `FakeTIS` in tests; `SecureSession` is transport-agnostic and is tested by pumping bytes between two instances).

## Module map (requirement §4 → code)

| # | Module | Where |
|---|---|---|
| 1 | Application Core | `UCFix/AppModel.swift` (owns engines, applies config, publishes measured state), `main.swift` |
| 2 | Input Engine | `UCFix/System/EventTap.swift` (dedicated thread + run loop), `UCFix/Engines/InputPipeline.swift` |
| 3 | Keyboard Engine | `Core/InputState.swift` (`KeyStateTracker`, `KeyRouter`, `ModifierFlags`), `UCFix/System/Injector.swift` |
| 4 | Pointer Engine | `Core/Pointer.swift` (`ScreenWorld`, `PointerCoalescer`, `PointerProfile`, `EdgeResistance`) |
| 5 | Language Engine | `Core/LanguageEngine.swift`, `Core/InputState.swift` (`CapsLockEngine`), `UCFix/System/InputSources.swift`, `UCFix/System/CapsLockHID.swift` |
| 6 | Scroll Engine | `Core/Metrics.swift` (`ScrollProfile`), applied in `InputPipeline` |
| 7 | Network Engine | `Core/Wire.swift`, `Core/Message.swift`, `UCFix/Network/PeerManager.swift` |
| 8 | Device Discovery | `PeerManager` (NWBrowser/NWListener Bonjour `_ucfix._tcp`, manual address) |
| 9 | Connection Manager | `PeerManager` (`PeerLink`, single link per peer, heartbeats, timeouts) |
| 10 | Recovery Engine | `Core/Metrics.swift` (`Backoff`), `PeerManager.recoverNow/scheduleReconnect`, `AppModel.wireSystem` (sleep/wake/lock/network) |
| 11 | Compatibility Engine | `Core/Config.swift` (`OSVersion`, `Feature`, `Compatibility.check`) |
| 12 | Clipboard Engine | `Core/Transfer.swift` (`ClipboardSync`), `UCFix/Engines/Services.swift` (`ClipboardService`) |
| 13 | File Transfer Engine | `Core/Transfer.swift` (`FileAssembler`, `FileNames`, `FileDigest`), `Services.swift` (`FileTransferService`) |
| 14 | Diagnostic Engine | `Core/Diagnostics.swift` (`DiagnosticAnalyzer`, `Redactor`, `StutterDetector`), `AppModel.snapshot/diagnosticReport` |
| 15 | Performance Monitor | `Core/Metrics.swift` (`SampleWindow`, `LinkStats`), `EventTap.Stats`, `SystemMonitor` CPU/memory |
| 16 | Security Engine | `Core/SecureSession.swift`, `PeerManager.isLocal`, `Injector` gates |
| 17 | Permission Manager | `UCFix/System/Permissions.swift` |
| 18 | Configuration Manager | `Core/Config.swift` (`AppConfig` + migration), `UCFix/Support.swift` (`ConfigStore`, `KeychainStore`) |
| 19 | User Interface | `UCFix/main.swift` (menu bar menu), `UCFix/UI/Settings.swift` (4 toolbar tabs), `UCFix/UI/LayoutEditor.swift` |
| 20 | Localization Manager | `L()` in `Support.swift`, `Resources/{en,ko}.lproj`, `scripts/gen-strings.py`, `scripts/l10n-keys.py` |
| 21 | Update Manager | `Core/Transfer.swift` (`UpdateVerifier`), `Services.swift` (`UpdateService`), `scripts/sign-update.swift` |

## Threads

| Thread / queue | Work | Never does |
|---|---|---|
| Event-tap thread (`app.ucfix.eventtap`, user-interactive) | `InputPipeline.process` — emergency key, stutter sampling, scroll correction, edge crossing, forwarding | Block, touch UI, call TIS |
| Network queue (`app.ucfix.net`, serial, user-interactive) | Sessions, framing, crypto, scheduling, **injection of received input** (`Injector` is confined here) | Wait on main |
| Main | UI, TIS (input sources), IOHID Caps Lock callbacks, clipboard, file I/O for transfers, sampling (2 s with the settings window on screen or a needed permission missing, else 30 s; UI diagnostics only computed while visible) | Heavy work on the input path |

Cross-thread state: `Locked<T>` (NSLock) for pipeline settings/control state, stutter context, injector gate and tap stats. Main may `queue.sync` onto the network queue for small reads; the network queue never waits for main, so no deadlock cycle exists.

## Mode behavior

| | Native | Enhanced | Independent |
|---|---|---|---|
| Event tap | listen-only, mouse moves (freeze measurement) | listen-only (mouse + emergency key; key only with Input Monitoring); active only for scroll correction | active: all input |
| Input changed | never | scroll (if enabled), Caps Lock | everything while another Mac has control |
| Caps Lock engine | off | per policy | per policy |
| Input source sync | off | per policy | per policy |
| Receiving remote input | blocked (gate) | blocked (gate) | allowed (paired, unlocked, key-downs blocked during Secure Input, key-ups always pass) |

## Input path (Independent, controlling Mac)

```
HID → WindowServer → CGEventTap (tap thread)
   ├─ ⌃⌥⌘⎋ → endControl + releaseAll + pause
   ├─ not controlling: mouseMoved crosses ScreenWorld edge? (no buttons held, edge resistance) → controlBegin, freeze cursor, swallow
   └─ controlling: swallow event, translate → Message
          pointer → PointerCoalescer (merge under backpressure) ┐
          key/button/scroll → flush pending move, enqueue      ├→ SendScheduler (input > control > bulk) → SecureSession.seal → NWConnection
          key-up → KeyRouter sends it where its key-down went  ┘
```

Receiving Mac: `NWConnection → FrameDecoder → SecureSession.open (counter check) → MessageCodec.decode (validation) → Injector` (gate: lock/pause/Secure Input; `KeyStateTracker` drops duplicates/orphans; posts with `eventSourceUserData` marker so its own tap ignores them).

## Failure handling

- Any decode/auth/counter error closes the link (fail closed); `onLinkClosed` ends control on the controller and `Injector.end` releases every held key/button/modifier on the receiver.
- Tap disabled by timeout/user input → re-enabled immediately and counted.
- Permission missing → feature off, app keeps running; sampling re-checks every 2 s while a needed permission is missing and rebuilds the tap/HID monitor when permissions change.
- App quits or crashes → the tap disappears with the process, so local input flows normally; the peer's heartbeat timeout (default 4 s) releases anything held there.
