// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "UCFix",
    defaultLocalization: "en",
    platforms: [.macOS(.v12)],
    products: [
        .executable(name: "UCFix", targets: ["UCFix"]),
    ],
    targets: [
        // Pure logic: protocol, crypto, input state machines, geometry, stats. No AppKit — fully unit-tested.
        .target(name: "UCFixCore"),
        // macOS app: event taps, HID, TIS, Network.framework, UI.
        .executableTarget(name: "UCFix", dependencies: ["UCFixCore"]),
        .testTarget(name: "UCFixCoreTests", dependencies: ["UCFixCore"]),
    ]
)
