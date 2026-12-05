# Known limitations

## Blocked by OS restrictions (no public API)

| Item | Why | What UC Fix does instead |
|---|---|---|
| Reading Universal Control's current target Mac, arrangement, connection state or latency | Not exposed | Explicit-target input-source sync works without knowing the target; diagnostics label UC Fix's own RTT as *not* Universal Control latency |
| Turning Universal Control on/off, restarting its connection | No API; killing system processes is out of scope | Guides the user to Display settings; Independent mode gated on user confirmation |
| Fixing Universal Control's internal stutter/drops | Closed protocol | Measures freezes and correlates with AWDL/load/Wi-Fi; Independent mode as an alternative transport |
| Multi-touch gestures (swipes between spaces, pinch, rotate, force click) in Independent mode | Gesture events can't be synthesized with public APIs | Scroll with phases/momentum is forwarded; gestures stay on the local Mac |
| Globe-key system actions (emoji picker, dictation) on a remote Mac | Same | Globe works as a modifier (Fn flag) |
| Disabling AWDL | Requires root and breaks AirDrop/Universal Control | Reported only, never changed |
| Changing system pointer acceleration | Would modify system settings | Shown side by side; Independent mode has its own per-device profile |
| Typing into Secure Input fields / lock screen remotely | Deliberately not bypassed | Blocked and counted |

## Implementation limits (v0.1)

- **Clipboard** max 900 KiB per item (sent in one frame); larger images are skipped and counted. Use file transfer for big data.
- **File drag-and-drop between Macs** is not implemented; files are sent via "Choose File…" with approval on the receiver.
- **Hiding the local cursor** while controlling another Mac is not implemented; it stays frozen at the screen edge.
- Only one transport (TCP). A lost TCP segment delays later events (head-of-line), mitigated by pointer coalescing; no UDP/QUIC path yet.
- The other Mac's own mouse movement while it is being controlled is not arbitrated.
- Dragging across Macs is blocked (a hop is refused while a button is held) to avoid stuck buttons.
- Event-history messages are English only; UI strings are Korean/English.
- Korean IME composition: switching input source while a syllable is being composed commits/drops it the same way the macOS menu does; UC Fix does not buffer or re-type keys.
- The "Use Caps Lock to switch to and from ABC" system setting can't be read reliably. UC Fix detects it from behavior (macOS switching back right after a Caps Lock press), keeps its own choice and shows UCF-301; the input source may flicker for a few ms until the setting is turned off.
- Without a Developer ID (Team ID), the Keychain asks once after every new build/update (its partition list is per build hash). Builds signed with the local certificate keep Accessibility/Input Monitoring; ad-hoc builds lose those too. A pending Keychain prompt no longer blocks the app, but paired Macs connect only after it is allowed.
- Updates are announced, not installed: the verified DMG opens and the user replaces the app (by design). Apps 0.1.3 and older have no update check and must be updated manually once.
- The update check trusts GitHub to serve the latest release; GitHub can withhold an update (freeze) but can't make the app accept an unsigned, altered or older one.
- The LayoutEditor shows nothing for a Mac with no active display (e.g. headless or display asleep), with a message saying so.

## Environment limits for this build

- Only one Mac (macOS 26.5.1, Apple Silicon) was available: anything needing two Macs, an Intel Mac or older macOS is **unverified** (see TEST_RESULTS.md).
- No Xcode (Command Line Tools only): no XCUITest; UI checked by offscreen rendering of every page instead. `notarytool`/`stapler` need Xcode.
- No Apple Developer ID: the app and DMG are ad-hoc signed and **not notarized**.
