# Third-party notices

UC Fix contains **no third-party source code and no third-party binaries**. It links only Apple system frameworks
(AppKit, SwiftUI, CoreGraphics, IOKit, Carbon, Network, CryptoKit, CoreWLAN, ServiceManagement, Security).

The following projects were studied for behavior and design (see docs/RESEARCH.md). No code was copied from them.

| Project | License | Use |
|---|---|---|
| feelgom/universal-control-helper | MIT | Idea: detect the physical Caps Lock on the keyboard Mac; Universal Control's virtual HID keyboard on the target |
| GST-Main/FOCD | none published (all rights reserved) | Behavior reference only (Caps Lock lock-state reset, Shift+Caps) |
| james-howard/AWDLControl | MIT | Background on AWDL latency; UC Fix does not change AWDL |
| deskflow/deskflow | GPL-2.0 | Architecture reference only (GPL code intentionally not used) |
| pqrs-org/Karabiner-Elements | Unlicense | Background; listed as a possible conflicting utility |

Apple, Mac, macOS, Universal Control, AirDrop and Magic Mouse are trademarks of Apple Inc. UC Fix is not affiliated with Apple.
