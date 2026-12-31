import Foundation
import Network
import UCFixCore

struct PeerSnapshot: Identifiable, Equatable {
    enum State: Equatable { case connecting, handshaking, pairing(code: String), established, closed(String) }
    var linkID: UUID
    var deviceID: String?
    var name: String
    var address: String
    var outbound: Bool
    var state: State
    var info: DeviceInfo?
    var rtt: SampleWindow.Summary?
    var jitterMs: Double?
    var heartbeatLoss: Double?
    var rttHistory: [Double]
    var id: UUID { linkID }
}

struct DiscoveredPeer: Identifiable, Equatable {
    var deviceID: String
    var name: String
    var endpoint: NWEndpoint
    var id: String { deviceID }
}

/// One TCP connection to one Mac. Everything here runs on the manager's serial queue.
final class PeerLink {
    let linkID = UUID()
    let connection: NWConnection
    let session: SecureSession
    let outbound: Bool
    let address: String
    /// Who we dialed. Known before the handshake, so a dial that fails early can still be retried.
    let dialedID: String?
    var scheduler = SendScheduler()
    var coalescer = PointerCoalescer(maxInFlight: 2)
    var stats = LinkStats()
    var info: DeviceInfo?
    var state: PeerSnapshot.State = .connecting
    var lastReceive = uptimeSeconds()
    let createdAt = uptimeSeconds()
    var pingID: UInt32 = 0
    var onBulkDrained: (() -> Void)?

    init(connection: NWConnection, session: SecureSession, outbound: Bool, dialedID: String?) {
        self.connection = connection; self.session = session; self.outbound = outbound
        self.address = "\(connection.endpoint)"
        self.dialedID = dialedID
    }

    var peerID: String? { session.peer?.deviceID ?? dialedID }
}

final class PeerManager {
    static let serviceType = "_ucfix._tcp"
    let queue = DispatchQueue(label: "app.ucfix.net", qos: .userInteractive)

    // Callbacks. onMessage runs on `queue` (input path); the rest are delivered on main.
    var onMessage: ((Message, PeerIdentity) -> Void)?
    var onPeersChanged: (([PeerSnapshot]) -> Void)?
    var onDiscovered: (([DiscoveredPeer]) -> Void)?
    var onPairingRequest: ((UUID, String, String) -> Void)?
    var onEstablished: ((PeerIdentity, Bool) -> Void)?
    var onLinkClosed: ((String?) -> Void)?
    var onListenerState: ((String) -> Void)?

    private let identity: DeviceIdentity
    private let name: String
    private let capabilities: [String]
    private var trusted: Set<Data>
    private let localInfo: () -> DeviceInfo
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var links: [UUID: PeerLink] = [:]
    private var discovered: [String: DiscoveredPeer] = [:]
    private var reconnects: [String: (backoff: Backoff, work: DispatchWorkItem?)] = [:]
    private var manualAddresses: [String: NWEndpoint] = [:]
    private var pairingOpenUntil: TimeInterval = 0
    private var heartbeat: DispatchSourceTimer?
    private var warmTimer: DispatchSourceTimer?
    private var publishPending = false
    var heartbeatInterval: TimeInterval = 1
    /// RTT/jitter refresh for the UI. Off while no window shows them: state changes are still published at once.
    private var liveStats = false

    func setLiveStats(_ on: Bool) {
        queue.async { [self] in
            liveStats = on
            if on { publish() }
        }
    }
    var peerTimeout: TimeInterval = 4
    var autoReconnect = true
    private(set) var listenPort: UInt16?

    init(identity: DeviceIdentity, name: String, capabilities: [String], trusted: [Data], localInfo: @escaping () -> DeviceInfo) {
        self.identity = identity; self.name = name; self.capabilities = capabilities
        self.trusted = Set(trusted); self.localInfo = localInfo
    }

    // MARK: Lifecycle

    /// Self-tests pass `advertise: false` (and `browse: false` for loopback) so they don't collide with a running app.
    func start(port: UInt16, advertise: Bool = true, browse: Bool = true) {
        queue.async { [self] in
            startListener(port: port, advertise: advertise)
            if browse { startBrowser() }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + heartbeatInterval, repeating: heartbeatInterval, leeway: .milliseconds(Int(heartbeatInterval * 200))) // 20 % lets macOS batch the wakeup
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            heartbeat = t
        }
    }

    /// While this Mac controls `deviceID`, ping it every 100 ms. Measured on a real Wi-Fi link: idle 1 s pings saw
    /// P95 125–209 ms (Wi-Fi power save), continuous traffic P95 68 ms / median 6 ms. Keeping the radio awake makes
    /// the first move/keystroke after a pause fast. nil stops it.
    func keepWarm(_ deviceID: String?) {
        queue.async { [self] in
            warmTimer?.cancel(); warmTimer = nil
            guard let deviceID else { return }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: 0.1, leeway: .milliseconds(10))
            t.setEventHandler { [weak self] in
                guard let self, let l = links.values.first(where: { $0.peerID == deviceID && $0.session.isEstablished }) else { return }
                l.pingID &+= 1
                l.stats.pingSent(id: l.pingID, at: uptimeNanos())
                enqueue(.ping(id: l.pingID, sentNanos: uptimeNanos()), on: l)
            }
            t.resume()
            warmTimer = t
        }
    }

    func stop() {
        queue.async { [self] in
            heartbeat?.cancel(); heartbeat = nil
            warmTimer?.cancel(); warmTimer = nil
            listener?.cancel(); listener = nil
            browser?.cancel(); browser = nil
            for l in links.values { close(l, reason: "stopped", reconnect: false) }
            reconnects.values.forEach { $0.work?.cancel() }
            reconnects = [:]
        }
    }

    func setTrusted(_ keys: [Data]) {
        queue.async { [self] in
            trusted = Set(keys)
            // Drop links to peers that are no longer trusted.
            for l in links.values where l.session.isEstablished {
                if let k = l.session.peer?.publicKey, !trusted.contains(k) { close(l, reason: "untrusted", reconnect: false) }
            }
        }
    }

    func openPairingWindow(seconds: TimeInterval = 120) {
        queue.async { [self] in pairingOpenUntil = uptimeSeconds() + seconds }
    }

    func connect(to endpoint: NWEndpoint, pairing: Bool, deviceID: String? = nil) {
        queue.async { [self] in
            if pairing { pairingOpenUntil = max(pairingOpenUntil, uptimeSeconds() + 120) }
            let c = NWConnection(to: endpoint, using: Self.parameters())
            attach(c, outbound: true, dialedID: deviceID)
        }
    }

    func connect(host: String, port: UInt16, pairing: Bool) {
        guard let p = NWEndpoint.Port(rawValue: port) else { return }
        connect(to: .hostPort(host: NWEndpoint.Host(host), port: p), pairing: pairing)
    }

    func confirmPairing(linkID: UUID, accept: Bool) {
        queue.async { [self] in
            guard let l = links[linkID] else { return }
            guard accept else { close(l, reason: "pairing rejected", reconnect: false); return }
            do { try handle(events: l.session.confirmPairing(), on: l) } catch { close(l, reason: "pairing failed", reconnect: false) }
        }
    }

    func disconnect(deviceID: String) {
        queue.async { [self] in
            for l in links.values where l.peerID == deviceID { close(l, reason: "user", reconnect: false) }
            reconnects[deviceID]?.work?.cancel(); reconnects[deviceID] = nil
        }
    }

    /// Wake / network change / manual button: drop stale links and retry everything now.
    func recoverNow() {
        queue.async { [self] in
            for l in links.values where !l.session.isEstablished || uptimeSeconds() - l.lastReceive > heartbeatInterval * 2 {
                close(l, reason: "recovery", reconnect: true)
            }
            for (id, r) in reconnects { r.work?.cancel(); reconnects[id] = (Backoff(), nil); scheduleReconnect(id, immediate: true) }
            for d in discovered.values where trusted.contains(where: { DeviceIdentity.deviceID(for: $0) == d.deviceID }) {
                if !links.values.contains(where: { $0.peerID == d.deviceID }) { connect(to: d.endpoint, pairing: false, deviceID: d.deviceID) }
            }
            browser?.cancel(); startBrowser()
            EventLog.shared.add("network", "Recovery: reconnecting to trusted peers")
        }
    }

    // MARK: Sending (any thread)

    func send(_ m: Message, to deviceID: String) {
        queue.async { [self] in
            guard let l = links.values.first(where: { $0.peerID == deviceID && $0.session.isEstablished }) else { return }
            enqueue(m, on: l)
        }
    }

    func broadcast(_ m: Message, capability: String? = nil) {
        queue.async { [self] in
            for l in links.values where l.session.isEstablished {
                if let cap = capability, !(l.session.peer?.capabilities.contains(cap) ?? false) { continue }
                enqueue(m, on: l)
            }
        }
    }

    /// Pointer moves merge under backpressure; everything else is ordered behind a flush of pending moves.
    func sendPointer(x: Float, y: Float, dx: Float, dy: Float, to deviceID: String) {
        queue.async { [self] in
            guard let l = links.values.first(where: { $0.peerID == deviceID && $0.session.isEstablished }) else { return }
            if let m = l.coalescer.move(x: x, y: y, dx: dx, dy: dy) { sendPointerFrame(m, on: l) }
        }
    }

    func sendOrdered(_ m: Message, to deviceID: String) {
        queue.async { [self] in
            guard let l = links.values.first(where: { $0.peerID == deviceID && $0.session.isEstablished }) else { return }
            if let p = l.coalescer.flush() { sendPointerFrame(p, on: l) }
            enqueue(m, on: l)
        }
    }

    func setBulkDrainedHandler(deviceID: String, _ handler: (() -> Void)?) {
        queue.async { [self] in links.values.first { $0.peerID == deviceID }?.onBulkDrained = handler }
    }

    func isConnected(_ deviceID: String) -> Bool {
        queue.sync { links.values.contains { $0.peerID == deviceID && $0.session.isEstablished } }
    }

    func connectedPeerIDs() -> [String] {
        queue.sync { links.values.filter(\.session.isEstablished).compactMap(\.peerID) }
    }

    // MARK: Internals (queue)

    static func parameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        let p = NWParameters(tls: nil, tcp: tcp)
        // Universal Control also works over AWDL when the Macs share no network; without this we wouldn't find them there.
        p.includePeerToPeer = true
        p.serviceClass = .interactiveVoice
        return p
    }

    private func startListener(port: UInt16, advertise: Bool = true) {
        do {
            let l = try NWListener(using: Self.parameters(), on: port == 0 ? .any : NWEndpoint.Port(rawValue: port) ?? .any)
            if advertise {
                l.service = NWListener.Service(name: name, type: Self.serviceType, domain: nil,
                                               txtRecord: NWTXTRecord(["id": identity.deviceID]))
            }
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.stateUpdateHandler = { [weak self] s in
                guard let self else { return }
                switch s {
                case .ready:
                    listenPort = l.port?.rawValue
                    report("ready:\(listenPort ?? 0)")
                case let .failed(e):
                    report("failed:\(e)")
                    l.cancel()
                    queue.asyncAfter(deadline: .now() + 3) { [weak self] in self?.startListener(port: port, advertise: advertise) }
                case let .waiting(e): report("waiting:\(e)")
                default: break
                }
            }
            l.start(queue: queue)
            listener = l
        } catch {
            report("failed:\(error)")
        }
    }

    private func report(_ s: String) { DispatchQueue.main.async { self.onListenerState?(s) } }

    private func startBrowser() {
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: Self.parameters())
        b.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            var found: [String: DiscoveredPeer] = [:]
            for r in results {
                guard case let .bonjour(txt) = r.metadata, let id = txt["id"], id != identity.deviceID else { continue }
                var name = id
                if case let .service(n, _, _, _) = r.endpoint { name = n }
                found[id] = DiscoveredPeer(deviceID: id, name: name, endpoint: r.endpoint)
            }
            discovered = found
            let list = Array(found.values).sorted { $0.name < $1.name }
            DispatchQueue.main.async { self.onDiscovered?(list) }
            // Auto-connect to trusted peers. Lower device ID dials to avoid two crossing connections.
            for d in found.values where isTrustedID(d.deviceID) && identity.deviceID < d.deviceID {
                if !links.values.contains(where: { $0.peerID == d.deviceID || $0.address == "\(d.endpoint)" }) {
                    attach(NWConnection(to: d.endpoint, using: Self.parameters()), outbound: true, dialedID: d.deviceID)
                }
            }
        }
        b.start(queue: queue)
        browser = b
    }

    private func isTrustedID(_ id: String) -> Bool { trusted.contains { DeviceIdentity.deviceID(for: $0) == id } }

    private func accept(_ c: NWConnection) {
        guard Self.isLocal(c.endpoint) else {
            EventLog.shared.add("security", "Rejected connection from a non-local address")
            c.cancel(); return
        }
        attach(c, outbound: false)
    }

    /// Only private / link-local / loopback addresses (LAN scope). Bonjour service endpoints are local by definition.
    static func isLocal(_ e: NWEndpoint) -> Bool {
        guard case let .hostPort(host, _) = e else { return true }
        switch host {
        case let .ipv4(a):
            let b = [UInt8](a.rawValue)
            return b[0] == 10 || b[0] == 127 || (b[0] == 172 && (16...31).contains(b[1])) || (b[0] == 192 && b[1] == 168)
                || (b[0] == 169 && b[1] == 254) || (b[0] == 100 && (64...127).contains(b[1]))
        case let .ipv6(a):
            let b = [UInt8](a.rawValue)
            if let v4 = a.asIPv4 { return isLocal(.hostPort(host: .ipv4(v4), port: 1)) }
            return a.isLoopback || a.isLinkLocal || (b[0] & 0xFE) == 0xFC
        case .name:
            return true // resolved by Bonjour/mDNS (.local) or typed by the user
        @unknown default:
            return false
        }
    }

    private func attach(_ c: NWConnection, outbound: Bool, dialedID: String? = nil) {
        let allowPairing = uptimeSeconds() < pairingOpenUntil
        let trustedKeys = trusted
        let s = SecureSession(role: outbound ? .initiator : .responder, identity: identity, name: name,
                              capabilities: capabilities, allowPairing: allowPairing,
                              isTrusted: { trustedKeys.contains($0) })
        let l = PeerLink(connection: c, session: s, outbound: outbound, dialedID: dialedID)
        links[l.linkID] = l
        c.stateUpdateHandler = { [weak self, weak l] st in
            guard let self, let l else { return }
            switch st {
            case .ready:
                l.state = .handshaking
                for f in s.start() { c.send(content: f, completion: .idempotent) }
                receive(l)
                publish()
            case let .failed(e):
                close(l, reason: "\(e)", reconnect: true)
            case .cancelled:
                close(l, reason: "cancelled", reconnect: true)
            case let .waiting(e):
                // e.g. no route / refused. Close so backoff can retry instead of hanging.
                close(l, reason: "\(e)", reconnect: true)
            default: break
            }
        }
        c.start(queue: queue)
        publish()
    }

    private func receive(_ l: PeerLink) {
        l.connection.receive(minimumIncompleteLength: 1, maximumLength: 256 << 10) { [weak self, weak l] data, _, done, err in
            guard let self, let l, links[l.linkID] != nil else { return }
            if let data, !data.isEmpty {
                l.lastReceive = uptimeSeconds()
                do { try handle(events: l.session.receive(data), on: l) } catch {
                    EventLog.shared.add("security", "Session closed: \(error)")
                    close(l, reason: "protocol: \(error)", reconnect: true)
                    return
                }
            }
            if done || err != nil { close(l, reason: err.map { "\($0)" } ?? "closed by peer", reconnect: true); return }
            receive(l)
        }
    }

    private func handle(events: [SecureSession.Event], on l: PeerLink) throws {
        for e in events {
            switch e {
            case let .send(d):
                l.connection.send(content: d, completion: .idempotent)
            case let .pairingRequested(code, peer):
                l.state = .pairing(code: code)
                let id = l.linkID
                DispatchQueue.main.async { self.onPairingRequest?(id, code, peer.name) }
                publish()
            case let .established(peer, newlyPaired):
                // Keep a single link per peer.
                if let dup = links.values.first(where: { $0 !== l && $0.peerID == peer.deviceID && $0.session.isEstablished }) {
                    let keepNew = (l.outbound && identity.deviceID < peer.deviceID) || (!l.outbound && identity.deviceID > peer.deviceID)
                    close(keepNew ? dup : l, reason: "duplicate", reconnect: false)
                    if !keepNew { return }
                }
                l.state = .established
                if newlyPaired { trusted.insert(peer.publicKey) }
                reconnects[peer.deviceID]?.work?.cancel()
                if reconnects[peer.deviceID] != nil { totalReconnects += 1 }
                reconnects[peer.deviceID] = nil
                if case .hostPort = l.connection.endpoint, l.outbound { manualAddresses[peer.deviceID] = l.connection.endpoint }
                enqueue(.deviceInfo(localInfo()), on: l)
                DispatchQueue.main.async { self.onEstablished?(peer, newlyPaired) }
                EventLog.shared.add("network", "Connected: \(peer.name)")
                publish()
            case let .message(m):
                try dispatch(m, on: l)
            }
        }
    }

    private func dispatch(_ m: Message, on l: PeerLink) throws {
        guard let peer = l.session.peer else { return }
        switch m {
        case let .ping(id, t): enqueue(.pong(id: id, sentNanos: t), on: l)
        case let .pong(id, _):
            l.stats.pongReceived(id: id, at: uptimeNanos())
        case let .deviceInfo(info):
            l.info = info
            publish()
            onMessage?(m, peer)
        default:
            onMessage?(m, peer)
        }
    }

    private func enqueue(_ m: Message, on l: PeerLink) {
        guard let frame = try? l.session.seal(m) else { return }
        _ = l.scheduler.enqueue(frame, priority: m.priority)
        pump(l)
    }

    private func sendPointerFrame(_ m: Message, on l: PeerLink) {
        guard let frame = try? l.session.seal(m) else { return }
        l.connection.send(content: frame, completion: .contentProcessed { [weak self, weak l] _ in
            guard let self, let l else { return }
            if let next = l.coalescer.sendCompleted() { sendPointerFrame(next, on: l) }
        })
    }

    private func pump(_ l: PeerLink) {
        while let (frame, isBulk) = l.scheduler.next() {
            if isBulk {
                l.connection.send(content: frame, completion: .contentProcessed { [weak self, weak l] _ in
                    guard let self, let l else { return }
                    l.scheduler.bulkCompleted()
                    if l.scheduler.bulkQueued == 0 { l.onBulkDrained?() }
                    pump(l)
                })
            } else {
                l.connection.send(content: frame, completion: .idempotent)
            }
        }
    }

    private func tick() {
        let now = uptimeSeconds()
        for l in links.values {
            if l.session.isEstablished {
                if now - l.lastReceive > peerTimeout { close(l, reason: "heartbeat timeout", reconnect: true); continue }
                l.pingID &+= 1
                l.stats.pingSent(id: l.pingID, at: uptimeNanos())
                enqueue(.ping(id: l.pingID, sentNanos: uptimeNanos()), on: l)
            } else {
                let limit: TimeInterval = { if case .pairing = l.state { return 120 }; return 10 }()
                if now - l.createdAt > limit { close(l, reason: "handshake timeout", reconnect: true) }
            }
        }
        if liveStats { publish() }
    }

    private func close(_ l: PeerLink, reason: String, reconnect: Bool) {
        guard links.removeValue(forKey: l.linkID) != nil else { return }
        l.connection.stateUpdateHandler = nil
        l.connection.cancel()
        l.scheduler.clear(); l.coalescer.reset()
        let id = l.peerID
        if l.session.isEstablished {
            totalDisconnects += 1
            EventLog.shared.add("network", "Disconnected (\(reason))")
            DispatchQueue.main.async { self.onLinkClosed?(id) }
        }
        if reconnect, autoReconnect, let id, isTrustedID(id) { scheduleReconnect(id, immediate: false) }
        publish()
    }

    private func scheduleReconnect(_ id: String, immediate: Bool) {
        var entry = reconnects[id] ?? (Backoff(), nil)
        guard entry.work == nil else { return }
        guard let delay = immediate ? 0 : entry.backoff.nextDelay() else {
            EventLog.shared.add("recovery", "Automatic reconnection gave up; use Reconnect to retry")
            reconnects[id] = entry
            return
        }
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            reconnects[id]?.work = nil
            guard !links.values.contains(where: { $0.peerID == id }) else { return }
            if let ep = discovered[id]?.endpoint ?? manualAddresses[id] {
                attach(NWConnection(to: ep, using: Self.parameters()), outbound: true, dialedID: id)
            }
        }
        entry.work = w
        reconnects[id] = entry
        queue.asyncAfter(deadline: .now() + delay, execute: w)
    }

    private func publish() {
        guard !publishPending else { return }
        publishPending = true
        queue.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self else { return }
            publishPending = false
            let snaps = links.values.map { l in
                PeerSnapshot(linkID: l.linkID, deviceID: l.peerID, name: l.session.peer?.name ?? l.address,
                             address: l.address, outbound: l.outbound, state: l.state, info: l.info,
                             rtt: l.stats.rttMs.summary(), jitterMs: l.stats.jitterMs, heartbeatLoss: l.stats.heartbeatLoss(),
                             rttHistory: Array(l.stats.rttMs.values.suffix(120)))
            }.sorted { $0.name < $1.name }
            DispatchQueue.main.async { self.onPeersChanged?(snaps) }
        }
    }

    private var totalDisconnects = 0
    private var totalReconnects = 0

    /// Cumulative since launch, for the dashboard.
    func totals() -> (disconnects: Int, reconnects: Int) { queue.sync { (totalDisconnects, totalReconnects) } }
}
