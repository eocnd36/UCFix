import AppKit
import CryptoKit
import UCFixCore

/// Real-system checks that run on one Mac (not mocks). Printed results are copied into docs/TEST_RESULTS.md.
enum SelfTest {
    /// Toggles Korean<->English with the real TIS API, verifies each switch, measures time, restores the original source.
    static func inputSources() -> Int32 {
        let tis = TISInputSources()
        let eng = LanguageEngine(system: tis)
        guard let original = tis.currentSource() else { print("FAIL no current input source"); return 1 }
        print("sources:", tis.selectableSources().map { "\($0.id) [\(LanguageEngine.classify($0).rawValue)]" })
        guard eng.source(for: .korean) != nil, eng.source(for: .english) != nil else {
            print("SKIP Korean and English sources must both be enabled"); return 0
        }
        var w = SampleWindow(capacity: 64)
        var failures: Int32 = 0
        for i in 0..<20 {
            let t0 = uptimeNanos()
            let (outcome, msg) = eng.toggle(now: uptimeSeconds())
            let ms = Double(uptimeNanos() - t0) / 1e6
            switch outcome {
            case .switched: w.add(ms)
            default: failures += 1; print("FAIL toggle \(i): \(outcome)")
            }
            if case let .setInputSource(_, lang, id)? = msg, tis.currentSource()?.id != id { failures += 1; print("FAIL \(lang) not active") }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        // Remote request path: explicit target, duplicate must be a no-op.
        let target = eng.source(for: .korean)!
        _ = eng.handleRemote(seq: 1, language: .korean, sourceID: target.id, origin: "selftest", now: uptimeSeconds())
        let dup = eng.handleRemote(seq: 1, language: .korean, sourceID: target.id, origin: "selftest", now: uptimeSeconds())
        if dup != nil || tis.currentSource()?.id != target.id { failures += 1; print("FAIL duplicate remote request changed state") }
        // After Settings has been open and closed, AppKit suspends distributed notifications; ours must still arrive.
        let dnc = DistributedNotificationCenter.default()
        var heard = false
        let observer = DistributedObserver("app.ucfix.selftest") { heard = true }
        dnc.suspended = true
        dnc.postNotificationName(.init("app.ucfix.selftest"), object: nil, userInfo: nil, deliverImmediately: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        dnc.suspended = false
        withExtendedLifetime(observer) {}
        if heard { print("notifications arrive while the app is in the background") } else { failures += 1; print("FAIL notification lost while suspended") }
        _ = eng.apply(original, now: uptimeSeconds())
        let restored = tis.currentSource()?.id == original.id
        if !restored { failures += 1 }
        if let s = w.summary() {
            print(String(format: "TIS toggle+verify ms: median=%.2f p95=%.2f p99=%.2f max=%.2f n=%d", s.median, s.p95, s.p99, s.max, s.count))
        }
        print("restored original source (\(original.id)): \(restored)")
        print(failures == 0 ? "PASS input sources" : "FAIL input sources (\(failures))")
        return failures
    }

    /// Two PeerManagers over real loopback TCP (Network.framework): handshake, SAS pairing, encrypted input, RTT.
    static func network() -> Int32 {
        let idA = DeviceIdentity(), idB = DeviceIdentity()
        func info(_ n: String) -> DeviceInfo {
            DeviceInfo(name: n, osVersion: SystemMonitor.osVersion, architecture: SystemMonitor.architecture, appVersion: "test",
                       displays: [], displayScales: [], mouseScaling: nil, scrollNatural: nil, capabilities: AppModel.capabilities, mode: "independent")
        }
        let a = PeerManager(identity: idA, name: "A", capabilities: AppModel.capabilities, trusted: [], localInfo: { info("A") })
        let b = PeerManager(identity: idB, name: "B", capabilities: AppModel.capabilities, trusted: [], localInfo: { info("B") })
        var codes: [String] = []
        var established = 0
        var received: [Message] = []
        var lostKeysReleased = false
        a.onPairingRequest = { link, code, _ in codes.append(code); a.confirmPairing(linkID: link, accept: true) }
        b.onPairingRequest = { link, code, _ in codes.append(code); b.confirmPairing(linkID: link, accept: true) }
        a.onEstablished = { _, _ in established += 1 }
        b.onEstablished = { _, _ in established += 1 }
        var snaps: [PeerSnapshot] = []
        a.onPeersChanged = { snaps = $0 }
        var tracker = KeyStateTracker()
        b.onMessage = { m, _ in
            if m.priority == .input { _ = tracker.admit(m); DispatchQueue.main.async { received.append(m) } }
        }
        b.onLinkClosed = { _ in lostKeysReleased = !tracker.releaseAll().isEmpty }
        a.setLiveStats(true) // RTT snapshots are only published when someone shows them
        a.start(port: 0, advertise: false, browse: false)
        b.start(port: 0, advertise: false, browse: false)
        b.openPairingWindow()
        func spin(_ s: Double, until: () -> Bool) { let end = Date().addingTimeInterval(s); while !until() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) } }
        spin(3) { b.listenPort != nil }
        guard let port = b.listenPort else { print("FAIL listener did not start"); return 1 }
        a.connect(host: "127.0.0.1", port: port, pairing: true)
        spin(5) { established == 2 }
        var failures: Int32 = 0
        if established != 2 { print("FAIL handshake/pairing (established=\(established))"); return 1 }
        if codes.count != 2 || codes[0] != codes[1] { failures += 1; print("FAIL SAS codes differ \(codes)") }
        print("paired with matching SAS code: \(codes.first ?? "-")")
        let bID = idB.deviceID
        let sent: [Message] = [.controlBegin(x: 10, y: 10), .key(code: 56, down: true, flags: ModifierFlags.shift, isRepeat: false),
                               .key(code: 0, down: true, flags: ModifierFlags.shift, isRepeat: false),
                               .key(code: 0, down: false, flags: ModifierFlags.shift, isRepeat: false),
                               .button(index: 0, down: true, clickCount: 1, x: 10, y: 10)]
        for m in sent { a.sendOrdered(m, to: bID) }
        for i in 0..<300 { a.sendPointer(x: Float(i), y: 1, dx: 1, dy: 0, to: bID) }
        a.sendOrdered(.button(index: 0, down: false, clickCount: 1, x: 300, y: 1), to: bID)
        spin(3) { received.last == .button(index: 0, down: false, clickCount: 1, x: 300, y: 1) }
        let nonPointer = received.filter { if case .pointer = $0 { return false }; return true }
        if Array(nonPointer.prefix(sent.count)) != sent { failures += 1; print("FAIL order: \(nonPointer.map(\.kindName))") }
        var pointers = 0, sumDX: Float = 0, lastX: Float = -1
        for case let .pointer(x, _, dx, _) in received { pointers += 1; sumDX += dx; lastX = x }
        if sumDX != 300 || lastX != 299 { failures += 1; print("FAIL merged pointer lost movement: sum dx=\(sumDX) last x=\(lastX)") }
        print("pointer moves sent 300, delivered \(pointers) frames (merged under backpressure), total dx=\(sumDX), final x=\(lastX); key/button order preserved")
        spin(6) { false } // heartbeats -> RTT samples
        if let p = snaps.first(where: { $0.state == .established }), let r = p.rtt {
            print(String(format: "loopback RTT ms (heartbeat): median=%.3f p95=%.3f p99=%.3f max=%.3f n=%d jitter=%.3f", r.median, r.p95, r.p99, r.max, r.count, p.jitterMs ?? -1))
        } else { failures += 1; print("FAIL no RTT samples") }
        a.disconnect(deviceID: bID) // a holds Shift down on b: b must release it
        spin(2) { lostKeysReleased }
        if !lostKeysReleased { failures += 1; print("FAIL held Shift was not released on disconnect") } else { print("disconnect released held keys on receiver") }
        // The other Mac goes away for longer than one retry, then comes back on the same port.
        established = 0
        a.connect(host: "127.0.0.1", port: port, pairing: false)
        spin(5) { established == 2 }
        b.stop()
        spin(2.5) { false } // retries at ~0.5 s and ~1.5 s fail
        let b2 = PeerManager(identity: idB, name: "B", capabilities: AppModel.capabilities, trusted: [idA.publicKey], localInfo: { info("B") })
        established = 0
        b2.onEstablished = { _, _ in established += 1 }
        b2.start(port: port, advertise: false, browse: false)
        spin(20) { established == 2 }
        if established == 2 { print("reconnected after several failed retries") } else { failures += 1; print("FAIL no reconnection after a failed retry") }
        a.stop(); b2.stop()
        print(failures == 0 ? "PASS network" : "FAIL network (\(failures))")
        return failures
    }
}

// MARK: - Test against a real paired Mac

extension SelfTest {
    /// Connects to every paired Mac found on the LAN with this Mac's real identity (Keychain) and measures the link
    /// and the input-source sync round trip. Restores the peer's input source. Run with the menu bar app quit,
    /// otherwise the peer keeps the app's link and closes this one as a duplicate.
    /// `UCFix --peer-test [seconds]`
    static func peers(seconds: Double, interval: Double = 1) -> Int32 {
        let me = ProcessInfo.processInfo.processIdentifier
        if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == "app.ucfix.UCFix" && $0.processIdentifier != me }) {
            print("ABORT quit the running UC Fix first (it holds the link to the peer)"); return 2
        }
        guard let raw = KeychainStore.load("identity"), let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
            print("ABORT no identity in the Keychain (pair from the app first, or Keychain access was denied)"); return 2
        }
        let trusted = (KeychainStore.load("trusted-peers").flatMap { try? JSONDecoder().decode([TrustedPeer].self, from: $0) }) ?? []
        guard !trusted.isEmpty else { print("ABORT no paired Macs"); return 2 }
        let identity = DeviceIdentity(signingKey: key)
        print("this Mac: \(identity.deviceID) macOS \(SystemMonitor.osVersion) \(SystemMonitor.architecture); paired: \(trusted.map { "\($0.name) (\($0.deviceID))" })")

        let d = SystemMonitor.displays()
        let local = DeviceInfo(name: AppModel.deviceName, osVersion: SystemMonitor.osVersion, architecture: SystemMonitor.architecture,
                               appVersion: UpdateService.currentVersion, displays: d.rects, displayScales: d.scales,
                               mouseScaling: SystemMonitor.mouseScaling, scrollNatural: SystemMonitor.scrollNatural,
                               capabilities: AppModel.capabilities, mode: "test")
        let pm = PeerManager(identity: identity, name: AppModel.deviceName, capabilities: AppModel.capabilities,
                             trusted: trusted.map(\.publicKey), localInfo: { local })
        pm.autoReconnect = false
        pm.heartbeatInterval = interval
        pm.peerTimeout = max(4, interval * 4)
        let t0 = uptimeSeconds()
        var established: [String: Double] = [:]
        var infos: [String: DeviceInfo] = [:]
        var pushed: [String: (LanguageClass, String)] = [:]
        var replies: [String: [UInt32: (LanguageClass, String, Bool, TimeInterval)]] = [:]
        var snaps: [PeerSnapshot] = []
        var dialed = Set<String>()
        pm.onDiscovered = { list in
            for p in list where trusted.contains(where: { $0.deviceID == p.deviceID }) && dialed.insert(p.deviceID).inserted {
                print("found \(p.name) via Bonjour, connecting…")
                pm.connect(to: p.endpoint, pairing: false)
            }
        }
        pm.onEstablished = { peer, _ in established[peer.deviceID] = uptimeSeconds() - t0; print(String(format: "connected to %@ in %.0f ms (encrypted, protocol v%d, capabilities %@)", peer.name, (uptimeSeconds() - t0) * 1000, peer.protocolVersion, peer.capabilities.joined(separator: ","))) }
        pm.onPeersChanged = { snaps = $0 }
        pm.onLinkClosed = { id in print("link closed: \(id ?? "?")") }
        pm.onMessage = { m, peer in
            let now = uptimeSeconds()
            DispatchQueue.main.async {
                switch m {
                case let .deviceInfo(i): infos[peer.deviceID] = i
                case let .setInputSource(_, lang, id): pushed[peer.deviceID] = (lang, id)
                case let .inputSourceState(seq, lang, id, applied): replies[peer.deviceID, default: [:]][seq] = (lang, id, applied, now)
                default: break
                }
            }
        }
        pm.setLiveStats(true)
        pm.start(port: 0, advertise: false, browse: true)
        func spin(_ s: Double, until: () -> Bool = { false }) {
            let end = Date().addingTimeInterval(s)
            while !until() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }
        spin(15) { !established.isEmpty && established.count == dialed.count }
        guard !established.isEmpty else { print("FAIL no paired Mac connected within 15 s (is UC Fix running there? same network?)"); pm.stop(); return 1 }
        spin(2)
        var failures: Int32 = 0

        for (id, _) in established {
            let name = trusted.first { $0.deviceID == id }?.name ?? id
            print("\n== \(name) ==")
            if let i = infos[id] {
                print("peer: macOS \(i.osVersion) (\(OSVersion(i.osVersion)?.marketingName ?? "?")) \(i.architecture), UC Fix \(i.appVersion), mode \(i.mode), displays \(i.displays.count), mouse speed \(i.mouseScaling.map { String($0) } ?? "n/a"), natural scroll \(i.scrollNatural.map { String($0) } ?? "n/a")")
                let issues = Compatibility.check(local: local, remote: i)
                print("compatibility: \(issues.isEmpty ? "no issues" : issues.map { "\($0)" }.joined(separator: "; "))")
            } else { failures += 1; print("FAIL no deviceInfo received") }
        }

        print("\nmeasuring link for \(Int(seconds)) s, ping every \(Int(interval * 1000)) ms …")
        spin(seconds)
        for s in snaps where s.state == .established {
            if let r = s.rtt {
                print(String(format: "%@ RTT ms: median %.2f · P95 %.2f · P99 %.2f · max %.2f (n=%d) · jitter %.2f · heartbeat loss %@", s.name, r.median, r.p95, r.p99, r.max, r.count, s.jitterMs ?? -1, s.heartbeatLoss.map { String(format: "%.1f%%", $0 * 100) } ?? "n/a"))
            } else { failures += 1; print("FAIL \(s.name): no RTT samples") }
        }

        let lang = LanguageEngine(system: TISInputSources())
        for (id, _) in established {
            let name = trusted.first { $0.deviceID == id }?.name ?? id
            print("\ninput-source sync with \(name) (peer pushed its current source on connect: \(pushed[id].map { "\($0.1)" } ?? "no — sync off or Native mode there"))")
            var seq: UInt32 = 0
            var rtts = SampleWindow(capacity: 32)
            var appliedCount = 0, answered = 0
            for i in 0..<8 {
                let target: LanguageClass = i % 2 == 0 ? .korean : .english
                let sourceID = lang.source(for: target)?.id ?? (target == .korean ? "com.apple.inputmethod.Korean.2SetKorean" : "com.apple.keylayout.ABC")
                seq += 1
                let sent = uptimeSeconds()
                pm.send(.setInputSource(seq: seq, language: target, sourceID: sourceID), to: id)
                spin(2) { replies[id]?[seq] != nil }
                if let r = replies[id]?[seq] {
                    answered += 1
                    rtts.add((r.3 - sent) * 1000)
                    let ok = r.2 && r.0 == target
                    if ok { appliedCount += 1 }
                    print("  → \(target.rawValue): peer now \(r.0.rawValue) (\(r.1)) applied=\(r.2)\(ok ? "" : "  ✗")")
                } else {
                    print("  → \(target.rawValue): no reply within 2 s")
                }
                spin(0.3)
            }
            if let s = rtts.summary() { print(String(format: "  request → peer switched + replied: median %.1f ms · P95 %.1f · max %.1f (n=%d)", s.median, s.p95, s.max, s.count)) }
            if answered == 0 {
                print("  RESULT: peer never answered. It ignores sync requests (Native mode, paused or sync off), and builds before this fix don't report that.")
                failures += 1
            } else if appliedCount < answered {
                print("  RESULT: \(answered - appliedCount)/\(answered) requests not applied (peer reports Native/paused/sync off or switch failure)")
                failures += 1
            } else {
                print("  RESULT: PASS \(appliedCount)/8 explicit switches applied and confirmed by the peer")
            }
            // Restore the peer's original source (pushed on connect), else leave the last state reported.
            if let orig = pushed[id] {
                seq += 1
                pm.send(.setInputSource(seq: seq, language: orig.0, sourceID: orig.1), to: id)
                spin(2) { replies[id]?[seq] != nil }
                print("  restored peer to \(orig.1): \(replies[id]?[seq]?.2 == true)")
            }
        }
        for (id, _) in established { pm.disconnect(deviceID: id) }
        spin(0.5)
        pm.stop()
        print(failures == 0 ? "\nPASS peer test" : "\nFAIL peer test (\(failures) issue(s))")
        return failures
    }
}
