import AppKit
import ApplicationServices
import IOKit.hid

/// Accessibility (event tap that modifies/consumes events, CGEventPost) and Input Monitoring (IOHID keyboard, keyboard taps).
/// Local Network has no query API: its state is inferred from listener/browser errors (see PeerManager).
enum Permissions {
    static var accessibility: Bool { AXIsProcessTrusted() }

    static var inputMonitoring: Bool { IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted }

    static func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func requestInputMonitoring() { _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) }

    enum Pane: String {
        case accessibility = "Privacy_Accessibility"
        case inputMonitoring = "Privacy_ListenEvent"
        case localNetwork = "Privacy_LocalNetwork"
    }

    static func open(_ pane: Pane) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane.rawValue)") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openUniversalControlSettings() {
        // Ventura+ moved it under Displays > Advanced; Monterey has it in Displays > Universal Control.
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.displays") { NSWorkspace.shared.open(url) }
    }

    static func openKeyboardInputSources() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.keyboard?InputSources") { NSWorkspace.shared.open(url) }
    }
}
