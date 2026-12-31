# UC Fix user guide

UC Fix is an unofficial menu bar utility that diagnoses and corrects input-source, latency and connection problems around Apple Universal Control.

## Install

1. Open `UC Fix 0.1.1.dmg` and drag `UC Fix.app` to Applications.
2. This build is not notarized: the first time, Control-click the app in Finder › **Open**.
3. Install it on every Mac you use together (same network).

## Modes

| Mode | What it does |
|---|---|
| **Native** | Leaves Universal Control alone and only diagnoses. Input is never changed. |
| **Enhanced** | Keeps Universal Control and adds Caps Lock Korean/English switching, input-source sync between Macs and scroll correction. |
| **Independent** | UC Fix shares keyboard and mouse itself (encrypted) instead of Universal Control. You must turn Universal Control off first. |

Switch from the menu bar icon › Mode, or at the top of Settings › **General**. Settings has four tabs: **General · Devices · Input · Diagnostics**.

## First setup: Caps Lock switching

1. Settings › **General** › Permissions: allow **Input Monitoring** (to see the Caps Lock key). Enhanced/Independent features also need **Accessibility**.
2. System Settings › Keyboard › Input Sources › Edit: **turn off “Use Caps Lock to switch to and from ABC”** so macOS doesn't switch a second time.
3. In **General** › Korean/English, pick a Caps Lock behavior (or use “Caps Lock Switches Korean/English” in the menu bar): every press switches; tap switches / hold turns on Caps Lock (hold time 200–800 ms); or macOS default (no change).
4. Shift + Caps Lock always toggles Caps Lock. While Caps Lock is on, a tap turns it off without switching.

## Same input source on several Macs

1. Run UC Fix on both Macs.
2. On one Mac: **Devices** tab › **Add Mac…** › **Pair** next to the Mac found.
3. Both Macs show a 6-digit code. Confirm on both **only if the codes match**.
4. Turn on “Keep the same input source on paired Macs” in **General**. **Both Macs must be in Enhanced mode.**

Caps Lock on the keyboard Mac now makes every paired Mac select the same target (Korean or English) — no need to know which Mac Universal Control is driving, and repeated messages can't flip it twice. Menu and Control-Space changes follow too.

If Bonjour is blocked (some VPNs), use **Add Mac… › Connect by address** with `192.168.0.10:port` (the other Mac shows its port in the same sheet).

## Independent mode

1. Turn off Universal Control on every Mac (System Settings › Displays › Advanced).
2. In **General**, choose **Independent** and confirm “It's Off — Use Independent”.
3. In **Devices** › Arrangement, drag the other Mac to a side (it snaps), or use the Left/Right/Above/Below buttons.
4. Push the pointer past that edge to control the other Mac; push back to return. Hops are blocked while a mouse button is held.
5. **Input** tab: pointer speed per Mac. While you control another Mac, UC Fix keeps the link awake so Wi-Fi power saving doesn't delay the first input.

The menu bar icon shows ⇄ while you control another Mac.

## Emergency release

**⌃⌥⌘⎋** or menu › Release All Input: returns control to this Mac, releases held keys/buttons on all Macs, pauses UC Fix. Resume from the menu.

If UC Fix quits or the link drops, every Mac keeps working with its own keyboard and mouse; keys held on the other Mac are released within the 4 s timeout.

## Clipboard and files

- **Clipboard** (off by default): text, rich text, HTML and images up to 900 KB. Items marked as passwords by password managers are never read. Use either this or Apple's Universal Clipboard, not both.
- **Files**: the receiver turns on “Receive files” in **Input**. Sender: **Input** › **Send File…** → receiver approves → saved to `Downloads/UC Fix` after the SHA-256 matches.

## Diagnostics

Findings are labeled **Confirmed** (measured here), **Likely** (correlated, not proven) or **Check** (can't be measured here). For mouse stutter, keep “Measure cursor freezes” on (Diagnostics tab), use the Mac normally, then check again. **Export Report…** writes a redacted JSON (no names, paths or addresses; typing is never recorded).

Times between Macs on the Diagnostics tab are **UC Fix's own link**, not Apple Universal Control's latency (apps can't read that).

## Troubleshooting

| Symptom | Fix |
|---|---|
| Caps Lock doesn't switch | Input Monitoring granted? Mode Enhanced/Independent? Policy not "macOS default"? |
| Switches twice | Turn off the macOS Caps Lock ABC setting; quit other switchers (e.g. FOCD) |
| Other Mac not found | UC Fix 0.1.6+ open on both, Wi-Fi on (no shared network needed); allow UC Fix under Privacy & Security › Local Network; pause VPN; connect by address |
| Keys typed twice in Independent mode | Universal Control is still on |
| Permissions lost after an update | Ad-hoc build limitation: remove UC Fix from the permission lists and allow again |
| Universal Control itself drops | Toggle it in Display settings, toggle Wi-Fi/Bluetooth on both Macs, check same Apple Account and Handoff, sign out/in |

## Uninstall

Quit and trash the app. Leftovers: `~/Library/Application Support/UC Fix`, Keychain items `app.ucfix.UCFix`, and on macOS 12 `~/Library/LaunchAgents/app.ucfix.UCFix.plist`.
