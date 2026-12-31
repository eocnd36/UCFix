import AppKit
import SwiftUI
import UCFixCore

/// Settings window: fixed toolbar tabs (HIG "Settings"), window title follows the selected tab.
/// Standard controls only, so macOS 26 renders them with Liquid Glass and macOS 12 with its own style.
enum SettingsTab: String, CaseIterable {
    case general, devices, input, diagnostics

    var title: String {
        switch self {
        case .general: return L("General")
        case .devices: return L("Devices")
        case .input: return L("Input")
        case .diagnostics: return L("Diagnostics")
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .devices: return "desktopcomputer"
        case .input: return "keyboard"
        case .diagnostics: return "waveform.path.ecg"
        }
    }

    func view(_ model: AppModel) -> AnyView {
        let root: AnyView
        switch self {
        case .general: root = AnyView(GeneralTab())
        case .devices: root = AnyView(DevicesTab())
        case .input: root = AnyView(InputTab())
        case .diagnostics: root = AnyView(DiagnosticsTab())
        }
        return AnyView(root.environmentObject(model).environmentObject(model.files)
            .environmentObject(model.updates).environmentObject(EventLog.shared))
    }
}

final class SettingsWindowController: NSWindowController {
    private let tabs = NSTabViewController()

    init(model: AppModel) {
        tabs.tabStyle = .toolbar
        for tab in SettingsTab.allCases {
            let host = NSHostingController(rootView: tab.view(model).frame(width: 560, height: 600))
            host.title = tab.title
            // The tab controller sizes the window from this; without it the window came out narrower than the form and clipped it.
            host.preferredContentSize = NSSize(width: 560, height: 600)
            if #available(macOS 13.0, *) { host.sizingOptions = [] }
            let item = NSTabViewItem(viewController: host)
            item.label = tab.title
            item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title)
            item.identifier = tab.rawValue
            tabs.addTabViewItem(item)
        }
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.toolbar?.allowsUserCustomization = false
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        // Live diagnostics refresh only while this window is actually on screen.
        let nc = NotificationCenter.default
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification] {
            nc.addObserver(forName: name, object: window, queue: .main) { [weak model, weak window] n in
                model?.uiVisible = n.name != NSWindow.willCloseNotification && (window?.occlusionState.contains(.visible) ?? false)
                    && !(window?.isMiniaturized ?? true)
            }
        }
    }

    required init?(coder: NSCoder) { nil }

    func select(_ tab: SettingsTab) {
        if let i = tabs.tabViewItems.firstIndex(where: { ($0.identifier as? String) == tab.rawValue }) { tabs.selectedTabViewItemIndex = i }
    }
}

// MARK: - Shared building blocks

/// Grouped form like System Settings on macOS 13+; a plain scrolling column on macOS 12.
struct SettingsForm<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        if #available(macOS 13.0, *) {
            Form { content }.formStyle(.grouped)
        } else {
            ScrollView { VStack(alignment: .leading, spacing: 18) { content }.padding(20) }
        }
    }
}

extension View {
    /// Section footer text: small, secondary, full width, wrapping.
    func footnote() -> some View {
        font(.caption).foregroundColor(.secondary).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ValueRow: View {
    let title: LocalizedStringKey
    let value: String
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
            Spacer(minLength: 12)
            Text(value).foregroundColor(.secondary).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Measured value or "No data" — never a made-up number.
func fmt(_ v: Double?, _ unit: String, digits: Int = 1) -> String {
    guard let v else { return L("No data") }
    return String(format: "%.\(digits)f %@", v, unit)
}

func fmt(_ s: SampleWindow.Summary?, _ unit: String) -> String {
    guard let s else { return L("No data") }
    return String(format: "%.1f %@ (P95 %.1f)", s.median, unit, s.p95)
}

func modeName(_ m: OperatingMode) -> String {
    switch m {
    case .native: return L("Native")
    case .enhanced: return L("Enhanced")
    case .independent: return L("Independent")
    }
}

func modeSummary(_ m: OperatingMode) -> LocalizedStringKey {
    switch m {
    case .native: return "Only checks for problems. Your keyboard and mouse are left exactly as they are."
    case .enhanced: return "Keeps Apple Universal Control and adds Caps Lock switching, input source sync and scroll correction."
    case .independent: return "UC Fix shares the keyboard and mouse itself, encrypted, instead of Universal Control."
    }
}

func describe(_ s: PeerSnapshot.State) -> String {
    switch s {
    case .connecting, .handshaking: return L("Connecting…")
    case let .pairing(code): return L("Pairing — code {c}", ["c": code])
    case .established: return L("Connected")
    case .closed: return L("Not connected")
    }
}

/// "macOS 12.7.6 · Intel"
func describe(_ i: DeviceInfo) -> String {
    "macOS \(i.osVersion) · " + (i.architecture == "arm64" ? "Apple silicon" : "Intel")
}

// MARK: - General

struct GeneralTab: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var updates: UpdateService
    @State private var askIndependent = false
    @State private var showSources = false
    @State private var importError: String?

    private var modeBinding: Binding<OperatingMode> {
        Binding(get: { model.config.mode }, set: { m in
            if m == .independent && !model.config.userConfirmedUniversalControlOff { askIndependent = true } else { model.config.mode = m }
        })
    }

    var body: some View {
        SettingsForm {
            Section {
                Picker("Mode", selection: modeBinding) {
                    ForEach(OperatingMode.allCases, id: \.self) { Text(modeName($0)).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(modeSummary(model.config.mode)).font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                if askIndependent {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Turn off Universal Control on every Mac first, or each key would be typed twice.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button("Open Display Settings") { Permissions.openUniversalControlSettings() }
                            Spacer()
                            Button("Cancel") { askIndependent = false }
                            Button("It's Off — Use Independent") {
                                model.config.userConfirmedUniversalControlOff = true
                                model.config.mode = .independent
                                askIndependent = false
                            }
                            .keyboardShortcut(.defaultAction)
                        }
                    }
                }
            }

            Section {
                Picker("Caps Lock", selection: Binding(get: { model.config.capsLockPolicy }, set: { p in
                    model.config.capsLockPolicy = p
                    // Native mode never touches input, so a Caps Lock policy there would silently do nothing.
                    if p != .system && model.config.mode == .native { model.config.mode = .enhanced }
                })) {
                    Text("Don't change").tag(CapsLockPolicy.system)
                    Text("Switch Korean/English").tag(CapsLockPolicy.switchOnly)
                    Text("Tap to switch, hold for Caps Lock").tag(CapsLockPolicy.tapSwitchHoldCaps)
                }
                if model.config.capsLockPolicy == .tapSwitchHoldCaps {
                    HStack {
                        Text("Hold for")
                        Slider(value: $model.config.capsLockHoldThreshold, in: 0.2...0.8, step: 0.05)
                        Text("\(Int(model.config.capsLockHoldThreshold * 1000)) ms").monospacedDigit().foregroundColor(.secondary).frame(width: 64, alignment: .trailing)
                    }
                }
                Toggle("Keep the same input source on paired Macs", isOn: Binding(
                    get: { model.config.inputSourceSync == .synchronized },
                    set: { model.config.inputSourceSync = $0 ? .synchronized : .independent }))
                ValueRow(title: "Now", value: model.currentSource?.name ?? L("No data"))
                if !model.lastSwitch.isEmpty { ValueRow(title: "Last switch", value: model.lastSwitch) }
                DisclosureGroup("Choose input sources", isExpanded: $showSources) {
                    Picker("Korean", selection: sourceBinding(\.koreanSourceID)) {
                        Text("Automatic").tag("")
                        ForEach(model.availableSources.filter { LanguageEngine.classify($0) == .korean }, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    Picker("English", selection: sourceBinding(\.englishSourceID)) {
                        Text("Automatic").tag("")
                        ForEach(model.availableSources.filter { LanguageEngine.classify($0) == .english }, id: \.id) { Text($0.name).tag($0.id) }
                    }
                }
            } header: {
                Text("Korean/English")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if model.config.mode == .native { Text("Works in Enhanced or Independent mode.") }
                    Text("Turn off “Use Caps Lock to switch to and from ABC” in Keyboard settings so macOS doesn't switch twice.")
                    Button("Open Keyboard Settings") { Permissions.openKeyboardInputSources() }.buttonStyle(.link)
                }
                .footnote()
            }

            Section("Permissions") {
                if model.keychainUnavailable {
                    Label("Keychain access wasn't allowed, so paired Macs are unavailable. Quit and reopen UC Fix, then choose “Always Allow”.", systemImage: "key.slash")
                        .foregroundColor(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if model.permissions.accessibility && model.permissions.inputMonitoring {
                    Label("Everything UC Fix needs is allowed", systemImage: "checkmark.circle.fill").foregroundColor(.secondary)
                } else {
                    PermissionRow(title: "Accessibility", why: "Scroll correction, keyboard & mouse sharing, emergency release",
                                  granted: model.permissions.accessibility) { Permissions.requestAccessibility(); Permissions.open(.accessibility) }
                    PermissionRow(title: "Input Monitoring", why: "Seeing the Caps Lock key",
                                  granted: model.permissions.inputMonitoring) { Permissions.requestInputMonitoring(); Permissions.open(.inputMonitoring) }
                }
            }

            Section {
                Toggle("Open at login", isOn: $model.config.launchAtLogin)
                Toggle("Pause UC Fix", isOn: $model.config.paused)
            }

            UpdateSection()

            Section {
                HStack {
                    Button("Export Settings…") { exportSettings() }
                    Button("Import Settings…") { importSettings() }
                }
                if let importError { Text(importError).font(.caption).foregroundColor(.red) }
            } header: {
                Text("About")
            } footer: {
                Text("Unofficial, not affiliated with Apple. Works on your local network; the only internet request is the optional daily update check. No accounts or analytics. What you type is never recorded.")
                    .footnote()
            }
        }
    }

    private func sourceBinding(_ kp: WritableKeyPath<LanguagePreferences, String?>) -> Binding<String> {
        Binding(get: { model.config.language[keyPath: kp] ?? "" }, set: { model.config.language[keyPath: kp] = $0.isEmpty ? nil : $0 })
    }

    private func exportSettings() {
        let p = NSSavePanel()
        p.nameFieldStringValue = "UC Fix Settings.json"
        p.allowedContentTypes = [.json]
        if p.runModal() == .OK, let url = p.url { try? model.config.encoded().write(to: url) }
    }

    private func importSettings() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.json]
        guard p.runModal() == .OK, let url = p.url else { return }
        do { try model.importConfig(Data(contentsOf: url)); importError = nil } catch { importError = L("Could not import: {e}", ["e": "\(error)"]) }
    }
}

struct PermissionRow: View {
    let title: LocalizedStringKey
    let why: LocalizedStringKey
    let granted: Bool
    let grant: () -> Void
    var body: some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundColor(granted ? .green : .orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(why).font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            if granted { Text("Allowed").foregroundColor(.secondary) } else { Button("Allow…", action: grant) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(granted ? Text("Allowed") : Text("Not allowed"))
    }
}

// MARK: - Devices

struct DevicesTab: View {
    @EnvironmentObject var model: AppModel
    @State private var adding = false
    @State private var renaming: TrustedPeer?

    var body: some View {
        SettingsForm {
            Section {
                if model.trustedPeers.isEmpty {
                    Text("No Macs yet. Install UC Fix on your other Mac, then add it here.").foregroundColor(.secondary)
                }
                ForEach(model.trustedPeers, id: \.deviceID) { p in
                    DeviceRow(peer: p, snapshot: model.peers.first { $0.deviceID == p.deviceID }, rename: { renaming = p }, remove: { model.forget(p) })
                }
                Button("Add Mac…") { model.openPairing(); adding = true }
            } header: {
                Text("Your Macs")
            } footer: {
                Text("Connections are end-to-end encrypted and limited to your local network.").footnote()
            }

            Section {
                Toggle("Reconnect automatically", isOn: $model.config.autoReconnect)
                Button("Reconnect Now") { model.recover(reason: "manual") }
            }

            if model.config.mode == .independent {
                Section {
                    LayoutEditor()
                } header: {
                    Text("Arrangement")
                } footer: {
                    Text("Drag a Mac next to this one. The pointer moves across where the screens touch. This is UC Fix's own arrangement, separate from Universal Control.")
                        .footnote()
                }
            }
        }
        .sheet(isPresented: $adding) { AddMacSheet(done: { adding = false }) }
        .sheet(item: $renaming) { p in RenameSheet(peer: p, done: { renaming = nil }) }
    }
}

extension TrustedPeer: Identifiable { public var id: String { deviceID } }

struct DeviceRow: View {
    let peer: TrustedPeer
    let snapshot: PeerSnapshot?
    let rename: () -> Void
    let remove: () -> Void

    var body: some View {
        let online = snapshot?.state == .established
        HStack(spacing: 10) {
            Image(systemName: "desktopcomputer").font(.title2).foregroundColor(online ? .accentColor : .secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(peer.name)
                Text(subtitle).font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            Menu {
                Button("Rename…", action: rename)
                Button("Remove", action: remove)
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel(Text("More"))
        }
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        guard let s = snapshot else { return L("Not connected") }
        var parts = [describe(s.state)]
        if let i = s.info { parts.append(describe(i)) }
        if s.state == .established, let r = s.rtt { parts.append(String(format: "%.0f ms", r.median)) }
        return parts.joined(separator: " · ")
    }
}

struct AddMacSheet: View {
    @EnvironmentObject var model: AppModel
    let done: () -> Void
    @State private var address = ""
    @State private var badAddress = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add a Mac").font(.headline)
            Text("Open UC Fix on the other Mac too. Both Macs will show a 6-digit code — accept only if the codes match.")
                .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            let candidates = model.discovered.filter { d in !model.trustedPeers.contains { $0.deviceID == d.deviceID } }
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    if candidates.isEmpty {
                        HStack { ProgressView().controlSize(.small); Text("Looking for Macs nearby…").foregroundColor(.secondary) }
                        Text("Not showing up? Open UC Fix 0.1.6 or later on the other Mac and keep Wi-Fi on for both.").footnote()
                    }
                    ForEach(candidates) { d in
                        HStack {
                            Image(systemName: "desktopcomputer").accessibilityHidden(true)
                            Text(d.name)
                            Spacer()
                            Button("Pair") { model.pair(with: d) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
            DisclosureGroup("Connect by address") {
                HStack {
                    TextField("192.168.0.10:port", text: $address).textFieldStyle(.roundedBorder)
                    Button("Pair") { badAddress = !model.connectManually(address, pairing: true) }
                }
                if badAddress { Text("Enter an address like 192.168.0.10:52000").font(.caption).foregroundColor(.red) }
                Text(listening).font(.caption).foregroundColor(.secondary)
            }
            HStack { Spacer(); Button("Done", action: done).keyboardShortcut(.defaultAction) }
        }
        .padding(20)
        .frame(width: 440)
    }

    private var listening: String {
        let s = model.listenerState
        if s.hasPrefix("ready:") { return L("This Mac: port {p}", ["p": String(s.dropFirst(6))]) }
        return s.isEmpty ? L("Starting…") : L("Not reachable ({e}). Allow UC Fix under Privacy & Security › Local Network.", ["e": s])
    }
}

struct RenameSheet: View {
    @EnvironmentObject var model: AppModel
    let peer: TrustedPeer
    let done: () -> Void
    @State private var name = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename").font(.headline)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                Button("Save") { model.rename(peer, to: name); done() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 320)
        .onAppear { name = peer.name }
    }
}

// MARK: - Input

struct InputTab: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var files: FileTransferService

    var body: some View {
        SettingsForm {
            Section {
                Toggle("Adjust scrolling", isOn: $model.config.scroll.enabled)
                if model.config.scroll.enabled {
                    speed("Mouse wheel", $model.config.scroll.wheelSpeed)
                    speed("Trackpad", $model.config.scroll.continuousSpeed)
                    Toggle("Reverse mouse wheel", isOn: $model.config.scroll.reverseWheel)
                    Toggle("One line per wheel notch", isOn: $model.config.scroll.flattenWheelAcceleration)
                }
            } header: {
                Text("Scrolling")
            } footer: {
                Text("The trackpad keeps its natural direction and momentum. Multi-touch gestures stay on the Mac they're made on.")
                    .footnote()
            }

            if model.config.mode == .independent {
                Section("Pointer speed on other Macs") {
                    if model.trustedPeers.isEmpty { Text("Add a Mac first.").foregroundColor(.secondary) }
                    ForEach(model.trustedPeers, id: \.deviceID) { p in
                        speed(LocalizedStringKey(p.name), Binding(get: { model.config.pointerProfiles[p.deviceID]?.sensitivity ?? 1 },
                                                                  set: { model.config.pointerProfiles[p.deviceID, default: PointerProfile()].sensitivity = $0 }))
                    }
                }
            }

            Section {
                Toggle("Share clipboard", isOn: $model.config.clipboardSync)
                Toggle("Receive files", isOn: $model.config.fileTransfer)
                let connected = model.peers.filter { $0.state == .established }
                Menu("Send File…") {
                    ForEach(connected) { p in Button(p.name) { choose(p) } }
                }
                .disabled(connected.isEmpty)
                .fixedSize()
                ForEach(files.transfers.prefix(5)) { t in
                    VStack(alignment: .leading, spacing: 4) {
                        Text((t.incoming ? "↓ " : "↑ ") + t.name).lineLimit(1)
                        ProgressView(value: t.progress)
                        Text(t.status).font(.caption).foregroundColor(.secondary)
                    }
                }
            } header: {
                Text("Sharing")
            } footer: {
                Text("Off until you turn it on. Passwords copied from password managers are never shared. You approve every incoming file; it's saved to Downloads › UC Fix after its checksum is verified.")
                    .footnote()
            }
        }
    }

    private func speed(_ title: LocalizedStringKey, _ value: Binding<Double>) -> some View {
        HStack {
            Text(title)
            Slider(value: value, in: 0.25...4)
            Text(String(format: "%.1f×", value.wrappedValue)).monospacedDigit().foregroundColor(.secondary).frame(width: 44, alignment: .trailing)
        }
    }

    private func choose(_ p: PeerSnapshot) {
        guard let id = p.deviceID else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { for url in panel.urls { files.offer(url, to: id, peerName: p.name) } }
    }
}

// MARK: - Diagnostics

struct DiagnosticsTab: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var events: EventLog
    @State private var showEvents = false

    var body: some View {
        let issues = model.findings.filter { $0.severity != .info }
        let m = model.metrics
        SettingsForm {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: issues.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.largeTitle).foregroundColor(issues.isEmpty ? .green : .orange).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(issues.isEmpty ? L("No problems found") : L("{n} things to check", ["n": "\(issues.count)"])).font(.headline)
                        Text("Measured on this Mac. Causes marked “Likely” are correlations, not proof.").font(.caption).foregroundColor(.secondary)
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            }

            if !model.findings.isEmpty {
                Section("Findings") {
                    ForEach(model.findings) { f in FindingRow(finding: f) }
                }
            }

            Section {
                ForEach(model.peers.filter { $0.state == .established }) { p in
                    ValueRow(title: LocalizedStringKey(p.name), value: fmt(p.rtt, "ms") + " · " + L("jitter") + " " + fmt(p.jitterMs, "ms"))
                }
                ValueRow(title: "Cursor freezes (10 min)", value: m.mouseMoves < 200 ? L("Not enough data") : "\(m.stutters10Min)")
                ValueRow(title: "Caps Lock → switched", value: fmt(m.capsSwitch, "ms"))
                ValueRow(title: "Wi-Fi", value: m.wifi.channel.map { L("channel {c}", ["c": "\($0)"]) + (m.wifi.band.map { " · \($0)" } ?? "") } ?? L("No data"))
                ValueRow(title: "AWDL", value: m.awdlUp.map { $0 ? L("Active") : L("Inactive") } ?? L("No data"))
                ValueRow(title: "UC Fix CPU / memory", value: fmt(m.appCPU, "%") + " / " + fmt(m.appMemoryMB, "MB", digits: 0))
            } header: {
                Text("Measurements")
            } footer: {
                Text("Times between Macs are measured on UC Fix's own link. Apple doesn't let apps measure Universal Control itself.")
                    .footnote()
            }

            Section {
                Toggle("Measure cursor freezes", isOn: $model.config.stutterDiagnostics)
                Button("Export Report…") { export() }
                DisclosureGroup("History", isExpanded: $showEvents) {
                    ForEach(events.entries.suffix(100).reversed()) { e in
                        HStack(alignment: .top) {
                            Text(e.date, style: .time).font(.caption.monospacedDigit()).foregroundColor(.secondary)
                            Text(e.message).font(.caption)
                        }
                    }
                }
            } footer: {
                Text("The report contains measurements only. Names, paths and addresses are removed.").footnote()
            }
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "UC Fix Report.json"
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url { try? model.diagnosticReport().write(to: url) }
    }
}

struct FindingRow: View {
    let finding: Finding
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundColor(color).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("\(finding.code).title", finding.values))
                Text(L("\(finding.code).detail", finding.values)).font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(certainty + " · " + finding.code).font(.caption2).foregroundColor(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var icon: String {
        switch finding.severity {
        case .problem: return "xmark.octagon.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .info: return "info.circle"
        }
    }
    private var color: Color { finding.severity == .problem ? .red : finding.severity == .warning ? .orange : .secondary }
    private var certainty: String {
        switch finding.certainty { case .confirmed: return L("Confirmed"); case .likely: return L("Likely"); case .needsCheck: return L("Check") }
    }
}

/// Software update: status, one primary action, and what the check does. Nothing is installed automatically.
struct UpdateSection: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var updates: UpdateService

    var body: some View {
        Section {
            ValueRow(title: "Version", value: UpdateService.currentVersion)
            if updates.isConfigured {
                Toggle("Check for updates automatically", isOn: $model.config.autoUpdateCheck)
                status
                HStack {
                    switch updates.state {
                    case .available:
                        Button("Download and Verify…") { updates.downloadAndOpen() }.keyboardShortcut(.defaultAction)
                        if let page = updates.releasePage { Button("Release Notes") { NSWorkspace.shared.open(page) } }
                    case .downloaded:
                        if let page = updates.releasePage { Button("Release Notes") { NSWorkspace.shared.open(page) } }
                    default:
                        Button("Check Now") { updates.checkIfIdle() }.disabled(updates.state == .checking || updates.state == .downloading)
                    }
                }
                Text("Once a day UC Fix downloads a small signed file from the project's GitHub releases. Nothing about you or this Mac is sent. UC Fix never replaces itself: a verified disk image opens, and you drag the new app to Applications.")
                    .footnote()
            } else {
                Text("Updates are not configured for this build.").footnote()
            }
        } header: { Text("Software Update") }
    }

    @ViewBuilder private var status: some View {
        switch updates.state {
        case .idle:
            if let d = updates.lastChecked { label("checkmark.circle", .secondary, L("Last checked {date}", ["date": Self.format(d)])) }
        case .checking: label("arrow.triangle.2.circlepath", .secondary, L("Checking…"))
        case .upToDate: label("checkmark.circle.fill", .green, L("UC Fix is up to date."))
        case let .available(f):
            label("arrow.down.circle.fill", .accentColor, L("Version {v} is available.", ["v": f.version]))
            if let e = updates.downloadError { label("exclamationmark.triangle.fill", .orange, e) }
        case let .requiresNewerOS(f):
            label("exclamationmark.triangle.fill", .orange, L("Version {v} needs macOS {os} or later.", ["v": f.version, "os": f.minimumOS]))
        case .downloading: label("arrow.down.circle", .secondary, L("Downloading…"))
        case .downloaded: label("checkmark.seal.fill", .green, L("Verified. Open the disk image and replace the app to finish."))
        case let .failed(msg): label("exclamationmark.triangle.fill", .orange, msg)
        }
    }

    private func label(_ symbol: String, _ color: Color, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol).foregroundColor(color).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    static func format(_ d: Date) -> String {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; return f.string(from: d)
    }
}
