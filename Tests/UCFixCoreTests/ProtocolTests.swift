import CryptoKit
import Foundation
import Testing
@testable import UCFixCore

// MARK: - Wire / codec

@Test func everyMessageRoundTrips() throws {
    let info = DeviceInfo(name: "A", osVersion: "12.4", architecture: "x86_64", appVersion: "1.0",
                          displays: [WireRect(x: 0, y: 0, width: 1440, height: 900)], displayScales: [2],
                          mouseScaling: 1.5, scrollNatural: true, capabilities: ["input"], mode: "independent")
    let all: [Message] = [
        .key(code: 0, down: true, flags: ModifierFlags.shift, isRepeat: false),
        .flagsChanged(code: 56, flags: ModifierFlags.shift),
        .systemKey(data1: 0x10_0A00, flags: 0),
        .pointer(x: 10.5, y: 20, dx: -1, dy: 2),
        .button(index: 2, down: true, clickCount: 2, x: 1, y: 2),
        .scroll(dx: 0, dy: -3, continuous: true, phase: 1, momentum: 0),
        .controlBegin(x: 1, y: 2), .controlEnd, .releaseAll,
        .ping(id: 7, sentNanos: 99), .pong(id: 7, sentNanos: 99),
        .deviceInfo(info),
        .setInputSource(seq: 3, language: .korean, sourceID: "com.apple.inputmethod.Korean.2SetKorean"),
        .inputSourceState(seq: 3, language: .english, sourceID: "com.apple.keylayout.ABC", applied: true),
        .pairConfirm,
        .clipboard(ClipboardPayload(items: [("public.utf8-plain-text", Data("안녕".utf8))])),
        .fileOffer(FileOffer(id: 1, name: "a.txt", size: 3, sha256: Data(repeating: 1, count: 32))),
        .fileResponse(id: 1, accept: true), .fileChunk(id: 1, offset: 0, data: Data([1, 2, 3])), .fileCancel(id: 1),
    ]
    for m in all { check(try MessageCodec.decode(MessageCodec.encode(m)) == m) }
}

@Test func codecRejectsMalformedInput() {
    #expect(throws: WireError.self) { try MessageCodec.decode(Data()) }
    #expect(throws: WireError.self) { try MessageCodec.decode(Data([200])) }
    #expect(throws: WireError.self) { try MessageCodec.decode(Data([1, 0])) }                       // truncated
    #expect(throws: WireError.self) { try MessageCodec.decode(MessageCodec.encode(.controlEnd) + [0]) } // trailing
    var w = WireWriter(); w.u8(4); w.f32(.nan); w.f32(0); w.f32(0); w.f32(0)
    #expect(throws: WireError.self) { try MessageCodec.decode(w.data) }                             // NaN pointer
    var b = WireWriter(); b.u8(5); b.u8(99); b.bool(true); b.u8(1); b.f32(0); b.f32(0)
    #expect(throws: WireError.self) { try MessageCodec.decode(b.data) }                             // bad button
    var big = WireWriter(); big.u8(43); big.u64(1); big.u64(0); big.u32(UInt32(MessageCodec.maxChunk + 1))
    #expect(throws: WireError.self) { try MessageCodec.decode(big.data) }                           // oversize chunk
}

@Test func frameDecoderHandlesSplitAndCoalescedReads() throws {
    let a = FrameDecoder.frame(Data([1, 2, 3])), b = FrameDecoder.frame(Data([4]))
    var d = FrameDecoder()
    let stream = a + b
    var out: [Data] = []
    for byte in stream { out += try d.append(Data([byte])) }
    check(out == [Data([1, 2, 3]), Data([4])])
    var d2 = FrameDecoder()
    check(try d2.append(stream) == [Data([1, 2, 3]), Data([4])])
    var d3 = FrameDecoder()
    #expect(throws: WireError.tooLarge) { try d3.append(Data([0xFF, 0xFF, 0xFF, 0xFF])) }
}

// MARK: - Secure session

final class Pair {
    let a: SecureSession, b: SecureSession
    var aEvents: [SecureSession.Event] = [], bEvents: [SecureSession.Event] = []
    init(aTrustsB: Bool, bTrustsA: Bool, allowPairing: Bool, ida: DeviceIdentity = .init(), idb: DeviceIdentity = .init()) {
        a = SecureSession(role: .initiator, identity: ida, name: "A", capabilities: ["input", "lang"],
                          allowPairing: allowPairing, isTrusted: { $0 == idb.publicKey && aTrustsB })
        b = SecureSession(role: .responder, identity: idb, name: "B", capabilities: ["lang"],
                          allowPairing: allowPairing, isTrusted: { $0 == ida.publicKey && bTrustsA })
    }
    /// Pump frames between the two until quiet.
    func run(_ aOut: [Data], _ bOut: [Data]) throws {
        var toB = aOut, toA = bOut
        while !toA.isEmpty || !toB.isEmpty {
            let nb = toB; toB = []
            for f in nb { for e in try b.receive(f) { if case let .send(d) = e { toA.append(d) } else { bEvents.append(e) } } }
            let na = toA; toA = []
            for f in na { for e in try a.receive(f) { if case let .send(d) = e { toB.append(d) } else { aEvents.append(e) } } }
        }
    }
    func sends(_ events: [SecureSession.Event]) -> [Data] { events.compactMap { if case let .send(d) = $0 { return d }; return nil } }
}

@Test func trustedPeersEstablishAndExchangeMessages() throws {
    let p = Pair(aTrustsB: true, bTrustsA: true, allowPairing: false)
    try p.run(p.a.start(), p.b.start())
    check(p.a.isEstablished && p.b.isEstablished)
    check(p.a.peer?.capabilities == ["lang"]) // negotiated intersection
    let m = Message.key(code: 4, down: true, flags: 0, isRepeat: false)
    let events = try p.b.receive(p.a.seal(m))
    check(events == [.message(m)])
}

@Test func untrustedPeerIsRejectedWithoutPairingWindow() throws {
    let p = Pair(aTrustsB: false, bTrustsA: true, allowPairing: false)
    #expect(throws: SessionError.untrustedPeer) { try p.run(p.a.start(), p.b.start()) }
}

@Test func pairingRequiresBothConfirmationsAndMatchingCodes() throws {
    let p = Pair(aTrustsB: false, bTrustsA: false, allowPairing: true)
    try p.run(p.a.start(), p.b.start())
    guard case let .pairingRequested(codeA, _)? = p.aEvents.first, case let .pairingRequested(codeB, _)? = p.bEvents.first else {
        Issue.record("no pairing request"); return
    }
    check(codeA == codeB && codeA.count == 6)
    check(!p.a.isEstablished)
    #expect(throws: SessionError.notEstablished) { try p.a.seal(.controlEnd) } // nothing flows before confirmation
    try p.run(p.sends(try p.a.confirmPairing()), [])
    check(!p.b.isEstablished)                                          // one side alone is not enough
    try p.run([], p.sends(try p.b.confirmPairing()))
    check(p.a.isEstablished && p.b.isEstablished)
}

@Test func manInTheMiddleSeesDifferentPairingCodes() throws {
    // Mallory relays A<->M1 and M2<->B with her own keys: the SAS on A and B cannot match.
    let ida = DeviceIdentity(), idb = DeviceIdentity(), idm = DeviceIdentity()
    let a = SecureSession(role: .initiator, identity: ida, name: "A", capabilities: [], allowPairing: true, isTrusted: { _ in false })
    let m1 = SecureSession(role: .responder, identity: idm, name: "B", capabilities: [], allowPairing: true, isTrusted: { _ in false })
    let m2 = SecureSession(role: .initiator, identity: idm, name: "A", capabilities: [], allowPairing: true, isTrusted: { _ in false })
    let b = SecureSession(role: .responder, identity: idb, name: "B", capabilities: [], allowPairing: true, isTrusted: { _ in false })
    func pump(_ x: SecureSession, _ y: SecureSession) throws {
        var toY = x.start(), toX = y.start()
        while !toX.isEmpty || !toY.isEmpty {
            let ny = toY; toY = []; for f in ny { for case let .send(d) in try y.receive(f) { toX.append(d) } }
            let nx = toX; toX = []; for f in nx { for case let .send(d) in try x.receive(f) { toY.append(d) } }
        }
    }
    try pump(a, m1); try pump(m2, b)
    check(a.pairingCode != b.pairingCode)
}

@Test func tamperedReplayedAndReorderedRecordsAreRejected() throws {
    func established() throws -> Pair { let p = Pair(aTrustsB: true, bTrustsA: true, allowPairing: false); try p.run(p.a.start(), p.b.start()); return p }
    // tamper
    var p = try established()
    var r = try p.a.seal(.controlEnd); r[r.count - 1] ^= 1
    #expect(throws: SessionError.self) { try p.b.receive(r) }
    // replay
    p = try established()
    let r1 = try p.a.seal(.controlEnd)
    _ = try p.b.receive(r1)
    #expect(throws: SessionError.replayOrReorder) { try p.b.receive(r1) }
    // reorder / loss
    p = try established()
    _ = try p.a.seal(.controlEnd)
    let second = try p.a.seal(.releaseAll)
    #expect(throws: SessionError.replayOrReorder) { try p.b.receive(second) }
    // a failed session stays failed
    #expect(throws: SessionError.notEstablished) { try p.b.receive(Data()) }
}

@Test func reflectedHandshakeIsRejected() throws {
    let id = DeviceIdentity()
    let s = SecureSession(role: .initiator, identity: id, name: "A", capabilities: [], allowPairing: true, isTrusted: { _ in true })
    let hello = s.start()[0]
    #expect(throws: SessionError.self) { try s.receive(hello) }
}

// MARK: - Simulated lossy / delayed transport

@Test func lossOnTheWireFailsClosedAndReleasesKeys() throws {
    // TCP never loses data, so a gap means corruption or attack: the receiver must stop and release held keys.
    let p = Pair(aTrustsB: true, bTrustsA: true, allowPairing: false)
    try p.run(p.a.start(), p.b.start())
    var tracker = KeyStateTracker()
    let down = try p.a.seal(.key(code: 0, down: true, flags: 0, isRepeat: false))
    for case let .message(m) in try p.b.receive(down) { _ = tracker.admit(m) }
    check(tracker.keys == [0])
    _ = try p.a.seal(.key(code: 0, down: false, flags: 0, isRepeat: false)) // lost
    let later = try p.a.seal(.key(code: 1, down: true, flags: 0, isRepeat: false))
    #expect(throws: SessionError.replayOrReorder) { try p.b.receive(later) }
    // App layer reacts to the error by releasing everything.
    check(tracker.releaseAll() == [.key(code: 0, down: false, flags: 0, isRepeat: false)])
    check(tracker.isIdle)
}

@Test func helloMustMatchItsCommitment() throws {
    // Without the commitment a man in the middle could choose its HELLO after seeing both sides' and grind the SAS.
    func session(_ r: SecureSession.Role) -> SecureSession {
        SecureSession(role: r, identity: DeviceIdentity(), name: "X", capabilities: [], allowPairing: true, isTrusted: { _ in false })
    }
    let a = session(.initiator), b = session(.responder), c = session(.initiator)
    let commitB = b.start()[0]
    _ = a.start(); _ = c.start()
    var helloA = Data()
    for case let .send(d) in try a.receive(commitB) { helloA = d }   // a reveals its HELLO after b's commit
    check(!helloA.isEmpty)
    _ = try c.receive(commitB)                                       // c holds b's commitment…
    #expect(throws: SessionError.self) { try c.receive(helloA) }     // …so a HELLO from anyone else is rejected
}
