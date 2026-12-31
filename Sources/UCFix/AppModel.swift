import AppKit
import Combine
import SystemConfiguration
import CryptoKit
import UCFixCore

/// Application core: owns every engine, applies the config, and publishes measured state for the UI.
final class AppModel: ObservableObject {
    struct Metrics {
        var appCPU: Double?
        var appMemoryMB: Double?
        var loadAverage: Double?
        var tapProcessing: SampleWindow.Summary?
        var tapTimeouts = 0
        var tapEvents = 0
        var capsSwitch: SampleWindow.Summary?
        var stutters10Min = 0
        var stutterTotal = 0
        var stuttersWithAWDL = 0
        var stuttersWithLoad = 0
        var mouseMoves = 0
        var disconnects = 0
        var reconnects = 0
        var recoveries = 0
        var injectorBlocked = 0
        var wifi = SystemMonitor.WiFi()
        var awdlUp: Bool?
        var secureInput = false
        var screenLocked = false
        var ucRunning = false
        var conflicting: [String] = []
        var cpuHistory: [Double] = []
    }

    struct PeerLanguage: Equatable { var language: LanguageClass; var sourceID: String; var applied: Bool }

    @Published var config: AppConfig { didSet { if config != oldValue { if !ephemeral { ConfigStore.save(config) }; apply(old: oldValue) } } }
    @Published private(set) var peers: [PeerSnapshot] = []
    @Published private(set) var discovered: [DiscoveredPeer] = []
    @Published private(set) var trustedPeers: [TrustedPeer] = []
    @Published private(set) var metrics = Metrics()
    @Published private(set) var currentSource: InputSourceInfo?
    @Published private(set) var availableSources: [InputSourceInfo] = []
    @Published private(set) var lastSwitch: String = ""
    @Published private(set) var switchFailures = 0
    @Published private(set) var peerLanguages: [String: PeerLanguage] = [:]
    @Published private(set) var controlTarget: String?
    @Published private(set) var permissions = (accessibility: false, inputMonitoring: false)
    @Published private(set) var tapActive = false
    @Published private(set) var capsMonitorActive = false
    @Published private(set) var listenerState = ""
    @Published private(set) var findings: [Finding] = []
    @Published var pairingOpen = false

    let identity: DeviceIdentity
    let peerManager: PeerManager
    let files: FileTransferService
    let updates = UpdateService()
    private let tis = TISInputSources()
    private let language: LanguageEngine
    private var capsEngine = CapsLockEngine()
    private var capsLockExpected = false
    /// The input source a Caps Lock press resolved to. macOS's own "Caps Lock switches to/from ABC" (on by default)
    /// toggles again on key-up, undoing our switch; while this is set, such a change is reverted and not broadcast.
    private var capsTarget: (id: String, until: TimeInterval?)?
    private var capsDown = false
    private var capsDownAt: TimeInterval = -1
    private var capsUpAt: TimeInterval = -1
    private var capsSource: CapsLockHID.Source = .physical
    /// A Caps Lock press is in progress or just ended. Ceiling of 5 s in case the key-up is never delivered.
    private var capsPressRecent: Bool {
        let now = uptimeSeconds()
        return capsDown ? now - capsDownAt < 5 : now - capsUpAt < Self.capsGuardWindow
    }
    private let caps = CapsLockHID()
    private let injector = Injector()
    private let pipeline: InputPipeline
    private var tap: EventTap?
    private let system = SystemMonitor()
    private let clipboard = ClipboardService()
    private var capsSwitchMs = SampleWindow(capacity: 256)
    private var observers: [Any] = []
    private var timer: Timer?
    private var cpuHistory: [Double] = []
    private var recoveries = 0
    private var sampleCount = 0

    // SCDynamicStore is a local read; Host.current().localizedName can block on name resolution at launch.
    static let deviceName = (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
    static let emptyInfo = DeviceInfo(name: "", osVersion: "", architecture: "", appVersion: "", displays: [], displayScales: [],
                                      mouseScaling: nil, scrollNatural: nil, capabilities: [], mode: "")
    private final class InfoProvider { var get: (() -> DeviceInfo)? }
    static let capabilities = ["input", "lang", "clip", "file"]

    /// `ephemeral`: UI tests / page rendering. Throwaway identity, default config, no Keychain or config file access.
    let ephemeral: Bool
    /// Keychain access was denied or failed: networking stays off and nothing is written to the Keychain this run.
    let keychainUnavailable: Bool

    struct StoredKeys {
        var identity: DeviceIdentity?
        var trusted: [TrustedPeer] = []
        var available = true
    }

    /// Device key + trusted peers. Creates the key only when the Keychain says it doesn't exist yet.
    /// Can block on the system Keychain prompt (e.g. after an update of a non-Developer-ID build): never call on main.
    static func loadKeys() -> StoredKeys {
        var keys = StoredKeys()
        let id = KeychainStore.read("identity")
        if let raw = id.data, let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) {
            keys.identity = DeviceIdentity(signingKey: key)
        } else if id.status == errSecItemNotFound {
            let new = DeviceIdentity()
            keys.available = KeychainStore.save(new.signingKey.rawRepresentation, "identity")
            keys.identity = keys.available ? new : nil
        } else {
            keys.available = false
            return keys
        }
        let trusted = KeychainStore.read("trusted-peers")
        if let d = trusted.data {
            keys.trusted = (try? JSONDecoder().decode([TrustedPeer].self, from: d)) ?? []
        } else if trusted.status != errSecItemNotFound {
            keys.available = false
        }
        return keys
    }

    init(ephemeral: Bool = false, keys: StoredKeys = StoredKeys(identity: nil, available: false)) {
        self.ephemeral = ephemeral
        keychainUnavailable = !ephemeral && (!keys.available || keys.identity == nil)
        let cfg = ephemeral ? AppConfig() : ConfigStore.load()
        config = cfg
        // A throwaway identity when the Keychain can't be used; it is never saved and networking stays off.
        let id = keys.identity ?? DeviceIdentity()
        identity = id
        let trusted = ephemeral || keychainUnavailable ? [] : keys.trusted
        trustedPeers = trusted
        language = LanguageEngine(system: tis, preferences: cfg.language)
        let provider = InfoProvider()
        let pm = PeerManager(identity: id, name: Self.deviceName, capabilities: Self.capabilities,
                             trusted: trusted.map(\.publicKey), localInfo: { provider.get?() ?? Self.emptyInfo })
        peerManager = pm
        files = FileTransferService(peers: pm)
        pipeline = InputPipeline(peers: pm)
        provider.get = { [unowned self] in localInfo() }
    }

    // MARK: Startup

    func start() {
        wireNetwork()
        wireSystem()
        wireInput()
        peerManager.heartbeatInterval = config.heartbeatInterval
        peerManager.peerTimeout = config.peerTimeout
        peerManager.autoReconnect = config.autoReconnect
        // No Bonjour advertising from test renders, and no networking with a throwaway identity.
        if !ephemeral && !keychainUnavailable { peerManager.start(port: config.listenPort) }
        if keychainUnavailable { EventLog.shared.add("security", "Keychain access was not allowed: paired Macs are unavailable until relaunch") }
        clipboard.setEnabled(config.clipboardSync)
        injector.displays = { SystemMonitor.displays().rects }
        refreshDisplaysInWorld()
        refreshSources()
        capsLockExpected = CapsLockHID.capsLockState()
        apply(old: nil)
        scheduleSampling()
        sample()
        updates.setAutomatic(config.autoUpdateCheck && !ephemeral)
        EventLog.shared.add("general", "UC Fix started (\(SystemMonitor.osVersion), \(SystemMonitor.architecture))")
    }

    func shutdown() {
        pipeline.endControl(reason: "quit")
        injector.end(reason: "quit")
        tap?.stop()
        caps.stop()
        peerManager.stop()
    }

    private func localInfo() -> DeviceInfo {
        let d = SystemMonitor.displays()
        return DeviceInfo(name: Self.deviceName, osVersion: SystemMonitor.osVersion, architecture: SystemMonitor.architecture,
                          appVersion: UpdateService.currentVersion, displays: d.rects, displayScales: d.scales,
                          mouseScaling: SystemMonitor.mouseScaling, scrollNatural: SystemMonitor.scrollNatural,
                          capabilities: Self.capabilities, mode: config.mode.rawValue)
    }

    // MARK: Config application

    private func apply(old: AppConfig?) {
        let c = config
        pipeline.settings.write {
            $0.mode = c.mode; $0.paused = c.paused; $0.scroll = c.scroll; $0.world = c.screenWorld
            $0.localID = identity.deviceID; $0.profiles = c.pointerProfiles; $0.edgeResistance = c.edgeResistance
            $0.independentAllowed = c.mode == .independent && c.userConfirmedUniversalControlOff
            $0.stutterDiagnostics = c.stutterDiagnostics
        }
        injector.gate.write { $0.paused = c.paused || c.mode != .independent }
        capsEngine.policy = c.mode == .native ? .system : c.capsLockPolicy
        capsEngine.holdThreshold = c.capsLockHoldThreshold
        capsEngine.optimistic = c.capsLockOptimistic
        language.preferences = c.language
        peerManager.heartbeatInterval = c.heartbeatInterval
        peerManager.peerTimeout = c.peerTimeout
        peerManager.autoReconnect = c.autoReconnect
        if old?.clipboardSync != c.clipboardSync { clipboard.setEnabled(c.clipboardSync) }
        if let old, old.autoUpdateCheck != c.autoUpdateCheck { updates.setAutomatic(c.autoUpdateCheck && !ephemeral) }
        if old?.mode != c.mode || old?.stutterDiagnostics != c.stutterDiagnostics || old?.paused != c.paused
            || old?.scroll.enabled != c.scroll.enabled || old == nil {
            if c.mode != .independent || c.paused { pipeline.endControl(reason: "mode change"); injector.end(reason: "mode change") }
            restartTap()
        }
        if old?.mode != c.mode || old?.capsLockPolicy != c.capsLockPolicy || old == nil { restartCapsMonitor() }
        if let old, old.launchAtLogin != c.launchAtLogin, !LoginItem.set(c.launchAtLogin) {
            DispatchQueue.main.async { self.config.launchAtLogin = LoginItem.isEnabled }
        }
        if old?.mode != c.mode, old != nil {
            peerManager.broadcast(.deviceInfo(localInfo()))
            EventLog.shared.add("general", "Mode: \(c.mode.rawValue)")
        }
    }

    /// Native: listen-only tap for stutter measurement. Enhanced: active tap for scroll + emergency key.
    /// Independent: active tap on all input. The tap is created only if the permission is present.
    private func restartTap() {
        tap?.stop(); tap = nil
        let c = config
        let (mask, listenOnly): (CGEventMask, Bool)
        switch c.mode {
        case .native:
            guard c.stutterDiagnostics else { tapActive = false; return }
            (mask, listenOnly) = (InputPipeline.observeMask, true)
        // Enhanced only modifies events for scroll correction; otherwise listen-only, so input never waits on us.
        case .enhanced:
            let listen = !c.scroll.enabled || c.paused
            // A listen-only tap that includes keys needs Input Monitoring; without it, watch the mouse only.
            (mask, listenOnly) = (listen && !Permissions.inputMonitoring ? InputPipeline.observeMask : InputPipeline.enhancedMask, listen)
        case .independent: (mask, listenOnly) = (InputPipeline.independentMask, false)
        }
        if !listenOnly && !Permissions.accessibility { tapActive = false; return }
        let pipeline = self.pipeline
        let t = EventTap(mask: mask, listenOnly: listenOnly) { pipeline.process($0, $1) }
        tapActive = t.start()
        if tapActive { tap = t } else { EventLog.shared.add("tap", "Event tap could not be created (permission?)") }
    }

    private func restartCapsMonitor() {
        capsDown = false; capsTarget = nil // a key-up may never arrive once the monitor stops
        caps.stop()
        capsMonitorActive = false
        guard config.mode != .native, config.capsLockPolicy != .system else { return }
        guard Permissions.inputMonitoring else { return }
        capsMonitorActive = caps.start()
        EventLog.shared.add("capslock", capsMonitorActive ? "Caps Lock monitor started" : "Caps Lock monitor could not start (Input Monitoring?)")
    }

    // MARK: Caps Lock -> input source (P0)

    private func wireInput() {
        caps.onCapsLock = { [weak self] down, source, t in self?.handleCaps(down: down, source: source, at: t) }
        observers.append(TISInputSources.observeChanges { [weak self] in self?.sourceChanged() })
        pipeline.onControlChanged = { [weak self] target in self?.controlTarget = target; self?.peerManager.keepWarm(target) }
        pipeline.onEmergency = { [weak self] in self?.emergencyRelease() }
    }

    private func handleCaps(down: Bool, source: CapsLockHID.Source, at t: TimeInterval) {
        if down { EventLog.shared.add("capslock", "Caps Lock pressed (\(source == .physical ? "physical keyboard" : "Universal Control"), mode \(config.mode.rawValue), policy \(capsEngine.policy.rawValue))") }
        capsDown = down
        if down { capsDownAt = uptimeSeconds(); capsSource = source } else {
            capsUpAt = uptimeSeconds()
            if capsTarget != nil { capsTarget!.until = capsUpAt + Self.capsGuardWindow }
        }
        guard !config.paused else { return }
        let actions = down ? capsEngine.keyDown(at: t, capsLockOn: capsLockExpected, shift: caps.shiftDown) : capsEngine.keyUp(at: t)
        perform(actions, source: source, pressedAt: t)
        if down, capsEngine.isHeld, capsEngine.policy == .tapSwitchHoldCaps {
            DispatchQueue.main.asyncAfter(deadline: .now() + capsEngine.holdThreshold + 0.01) { [weak self] in
                guard let self else { return }
                perform(capsEngine.tick(at: uptimeSeconds()), source: source, pressedAt: t)
            }
        }
    }

    private func perform(_ actions: [CapsLockAction], source: CapsLockHID.Source, pressedAt: TimeInterval) {
        // A press arriving through Universal Control's virtual keyboard was already handled by the keyboard Mac,
        // which broadcast an explicit target. Only fix the Caps Lock state here, don't switch again.
        // Only defer when a connected peer actually runs the Caps Lock engine (it reported Enhanced/Independent);
        // otherwise (peer in Native mode, old build, no peer) nobody would switch, so this Mac does it.
        let peerDrives = source == .universalControl && config.inputSourceSync == .synchronized
            && peers.contains { $0.state == .established && ($0.info?.mode == OperatingMode.enhanced.rawValue || $0.info?.mode == OperatingMode.independent.rawValue) }
        for a in actions {
            switch a {
            case let .setCapsLock(on):
                capsLockExpected = on
                CapsLockHID.setCapsLock(on)
                // The system applies its own toggle right after our callback or, as seen on macOS 26.5, 75 ms later;
                // assert again after both (and before the shortest hold threshold, 0.2 s).
                for delay in [0.03, 0.12] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        if self?.capsLockExpected == on { CapsLockHID.setCapsLock(on) }
                    }
                }
            case .toggleLanguage where !peerDrives:
                let (outcome, msg) = language.toggle(now: uptimeSeconds())
                guardCapsTarget(outcome)
                record(outcome, pressedAt: pressedAt)
                if let msg, config.inputSourceSync == .synchronized { peerManager.broadcast(msg, capability: "lang") }
            case .revertLanguage where !peerDrives:
                if let (outcome, msg) = language.revert(now: uptimeSeconds()) {
                    guardCapsTarget(outcome)
                    record(outcome, pressedAt: pressedAt)
                    if let msg, config.inputSourceSync == .synchronized { peerManager.broadcast(msg, capability: "lang") }
                }
            default: break
            }
        }
    }

    static let capsGuardWindow: TimeInterval = 0.5

    /// Hold `outcome`'s source until shortly after Caps Lock is released (open-ended while it is still down).
    private func guardCapsTarget(_ outcome: SwitchOutcome) {
        switch outcome {
        case let .switched(id, _), let .alreadyActive(id):
            capsTarget = (id, uptimeSeconds() + (capsDown ? 5 : Self.capsGuardWindow))
        default: capsTarget = nil
        }
    }

    /// True if a change away from the Caps Lock target was reverted (it came from macOS's own Caps Lock switching).
    private func enforceCapsTarget() -> Bool {
        guard let g = capsTarget else { return false }
        if let until = g.until, uptimeSeconds() > until { capsTarget = nil; return false }
        guard let cur = tis.currentSource(), cur.id != g.id,
              let target = tis.selectableSources().first(where: { $0.id == g.id }) else { return false }
        capsTarget = nil // revert once; a later change is the user's
        if !systemCapsSwitchSeen {
            systemCapsSwitchSeen = true
            EventLog.shared.add("capslock", "macOS Caps Lock input switching is also on; kept UC Fix's choice. Turning it off in Keyboard settings avoids the flicker.")
        }
        _ = language.apply(target, now: uptimeSeconds())
        refreshSources()
        return true
    }

    @Published private(set) var systemCapsSwitchSeen = false

    private func record(_ outcome: SwitchOutcome, pressedAt: TimeInterval) {
        let ms = (uptimeSeconds() - pressedAt) * 1000
        switch outcome {
        case let .switched(id, attempts):
            if ms >= 0 && ms < 5000 { capsSwitchMs.add(ms) }
            lastSwitch = L("Switched to {name} in {ms} ms", ["name": name(of: id), "ms": String(format: "%.1f", ms)])
                + (attempts > 1 ? " (" + L("retried") + ")" : "")
        case let .alreadyActive(id): lastSwitch = L("Already {name}", ["name": name(of: id)])
        case let .failed(target, _):
            switchFailures += 1
            lastSwitch = L("Could not switch to {name}", ["name": name(of: target)])
            EventLog.shared.add("language", "Input source switch failed")
        case let .noSource(lang):
            switchFailures += 1
            lastSwitch = L("No {lang} input source is enabled", ["lang": lang.rawValue])
        }
        refreshSources()
    }

    private func name(of id: String) -> String { availableSources.first { $0.id == id }?.name ?? id }

    private func sourceChanged() {
        if config.mode != .native, !config.paused, enforceCapsTarget() { return }
        refreshSources()
        // A peer's Caps Lock press via Universal Control: macOS may switch here before the peer's explicit target
        // arrives. Don't broadcast that; the peer's target wins.
        if capsSource == .universalControl, capsPressRecent { return }
        guard config.mode != .native, !config.paused, config.inputSourceSync == .synchronized,
              let msg = language.sourceDidChange(now: uptimeSeconds()) else { return }
        peerManager.broadcast(msg, capability: "lang")
    }

    func refreshSources() {
        currentSource = tis.currentSource()
        availableSources = tis.selectableSources()
    }

    func selectSource(_ id: String) {
        if let s = availableSources.first(where: { $0.id == id }) { record(language.apply(s, now: uptimeSeconds()), pressedAt: uptimeSeconds()) }
    }

    // MARK: Network wiring

    private func wireNetwork() {
        peerManager.onPeersChanged = { [weak self] snaps in
            guard let self else { return }
            peers = snaps
            let connected = Set(snaps.filter { $0.state == .established }.compactMap(\.deviceID))
            pipeline.settings.write { $0.connected = connected }
            for s in snaps where s.state == .established { if let id = s.deviceID, let info = s.info { placeInWorld(id, info) } }
        }
        peerManager.onDiscovered = { [weak self] in self?.discovered = $0 }
        peerManager.onListenerState = { [weak self] in self?.listenerState = $0 }
        peerManager.onPairingRequest = { [weak self] link, code, name in self?.askPairing(link: link, code: code, name: name) }
        peerManager.onEstablished = { [weak self] peer, newlyPaired in self?.established(peer, newlyPaired: newlyPaired) }
        peerManager.onLinkClosed = { [weak self] id in
            guard let self, let id else { return }
            if pipeline.currentTarget == id { pipeline.endControl(reason: "connection lost") }
            peerManager.queue.async { if self.injector.controllingPeer == id { self.injector.end(reason: "connection lost") } }
            files.peerLost(id)
            peerLanguages[id] = nil
        }
        peerManager.onMessage = { [weak self] m, peer in self?.received(m, from: peer) }
    }

    /// Called on the network queue. Input is injected right here (no main-thread hop); the rest goes to main.
    private func received(_ m: Message, from peer: PeerIdentity) {
        switch m.priority {
        case .input:
            injector.handle(m, from: peer.deviceID)
            if case .controlBegin = m { DispatchQueue.main.async { self.controlTarget = nil } }
        default:
            DispatchQueue.main.async { [weak self] in self?.receivedOnMain(m, from: peer) }
        }
    }

    private func receivedOnMain(_ m: Message, from peer: PeerIdentity) {
        switch m {
        case let .setInputSource(seq, lang, id):
            guard config.mode != .native, config.inputSourceSync == .synchronized, !config.paused else {
                // Tell the sender it was not applied (and where we are), instead of silently ignoring it.
                refreshSources()
                if let cur = currentSource {
                    peerManager.send(.inputSourceState(seq: seq, language: LanguageEngine.classify(cur), sourceID: cur.id, applied: false), to: peer.deviceID)
                }
                return
            }
            guard let outcome = language.handleRemote(seq: seq, language: lang, sourceID: id, origin: peer.deviceID, now: uptimeSeconds()) else { return }
            let applied: Bool
            switch outcome { case .switched, .alreadyActive: applied = true; default: applied = false; switchFailures += 1 }
            // A peer's Caps Lock press reaches this Mac through Universal Control too, and macOS toggles on its key-up.
            if capsPressRecent { guardCapsTarget(outcome) }
            refreshSources()
            if let cur = currentSource {
                peerManager.send(.inputSourceState(seq: seq, language: LanguageEngine.classify(cur), sourceID: cur.id, applied: applied), to: peer.deviceID)
            }
        case let .inputSourceState(_, lang, id, applied):
            peerLanguages[peer.deviceID] = PeerLanguage(language: lang, sourceID: id, applied: applied)
        case let .clipboard(p):
            if config.clipboardSync { clipboard.receive(p) }
        case let .fileOffer(o):
            files.handleOffer(o, from: peer.deviceID, peerName: peer.name, enabled: config.fileTransfer)
        case let .fileResponse(id, accept): files.handleResponse(id: id, accept: accept)
        case let .fileChunk(id, off, data): files.handleChunk(id: id, offset: off, data: data, from: peer.deviceID)
        case let .fileCancel(id): files.handleCancel(id: id)
        case let .deviceInfo(info): placeInWorld(peer.deviceID, info)
        default: break
        }
    }

    private func established(_ peer: PeerIdentity, newlyPaired: Bool) {
        language.resetOrigin(peer.deviceID)
        if newlyPaired {
            trustedPeers.removeAll { $0.deviceID == peer.deviceID }
            trustedPeers.append(TrustedPeer(deviceID: peer.deviceID, name: peer.name, publicKey: peer.publicKey, pairedAt: Date()))
            saveTrusted()
            pairingOpen = false
            EventLog.shared.add("security", "Paired with \(peer.name)")
        }
        // Converge input sources once per connection: only the lower device ID pushes its state (no swap).
        if config.mode != .native, config.inputSourceSync == .synchronized, identity.deviceID < peer.deviceID,
           let msg = language.resyncMessage() {
            peerManager.send(msg, to: peer.deviceID)
        }
    }

    private func askPairing(link: UUID, code: String, name: String) {
        let alert = NSAlert()
        alert.messageText = L("Pair with “{name}”?", ["name": name])
        let spaced = "\(code.prefix(3)) \(code.suffix(3))"
        alert.informativeText = L("Check that the other Mac shows the same code:\n\n{code}\n\nOnly confirm if the codes match. Paired Macs can send keyboard and mouse input to each other in Independent mode.", ["code": spaced])
        alert.addButton(withTitle: L("Codes Match — Pair"))
        alert.addButton(withTitle: L("Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        peerManager.confirmPairing(linkID: link, accept: alert.runModal() == .alertFirstButtonReturn)
    }

    func openPairing() {
        pairingOpen = true
        peerManager.openPairingWindow()
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in self?.pairingOpen = false }
    }

    func pair(with d: DiscoveredPeer) {
        openPairing()
        peerManager.connect(to: d.endpoint, pairing: true)
    }

    func connectManually(_ address: String, pairing: Bool) -> Bool {
        let parts = address.split(separator: ":")
        guard parts.count >= 2, let port = UInt16(parts.last!) else { return false }
        let host = parts.dropLast().joined(separator: ":").trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if pairing { openPairing() }
        peerManager.connect(host: host, port: port, pairing: pairing)
        return true
    }

    func forget(_ p: TrustedPeer) {
        trustedPeers.removeAll { $0.deviceID == p.deviceID }
        saveTrusted()
        peerManager.disconnect(deviceID: p.deviceID)
        config.screenWorld.devices.removeAll { $0.deviceID == p.deviceID }
        EventLog.shared.add("security", "Removed trusted device")
    }

    func rename(_ p: TrustedPeer, to name: String) {
        guard let i = trustedPeers.firstIndex(where: { $0.deviceID == p.deviceID }), !name.isEmpty else { return }
        trustedPeers[i].name = String(name.prefix(64))
        saveTrusted()
    }

    private func saveTrusted() {
        if !ephemeral, !keychainUnavailable, let d = try? JSONEncoder().encode(trustedPeers) { KeychainStore.save(d, "trusted-peers") }
        peerManager.setTrusted(trustedPeers.map(\.publicKey))
    }

    func displayName(_ id: String) -> String {
        trustedPeers.first { $0.deviceID == id }?.name ?? peers.first { $0.deviceID == id }?.name ?? id
    }

    // MARK: Screen world (Independent mode arrangement)

    private func refreshDisplaysInWorld() {
        let rects = SystemMonitor.displays().rects
        var w = config.screenWorld
        if let i = w.devices.firstIndex(where: { $0.deviceID == identity.deviceID }) {
            w.devices[i].displays = rects; w.devices[i].offsetX = 0; w.devices[i].offsetY = 0
        } else {
            w.devices.insert(DevicePlacement(deviceID: identity.deviceID, displays: rects), at: 0)
        }
        if w != config.screenWorld { config.screenWorld = w }
    }

    private func placeInWorld(_ id: String, _ info: DeviceInfo) {
        var w = config.screenWorld
        if let i = w.devices.firstIndex(where: { $0.deviceID == id }) {
            guard w.devices[i].displays != info.displays else { return }
            w.devices[i].displays = info.displays
        } else {
            // New peer: place it to the right of everything, vertically aligned, then snap.
            let maxX = w.devices.compactMap(\.worldBounds).map(\.maxX).max() ?? 0
            let minX = info.displays.map(\.minX).min() ?? 0, minY = info.displays.map(\.minY).min() ?? 0
            w.devices.append(DevicePlacement(deviceID: id, displays: info.displays, offsetX: maxX - minX, offsetY: -minY))
        }
        w.snap(id)
        config.screenWorld = w
    }

    func moveDevice(_ id: String, dx: Double, dy: Double, snap: Bool) {
        guard id != identity.deviceID, let i = config.screenWorld.devices.firstIndex(where: { $0.deviceID == id }) else { return }
        var w = config.screenWorld
        w.devices[i].offsetX += dx; w.devices[i].offsetY += dy
        if snap { w.snap(id) }
        config.screenWorld = w
    }

    // MARK: System events -> recovery

    private func wireSystem() {
        system.onSleep = { [weak self] in
            guard let self else { return }
            pipeline.endControl(reason: "sleep")
            peerManager.queue.async { self.injector.end(reason: "sleep") }
            EventLog.shared.add("power", "System going to sleep")
        }
        system.onWake = { [weak self] in
            guard let self else { return }
            EventLog.shared.add("power", "System woke")
            if config.releaseStuckModifiersOnWake, permissions.accessibility { Injector.clearStuckModifiers() }
            capsLockExpected = CapsLockHID.capsLockState()
            restartTap()
            restartCapsMonitor()
            recover(reason: "wake")
        }
        system.onLock = { [weak self] in
            guard let self else { return }
            pipeline.endControl(reason: "screen locked")
            peerManager.queue.async {
                self.injector.gate.write { $0.screenLocked = true }
                self.injector.end(reason: "screen locked")
            }
        }
        system.onUnlock = { [weak self] in
            guard let self else { return }
            injector.gate.write { $0.screenLocked = SystemMonitor.screenLocked }
            recover(reason: "unlock")
        }
        system.onNetworkChange = { [weak self] s in
            EventLog.shared.add("network", "Network changed: \(s.interfaces.joined(separator: ", "))")
            if s.satisfied { self?.recover(reason: "network change") }
        }
        system.onDisplaysChange = { [weak self] in
            guard let self else { return }
            refreshDisplaysInWorld()
            peerManager.broadcast(.deviceInfo(localInfo()))
        }
        system.start()
    }

    func recover(reason: String) {
        recoveries += 1
        EventLog.shared.add("recovery", "Recovery started (\(reason))")
        peerManager.recoverNow()
        if config.mode != .native, config.inputSourceSync == .synchronized, let msg = language.resyncMessage() {
            for id in peerManager.connectedPeerIDs() where identity.deviceID < id { peerManager.send(msg, to: id) }
        }
    }

    /// Menu item / ⌃⌥⌘⎋: give control back to this Mac, release everything everywhere, pause input features.
    func emergencyRelease() {
        pipeline.endControl(reason: "emergency")
        peerManager.queue.async { self.injector.end(reason: "emergency") }
        peerManager.broadcast(.releaseAll)
        capsLockExpected = CapsLockHID.capsLockState()
        if permissions.accessibility { Injector.clearStuckModifiers() }
        config.paused = true
        EventLog.shared.add("input", "Emergency release: all input released, UC Fix paused")
    }

    // MARK: Sampling

    /// Settings window on screen: refresh every 2 s. Otherwise every 30 s and only what the app itself needs
    /// (permission pickup, lock fallback; 2 s while a needed permission is missing) — the diagnostics shown in the UI aren't computed.
    var uiVisible = false {
        didSet {
            guard uiVisible != oldValue else { return }
            if uiVisible { sampleCount = 0 } // read Wi-Fi/process/app lists right away, not values from the last opening
            peerManager.setLiveStats(uiVisible)
            scheduleSampling()
        }
    }

    private var fastSampling = false

    private var permissionPending: Bool {
        guard config.mode != .native else { return false }
        return !permissions.accessibility || (config.capsLockPolicy != .system && !permissions.inputMonitoring)
    }

    private func scheduleSampling() {
        timer?.invalidate()
        // Fast while the window shows live values or while a permission the current settings need is still missing
        // (the user is probably granting it right now; the feature should start promptly).
        fastSampling = uiVisible || permissionPending
        let interval: TimeInterval = fastSampling ? 2 : 30
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.sample() }
        t.tolerance = interval / 4 // let macOS coalesce the wakeup with others (battery)
        RunLoop.main.add(t, forMode: .common)
        timer = t
        sample()
    }

    private func sample() {
        let perms = (accessibility: Permissions.accessibility, inputMonitoring: Permissions.inputMonitoring)
        if perms != permissions {
            permissions = perms
            // Granted or revoked: rebuild the tap (its mask depends on Input Monitoring) and the Caps Lock monitor.
            restartTap()
            restartCapsMonitor()
        }
        if fastSampling != (uiVisible || permissionPending) { scheduleSampling(); return }
        if !tapActive, config.mode != .native, permissions.accessibility { restartTap() }
        if !capsMonitorActive, config.mode != .native, config.capsLockPolicy != .system, permissions.inputMonitoring { restartCapsMonitor() }
        // Lock/unlock notifications drive the gate; this WindowServer query is only a fallback.
        let locked = SystemMonitor.screenLocked
        injector.gate.write { $0.screenLocked = locked }
        guard uiVisible else { return }
        let awdl = SystemMonitor.interfaceUp("awdl0")
        let load = SystemMonitor.loadAverage1m
        let secure = SystemMonitor.secureInput
        var m = metrics
        m.appCPU = system.appCPUPercent()
        m.appMemoryMB = SystemMonitor.appMemoryMB
        m.loadAverage = load
        if let tap {
            let s = tap.stats.read { $0 }
            m.tapProcessing = s.processingMicros.summary(); m.tapTimeouts = s.timeoutsRecovered; m.tapEvents = s.eventsSeen
        }
        m.capsSwitch = capsSwitchMs.summary()
        let st = pipeline.stutter.read { $0 }
        m.stutters10Min = st.detector.count(since: uptimeSeconds() - 600)
        m.stutterTotal = st.detector.events.count
        m.stuttersWithAWDL = st.withAWDL; m.stuttersWithLoad = st.withLoad
        m.mouseMoves = st.detector.movesSeen
        (m.disconnects, m.reconnects) = peerManager.totals()
        m.recoveries = recoveries
        m.injectorBlocked = peerManager.queue.sync { injector.blockedEvents }
        m.awdlUp = awdl
        m.secureInput = secure; m.screenLocked = locked
        // Process-list scan, CoreWLAN and running-app reads cost more; every 10 s while visible is plenty.
        sampleCount += 1
        if sampleCount % 5 == 1 {
            m.wifi = SystemMonitor.wifi()
            m.ucRunning = SystemMonitor.universalControlRunning
            m.conflicting = SystemMonitor.conflictingApps
        }
        if let cpu = m.appCPU { cpuHistory.append(cpu); if cpuHistory.count > 150 { cpuHistory.removeFirst() } }
        m.cpuHistory = cpuHistory
        metrics = m
        findings = DiagnosticAnalyzer.analyze(snapshot())
    }

    func snapshot() -> DiagnosticSnapshot {
        let m = metrics
        let compat = peers.compactMap(\.info).flatMap { Compatibility.check(local: localInfo(), remote: $0) }.map { "\($0)" }
        return DiagnosticSnapshot(
            osVersion: SystemMonitor.osVersion, architecture: SystemMonitor.architecture,
            accessibilityGranted: permissions.accessibility, inputMonitoringGranted: permissions.inputMonitoring,
            eventTapActive: tapActive, eventTapTimeouts: m.tapTimeouts, secureInputActive: m.secureInput,
            screenLocked: m.screenLocked, universalControlProcessRunning: m.ucRunning, awdlInterfaceUp: m.awdlUp,
            wifiChannel: m.wifi.channel, wifiBand: m.wifi.band, networkInterfaces: system.network.interfaces,
            vpnLikelyActive: system.network.vpnLikely, loadAverage1m: m.loadAverage,
            cpuCount: ProcessInfo.processInfo.activeProcessorCount, appCPUPercent: m.appCPU, appMemoryMB: m.appMemoryMB,
            tapProcessingP99Micros: m.tapProcessing?.p99, stuttersLast10Min: m.stutters10Min,
            stuttersCoincidingWithAWDL: m.stuttersWithAWDL, stuttersCoincidingWithLoad: m.stuttersWithLoad,
            mouseMovesObserved: m.mouseMoves, conflictingApps: m.conflicting,
            peersConnected: peers.filter { $0.state == .established }.count,
            peerRttP95Ms: peers.compactMap(\.rtt?.p95).max(), peerJitterMs: peers.compactMap(\.jitterMs).max(),
            peerHeartbeatLoss: peers.compactMap(\.heartbeatLoss).max(), inputSourceSwitchFailures: switchFailures,
            capsLockSystemSwitchEnabled: systemCapsSwitchSeen ? true : nil, compatibilityIssues: compat, mode: config.mode.rawValue)
    }

    /// Redacted JSON report: snapshot, findings, event history. No input content exists to leak.
    func diagnosticReport() -> Data {
        struct Report: Encodable {
            var generated: Date; var appVersion: String; var snapshot: DiagnosticSnapshot; var findings: [Finding]
            var tapProcessingMicros: [String: Double]?; var capsSwitchMs: [String: Double]?; var events: [EventLog.Entry]
        }
        func dict(_ s: SampleWindow.Summary?) -> [String: Double]? {
            s.map { ["count": Double($0.count), "median": $0.median, "p95": $0.p95, "p99": $0.p99, "max": $0.max] }
        }
        let snap = snapshot()
        let r = Report(generated: Date(), appVersion: UpdateService.currentVersion, snapshot: snap, findings: DiagnosticAnalyzer.analyze(snap),
                       tapProcessingMicros: dict(metrics.tapProcessing), capsSwitchMs: dict(metrics.capsSwitch),
                       events: EventLog.shared.entries)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        let raw = String(data: (try? e.encode(r)) ?? Data(), encoding: .utf8) ?? ""
        let names = [Self.deviceName] + trustedPeers.map(\.name) + peers.map(\.name)
        return Data(Redactor.redact(raw, names: names).utf8)
    }

    func importConfig(_ data: Data) throws {
        var c = try AppConfig.load(from: data)
        c.screenWorld = config.screenWorld // arrangement is per-Mac
        config = c
    }
}
