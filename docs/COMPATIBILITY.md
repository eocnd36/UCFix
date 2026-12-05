# Compatibility

## Targets

| | Value | Evidence |
|---|---|---|
| Minimum macOS | 12.4 Monterey (Info.plist `LSMinimumSystemVersion`); binary deployment target 12.0 | `vtool -show-build`: `minos 12.0` for both slices |
| Architectures | Universal: arm64 + x86_64 | `lipo -info`: `x86_64 arm64` |
| Built with | Swift 6.3.2 (language mode 5), macOS SDK 26.5, Command Line Tools | `swift --version` |

macOS names (Apple): 12 Monterey, 13 Ventura, 14 Sonoma, 15 Sequoia, 26 Tahoe (Apple moved to year-based numbering after 15).

## Tested

| macOS | Arch | What ran | Status |
|---|---|---|---|
| 26.5.1 Tahoe (25F80) | arm64 (Apple Silicon) | unit tests, app launch, UI render, TIS switching, loopback network, idle CPU/memory | **Verified** |
| 12.7.6 Monterey | x86_64 (Intel iMac) | app launch, Bonjour, encrypted pairing/handshake, device info (peer of the 26.5.1 Mac) | **Verified** (input features not exercised) |
| 13, 14, 15 | any | — (no machines) | Unverified |

## How old systems are handled

- macOS-13+ APIs are behind `#available`; `SMAppService` is weak-linked, macOS 12 uses a per-user LaunchAgent at `~/Library/LaunchAgents/app.ucfix.UCFix.plist`.
- Settings: `NSTabViewController` toolbar tabs (12+). Grouped `Form` style on 13+, a plain scrolling column on 12. No Swift Charts/`LabeledContent`.
- The binary records SDK 26.5 in `LC_BUILD_VERSION` (`build-app.sh` linker flag), so macOS 26 draws standard controls with Liquid Glass; older systems use their own style.
- Menu bar uses AppKit `NSStatusItem` (not `MenuBarExtra`, 13+).
- `allowedContentTypes` on save/open panels is 11+.
- Feature checks in `Compatibility.supports(_:on:)`; peer checks in `Compatibility.check` compare exchanged capabilities, pointer speed, natural scrolling and OS gap.

## OS-specific notes

| OS | Note |
|---|---|
| 12.x | Universal Control needs 12.4+. Universal Control setting lives in System Preferences › Displays › Universal Control. |
| 13+ | Login item via SMAppService (visible in Login Items settings). |
| 14+ | Wi-Fi channel/SSID may need Location Services; shown as "No data" otherwise. |
| 15+ | Local Network privacy prompt appears on first Bonjour use. |
| 15.2 | FOCD reports changed Caps Lock behavior; UC Fix re-asserts the Caps Lock lock state 30 ms after setting it. Unverified on 15.2. |

## Peer combinations

Between any two supported versions the protocol is the same (v1). Nothing depends on Universal Control's version. Required on both Macs: UC Fix installed, same LAN, paired.
