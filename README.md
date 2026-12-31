# UC Fix — Universal Control Fix

macOS 메뉴 막대 유틸리티. Apple Universal Control을 쓸 때의 **Caps Lock 한영 전환**, Mac 간 입력 소스 불일치, 마우스 버벅임·키보드 지연 진단, 연결 복구를 보정하고, 필요하면 **자체 암호화 키보드·마우스 공유(독립 모드)**로 대체합니다.

A menu bar utility for macOS 12.4+ (Universal: Apple Silicon + Intel) that fixes Caps Lock Korean/English switching across Macs, keeps input sources in sync, diagnoses pointer stutter and keyboard lag around Apple Universal Control, and offers its own encrypted keyboard/mouse sharing when Universal Control can't be fixed from outside.

> Unofficial. Not affiliated with Apple. No accounts or analytics; the only internet request is an optional daily update check against this repo's GitHub releases.

## Modes

| | Native | Enhanced | Independent |
|---|---|---|---|
| Universal Control | used | used | must be turned off |
| Input changed by UC Fix | never | Caps Lock, scroll (opt-in) | all input while controlling another Mac |
| Input-source sync across Macs | — | ✓ | ✓ |
| Diagnostics | ✓ | ✓ | ✓ |

How the cross-Mac Caps Lock fix works: apps can't tell which Mac Universal Control is driving. So the Mac with the keyboard picks an explicit target (Korean or English) and **every paired Mac selects exactly that source**. No guessing, and a duplicated message can't flip it back.

## Status (0.1.6)

Built on a Mac mini (macOS 26.5.1, Apple silicon) and run against a paired **iMac (macOS 12.7.6, Intel)**: encrypted pairing, discovery and link measurements between them are verified. Also verified: 45 unit/protocol tests, real input-source switching (20/20, median ~1.5 ms), real encrypted networking over loopback, all settings tabs rendered (light/dark, Korean), idle CPU 0.60 %, memory 18 MB, Caps Lock Korean/English switching with a physical key press on the Mac mini. **Not yet verified:** pairing over peer-to-peer Wi-Fi between two Macs, input-source sync and Independent-mode input between two Macs, the 0.1.5 Caps Lock fixes with a physical key press, Caps Lock on the iMac, macOS 13–15. The DMG is ad-hoc signed and not notarized. Details: [docs/TEST_RESULTS.md](docs/TEST_RESULTS.md), [docs/FEATURE_MATRIX.md](docs/FEATURE_MATRIX.md).

## Install / use

Open `dist/UC Fix 0.1.6.dmg`, drag the app to Applications, Control-click › Open the first time. Then follow [docs/USER_GUIDE_KO.md](docs/USER_GUIDE_KO.md) (한국어) or [docs/USER_GUIDE_EN.md](docs/USER_GUIDE_EN.md).

Emergency release: **⌃⌥⌘⎋** (Enhanced mode: needs Input Monitoring) or menu › Release All Input.

## Build

```bash
swift test                        # or scripts/swiftpm.sh test
scripts/test.sh                   # all automated tests incl. real-system self tests
UNIVERSAL=1 scripts/build-app.sh  # dist/UC Fix.app
scripts/make-dmg.sh               # dist/UC Fix <ver>.dmg + .sha256
```

See [docs/BUILD_GUIDE.md](docs/BUILD_GUIDE.md) for signing, notarization and update feeds.

## Docs

[Research](docs/RESEARCH.md) · [Architecture](docs/ARCHITECTURE.md) · [Network protocol](docs/NETWORK_PROTOCOL.md) · [Security](docs/SECURITY.md) · [Compatibility](docs/COMPATIBILITY.md) · [Known limitations](docs/KNOWN_LIMITATIONS.md) · [Test plan](docs/TEST_PLAN.md) · [Test results](docs/TEST_RESULTS.md) · [Feature matrix](docs/FEATURE_MATRIX.md)

## License

MIT — see [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
