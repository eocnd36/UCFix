import AppKit
import Combine
import SwiftUI
import UCFixCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    /// Created once the Keychain has been read (off the main thread: it can wait on a system prompt).
    private(set) var model: AppModel!
    private var statusItem: NSStatusItem!
    private var settings: SettingsWindowController?
    private var bag = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.setAccessibilityLabel("UC Fix")
        statusItem.button?.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: "UC Fix")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        DispatchQueue.global(qos: .userInitiated).async {
            let keys = AppModel.loadKeys()
            DispatchQueue.main.async { self.didLoad(keys) }
        }
    }

    private func didLoad(_ keys: AppModel.StoredKeys) {
        model = AppModel(keys: keys)
        model.start()
        model.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateIcon() } // after the change lands
        }.store(in: &bag)
        updateIcon()
        if !UserDefaults.standard.bool(forKey: "didShowWelcome") || model.keychainUnavailable {
            UserDefaults.standard.set(true, forKey: "didShowWelcome")
            openSettings(tab: .general)
        }
    }

    func applicationWillTerminate(_ notification: Notification) { model?.shutdown() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings(tab: nil); return true
    }

    /// The icon always shows when input is being sent to / received from another Mac.
    private var iconSymbol = ""

    private func updateIcon() {
        let symbol: String
        if model.config.paused { symbol = "pause.circle" }
        else if model.controlTarget != nil { symbol = "arrow.left.arrow.right.circle.fill" }
        else if model.peers.contains(where: { $0.state == .established }) { symbol = "keyboard.badge.ellipsis" }
        else { symbol = "keyboard" }
        guard symbol != iconSymbol else { return } // objectWillChange fires often; redraw only on a real change
        iconSymbol = symbol
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "UC Fix")
            ?? NSImage(systemSymbolName: "keyboard", accessibilityDescription: "UC Fix")
        img?.isTemplate = true
        statusItem.button?.image = img
    }

    // MARK: Menu (HIG: a menu bar extra shows a menu; rebuilt on open so it shows live state)

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let m = model else {
            let i = NSMenuItem(title: L("Starting… (waiting for Keychain access)"), action: nil, keyEquivalent: "")
            i.isEnabled = false
            menu.addItem(i)
            let q = NSMenuItem(title: L("Quit UC Fix"), action: #selector(quit), keyEquivalent: "q")
            q.target = self
            menu.addItem(q)
            return
        }
        func info(_ s: String) { let i = NSMenuItem(title: s, action: nil, keyEquivalent: ""); i.isEnabled = false; menu.addItem(i) }
        func item(_ title: String, _ sel: Selector, _ key: String = "", on: Bool = false, mods: NSEvent.ModifierFlags = .command) {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            i.target = self; i.state = on ? .on : .off; i.keyEquivalentModifierMask = mods
            menu.addItem(i)
        }

        info(statusLine())
        if let s = m.currentSource { info(L("Input source: {name}", ["name": s.name])) }
        menu.addItem(.separator())
        if let f = m.updates.available {
            let i = NSMenuItem(title: L("Update Available: Version {v}…", ["v": f.version]), action: #selector(openUpdates), keyEquivalent: "")
            i.target = self
            i.image = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)
            menu.addItem(i)
            menu.addItem(.separator())
        }

        let modes = NSMenuItem(title: L("Mode"), action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for mode in OperatingMode.allCases {
            let i = NSMenuItem(title: modeName(mode), action: #selector(setMode(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = mode.rawValue; i.state = m.config.mode == mode ? .on : .off
            sub.addItem(i)
        }
        modes.submenu = sub
        menu.addItem(modes)
        item(L("Caps Lock Switches Korean/English"), #selector(toggleCaps), on: m.config.capsLockPolicy != .system)
        item(L("Pause"), #selector(togglePause), on: m.config.paused)
        menu.addItem(.separator())
        item(L("Release All Input"), #selector(emergency), "\u{1b}", mods: [.control, .option, .command])
        item(L("Reconnect"), #selector(reconnect))
        menu.addItem(.separator())
        if m.updates.isConfigured, m.updates.available == nil { item(L("Check for Updates…"), #selector(checkUpdates)) }
        item(L("Settings…"), #selector(openSettingsAction), ",")
        item(L("Quit UC Fix"), #selector(quit), "q")
    }

    @objc private func openUpdates() { openSettings(tab: .general) }
    @objc private func checkUpdates() { model.updates.checkIfIdle(); openSettings(tab: .general) }

    private func statusLine() -> String {
        let m: AppModel = model
        if m.config.paused { return L("UC Fix is paused") }
        if let t = m.controlTarget { return L("Controlling {name}", ["name": m.displayName(t)]) }
        let n = m.peers.filter { $0.state == .established }.count
        let peers = n == 0 ? L("no Macs connected") : n == 1 ? L("1 Mac connected") : L("{n} Macs connected", ["n": "\(n)"])
        return modeName(m.config.mode) + " · " + peers
    }

    @objc private func setMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = OperatingMode(rawValue: raw) else { return }
        if mode == .independent && !model.config.userConfirmedUniversalControlOff {
            openSettings(tab: .general) // the Universal Control safety check lives there
            return
        }
        model.config.mode = mode
    }
    @objc private func toggleCaps() {
        if model.config.capsLockPolicy == .system {
            model.config.capsLockPolicy = .tapSwitchHoldCaps
            if model.config.mode == .native { model.config.mode = .enhanced } // Caps Lock switching needs Enhanced
        } else {
            model.config.capsLockPolicy = .system
        }
    }
    @objc private func reconnect() { model.recover(reason: "manual") }
    @objc private func togglePause() { model.config.paused.toggle() }
    @objc private func emergency() { model.emergencyRelease() }
    @objc private func openSettingsAction() { openSettings(tab: nil) }
    @objc private func quit() { NSApp.terminate(nil) }

    func openSettings(tab: SettingsTab?) {
        guard let model else { return }
        if settings == nil { settings = SettingsWindowController(model: model) }
        if let tab { settings?.select(tab) }
        NSApp.activate(ignoringOtherApps: true)
        settings?.showWindow(nil)
        model.uiVisible = true // occlusion notifications correct this if the window ends up covered
        settings?.window?.makeKeyAndOrderFront(nil)
    }
}


/// UI test / screenshots without screen-recording permission: renders every settings page offscreen to PNG.
/// `UCFix --render-pages <dir> [--dark]` — uses the real model (live state, no fake data), then exits.
func renderPages(to dir: URL, dark: Bool) -> Int32 {
    _ = NSApplication.shared
    NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let model = AppModel(ephemeral: true)
    model.start()
    model.uiVisible = true // render with live diagnostics, as an open window would show them
    RunLoop.main.run(until: Date().addingTimeInterval(2.5)) // let the first samples and discovery arrive
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var failures: Int32 = 0
    for tab in SettingsTab.allCases {
        let view = tab.view(model).frame(width: 560, height: 900, alignment: .top).background(Color(NSColor.windowBackgroundColor))
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 560, height: 900)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { failures += 1; continue }
        host.cacheDisplay(in: host.bounds, to: rep)
        do { try rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(tab.rawValue).png")) }
        catch { failures += 1 }
    }
    model.shutdown()
    print("rendered \(SettingsTab.allCases.count - Int(failures)) tabs to \(dir.path)")
    return failures
}

let args = CommandLine.arguments
// Permission state as this app sees it (launch through `open … --args` so TCC attributes it to the app, not a shell).
if let i = args.firstIndex(of: "--check-permissions"), i + 1 < args.count {
    let out = "accessibility=\(Permissions.accessibility) inputMonitoring=\(Permissions.inputMonitoring) hidMonitor=\(CapsLockHID().start())\n"
    try? out.write(toFile: args[i + 1], atomically: true, encoding: .utf8)
    exit(0)
}
if args.contains("--selftest-tis") { _ = NSApplication.shared; exit(SelfTest.inputSources()) }
if args.contains("--selftest-network") { _ = NSApplication.shared; exit(SelfTest.network()) }
/// `UCFix --check-updates`: real check against the built-in feed; if newer, downloads to a temp file, verifies and deletes it.
if args.contains("--check-updates") {
    _ = NSApplication.shared
    let u = UpdateService()
    var done = false, rc: Int32 = 1
    func describe(_ s: UpdateService.State) -> String {
        switch s {
        case let .available(f): return "available \(f.version) (signature ok)"
        case let .downloaded(f): return "downloaded \(f.version): hash + signature verified"
        case let .requiresNewerOS(f): return "\(f.version) requires macOS \(f.minimumOS)"
        case let .failed(m): return "failed: \(m)"
        default: return "\(s)"
        }
    }
    print("current \(UpdateService.currentVersion)")
    u.check { s in
        print(describe(s))
        guard case .available = s else { rc = s == .upToDate ? 0 : 1; done = true; return }
        u.downloadAndOpen(open: false) { s in print(describe(s)); if case .downloaded = s { rc = 0 }; done = true }
    }
    while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    exit(rc)
}
if let i = args.firstIndex(of: "--peer-test") {
    _ = NSApplication.shared
    let interval = args.firstIndex(of: "--interval").flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil } ?? 1
    exit(SelfTest.peers(seconds: i + 1 < args.count ? Double(args[i + 1]) ?? 30 : 30, interval: interval))
}
if let i = args.firstIndex(of: "--render-pages"), i + 1 < args.count {
    exit(renderPages(to: URL(fileURLWithPath: args[i + 1]), dark: args.contains("--dark")))
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
