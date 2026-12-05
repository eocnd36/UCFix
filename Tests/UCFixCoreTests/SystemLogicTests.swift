import CryptoKit
import Foundation
import Testing
@testable import UCFixCore

// MARK: - Geometry / multi-display / multi-Mac

let laptop = [WireRect(x: 0, y: 0, width: 1512, height: 982)]
// Laptop + external 4K (2560x1440 points) to the right, top-aligned.
let laptopPlusExternal = laptop + [WireRect(x: 1512, y: 0, width: 2560, height: 1440)]

@Test func crossingToRemoteOnTheRightAndBack() {
    var world = ScreenWorld(devices: [
        DevicePlacement(deviceID: "local", displays: laptopPlusExternal),
        DevicePlacement(deviceID: "remote", displays: [WireRect(x: 0, y: 0, width: 1920, height: 1080)]),
    ])
    world.devices[1].offsetX = 3000; world.devices[1].offsetY = 300
    world.snap("remote")                                                         // snaps flush to x = 4072
    check(world.placement("remote")!.offsetX == 4072)
    // Edge of the external display, pushing right by a sub-point delta: still crosses.
    let hit = world.crossing(from: "local", x: 4071, y: 500, dx: 0.3, dy: 0)
    check(hit?.deviceID == "remote")
    check(hit.map { abs($0.y - 200) < 0.01 } == true)                          // 500 - offset 300
    // Moving inside local displays never crosses; nor does the laptop's right edge (external is there).
    check(world.crossing(from: "local", x: 1511, y: 100, dx: 5, dy: 0) == nil)
    // Below the remote's bottom there is nothing: no crossing.
    check(world.crossing(from: "local", x: 4071, y: 1400, dx: 5, dy: 0) == nil)
    // Back from remote's left edge to local.
    let back = world.crossing(from: "remote", x: 0, y: 200, dx: -4, dy: 0)
    check(back?.deviceID == "local")
}

@Test func clampHandlesGapsBetweenMismatchedDisplays() {
    // Laptop (982 tall) next to the 1440-tall external: (1000, 1200) is in the dead zone under the laptop's right side.
    let p = ScreenWorld.clamp(1000, 1200, to: laptopPlusExternal)
    check(p.y == 981 || p.x >= 1512)
    let inside = ScreenWorld.clamp(100, 100, to: laptop)
    check(inside.x == 100 && inside.y == 100)
}

@Test func snapKeepsMinimumOverlap() {
    var world = ScreenWorld(devices: [
        DevicePlacement(deviceID: "local", displays: laptop),
        DevicePlacement(deviceID: "r", displays: [WireRect(x: 0, y: 0, width: 800, height: 600)], offsetX: 1600, offsetY: 5000),
    ])
    world.snap("r")
    let b = world.placement("r")!.worldBounds!
    check(b.minY < 982 && b.maxY > 0)  // reachable: shares an edge segment with the laptop
}

@Test func edgeResistanceNeedsSustainedPush() {
    var e = EdgeResistance(threshold: 30)
    check(!e.push(10, at: 0)); check(!e.push(10, at: 0.05)); check(e.push(15, at: 0.1))
    check(!e.push(20, at: 1)); check(!e.push(20, at: 2))   // pauses reset the accumulator
    var zero = EdgeResistance(threshold: 0); check(zero.push(0.1, at: 0))
}

@Test func pointerProfileIsLinearByDefault() {
    let p = PointerProfile()
    check(p.apply(dx: 3, dy: -4, dt: 0.008) == (3, -4))
    let fast = PointerProfile(sensitivity: 1, acceleration: 1)
    check(fast.apply(dx: 10, dy: 0, dt: 0.001).0 > 10)
}

@Test func scrollProfileOnlyTouchesWhatItShould() {
    var s = ScrollProfile()
    check(s.apply(dx: 1, dy: 2, continuous: false) == (1, 2)) // disabled = untouched
    s.enabled = true; s.reverseWheel = true; s.wheelSpeed = 2
    check(s.apply(dx: 0, dy: 3, continuous: false) == (0, -6))
    check(s.apply(dx: 0, dy: 3, continuous: true) == (0, 3))   // trackpad keeps system direction
    s.flattenWheelAcceleration = true
    check(s.apply(dx: 0, dy: 7, continuous: false) == (0, -2))
}

// MARK: - Metrics

@Test func percentilesAndRingBuffer() {
    var w = SampleWindow(capacity: 100)
    for i in 1...200 { w.add(Double(i)) }                         // only last 100 kept: 101...200
    let s = w.summary()!
    check(s.count == 100 && s.median == 151 && s.p95 == 195 && s.p99 == 199 && s.max == 200)
    check(w.totalCount == 200 && w.maxEver == 200)
    check(SampleWindow().summary() == nil)                      // nothing measured -> no number
}

@Test func linkStatsRttJitterAndLoss() {
    var l = LinkStats()
    check(l.heartbeatLoss() == nil)                             // not enough data -> unknown, not 0%
    for i in 0..<20 {
        l.pingSent(id: UInt32(i), at: UInt64(i) * 1_000_000_000)
        if i % 10 != 9 { l.pongReceived(id: UInt32(i), at: UInt64(i) * 1_000_000_000 + (i % 2 == 0 ? 2_000_000 : 4_000_000)) }
    }
    check(l.rttMs.summary()!.max == 4)
    check(l.jitterMs! > 0)
    check(abs(l.heartbeatLoss()! - 2.0 / 20) < 0.06)
    l.pongReceived(id: 999, at: 0)                                // unknown id ignored
    check(l.pongsReceived == 18)
}

@Test func stutterDetectorFlagsFreezesNotStops() {
    var d = StutterDetector(gapThresholdMs: 50)
    var t = 0.0
    for _ in 0..<50 { t += 0.008; _ = d.observe(at: t, dx: 1, dy: 0) }   // 125 Hz motion
    t += 0.120
    let e = d.observe(at: t, dx: 40, dy: 0)                                // 120 ms freeze, then a jump
    check(e?.gapMs ?? 0 > 100 && e?.jumpDistance == 40)
    for _ in 0..<20 { t += 0.008; _ = d.observe(at: t, dx: 1, dy: 0) }
    t += 0.120
    check(d.observe(at: t, dx: 2, dy: 0) == nil)                         // slow hand: gap + small step, not a freeze
    t += 3.0
    check(d.observe(at: t, dx: 1, dy: 0) == nil)                         // user stopped: not a stutter
    check(d.events.count == 1)
}

@Test func backoffGrowsCapsAndGivesUp() {
    var b = Backoff(base: 0.5, cap: 4, maxAttempts: 5)
    let delays = (0..<5).compactMap { _ in b.nextDelay(random: 1) }
    check(delays == [0.5, 1, 2, 4, 4])
    check(b.nextDelay() == nil && b.exhausted)
    b.reset(); check(b.nextDelay(random: 1) == 0.5)
}

@Test func schedulerPutsInputAheadOfBulkAndLimitsBulkInFlight() {
    var s = SendScheduler()
    _ = s.enqueue(Data([3]), priority: .bulk); _ = s.enqueue(Data([4]), priority: .bulk)
    _ = s.enqueue(Data([2]), priority: .control); _ = s.enqueue(Data([1]), priority: .input)
    check(s.next()?.0 == Data([1]))
    check(s.next()?.0 == Data([2]))
    check(s.next()?.0 == Data([3]))
    check(s.next() == nil)                                       // second bulk waits for completion
    _ = s.enqueue(Data([5]), priority: .input)
    check(s.next()?.0 == Data([5]))                              // input still flows
    s.bulkCompleted()
    check(s.next()?.0 == Data([4]))
}

// MARK: - Config / compatibility

@Test func configMigratesV1AndSurvivesBadFields() throws {
    let v1 = #"{"schemaVersion":1,"capsLockSwitch":true,"mode":"enhanced","clipboardSync":"yes","unknown":1}"#
    let c = try AppConfig.load(from: Data(v1.utf8))
    check(c.capsLockPolicy == .tapSwitchHoldCaps && c.mode == .enhanced)
    check(c.clipboardSync == false)                              // invalid value -> safe default
    check(c.schemaVersion == AppConfig.currentSchema)
    check(try AppConfig.load(from: c.encoded()) == c)
    #expect(throws: ConfigError.newerSchema(99)) { try AppConfig.load(from: Data(#"{"schemaVersion":99}"#.utf8)) }
    let fresh = AppConfig()
    check(fresh.mode == .native && !fresh.clipboardSync && !fresh.fileTransfer && fresh.capsLockPolicy == .system)
}

@Test func compatibilityIsFeatureBased() {
    func info(_ os: String, caps: [String] = ["input", "lang"], speed: Double? = 1, natural: Bool? = true) -> DeviceInfo {
        DeviceInfo(name: "x", osVersion: os, architecture: "arm64", appVersion: "1", displays: [], displayScales: [],
                   mouseScaling: speed, scrollNatural: natural, capabilities: caps, mode: "enhanced")
    }
    check(Compatibility.check(local: info("15.3"), remote: info("26.1")).isEmpty)  // 15 -> 26 is adjacent
    let issues = Compatibility.check(local: info("26.1"), remote: info("12.3", caps: ["lang"], speed: 2, natural: false))
    check(issues.contains(.belowMinimum(OSVersion(12, 3))))
    check(issues.contains(.protocolMissing("input")))
    check(issues.contains(.scrollDirectionMismatch))
    check(issues.contains(.pointerSpeedMismatch(1, 2)))
    check(Compatibility.supports(.smAppServiceLoginItem, on: OSVersion(12, 4)) == false)
    check(OSVersion("26.0.1")!.marketingName == "Tahoe" && OSVersion("12.4")! >= Compatibility.minimumOS)
}

// MARK: - Clipboard / files / update / diagnostics

@Test func clipboardNeverLoops() {
    var a = ClipboardSync(), b = ClipboardSync()
    let p = ClipboardPayload(items: [("public.utf8-plain-text", Data("hi".utf8)), ("com.secret.type", Data([1]))])
    let sent = a.outgoing(p)!
    check(sent.items.count == 1)                                 // unknown types filtered
    check(a.outgoing(p) == nil)                                  // unchanged -> not resent
    check(b.incoming(sent) != nil)
    check(b.incoming(p) == nil)                                  // same content again, unknown type dropped
    var c = ClipboardSync(); check(c.incoming(ClipboardPayload(items: [("com.secret.type", Data([1]))])) == nil) // peer can't write other types
    check(b.outgoing(sent) == nil)                               // B doesn't echo it back to A
    let huge = ClipboardPayload(items: [("public.png", Data(count: MessageCodec.maxClipboardBytes + 1))])
    check(a.outgoing(huge) == nil && a.skippedTooLarge == 1)
}

@Test func fileAssemblyVerifiesOrderSizeAndHash() throws {
    let content = Data((0..<200_000).map { UInt8($0 % 251) })
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    func assembler(_ hash: Data) throws -> (FileAssembler, URL) {
        let url = dir.appendingPathComponent(UUID().uuidString)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        return (FileAssembler(offer: FileOffer(id: 1, name: "f", size: UInt64(content.count), sha256: hash),
                              writingTo: try FileHandle(forWritingTo: url)), url)
    }
    let good = Data(SHA256.hash(data: content))
    let (a, url) = try assembler(good)
    var off = 0
    while off < content.count {
        let end = min(content.count, off + MessageCodec.maxChunk)
        try a.append(offset: UInt64(off), data: content[off..<end])
        off = end
    }
    try a.finish()
    check(try Data(contentsOf: url) == content)
    check(try FileDigest.sha256(of: url) == good)
    let (b, _) = try assembler(good)
    #expect(throws: FileTransferError.unexpectedOffset) { try b.append(offset: 10, data: Data([1])) }
    let (c, _) = try assembler(Data(repeating: 0, count: 32))
    try c.append(offset: 0, data: content)
    #expect(throws: FileTransferError.integrityMismatch) { try c.finish() }
    let (d, _) = try assembler(good)
    #expect(throws: FileTransferError.tooLarge) { try d.append(offset: 0, data: content + [0]) }
}

@Test func fileNamesCannotEscapeTheDownloadFolder() throws {
    check(try FileNames.sanitize("../../etc/passwd") == "passwd")
    check(try FileNames.sanitize("a\u{0}b.txt") == "ab.txt")
    check(try FileNames.sanitize(".zshrc") == "_.zshrc")
    #expect(throws: FileTransferError.invalidName) { try FileNames.sanitize("..") }
    #expect(throws: FileTransferError.invalidName) { try FileNames.sanitize("/") }
    check(FileNames.unique("a.txt") { ["a.txt", "a 2.txt"].contains($0) } == "a 3.txt")
}

@Test func updateVerificationNeedsHashAndSignature() {
    let key = Curve25519.Signing.PrivateKey(), pub = key.publicKey.rawRepresentation
    let digest = Data(SHA256.hash(data: Data("dmg".utf8)))
    let hex = digest.map { String(format: "%02x", $0) }.joined()
    func feed(_ v: String, minOS: String = "12.4", url: String = "https://example.invalid/u.dmg", signedVersion: String? = nil) -> UpdateFeed {
        let sig = try! key.signature(for: UpdateVerifier.signedMessage(version: signedVersion ?? v, sha256: hex, minimumOS: minOS))
        return UpdateFeed(version: v, url: URL(string: url)!, sha256: hex, minimumOS: minOS, signature: sig.base64EncodedString())
    }
    func eval(_ f: UpdateFeed, current: String = "1.0.0", os: OSVersion = OSVersion(15)) -> UpdateCheckResult {
        UpdateVerifier.evaluate(feedData: try! JSONEncoder().encode(f), currentVersion: current, osVersion: os, publicKey: pub)
    }
    let f = feed("1.1.0")
    check(UpdateVerifier.verify(fileDigest: digest, feed: f, publicKey: pub))
    check(!UpdateVerifier.verify(fileDigest: Data(repeating: 0, count: 32), feed: f, publicKey: pub))
    check(!UpdateVerifier.verify(fileDigest: digest, feed: f, publicKey: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation))
    check(UpdateVerifier.isNewer("1.10.0", than: "1.9.3") && !UpdateVerifier.isNewer("1.0.0", than: "1.0.0"))
    check(!UpdateVerifier.isNewer("2.0.0-beta", than: "1.0.0") && !UpdateVerifier.isNewer("9", than: "1.0.0"))

    check(eval(f) == .available(f))
    check(eval(f, current: "1.1.0") == .upToDate)                        // already latest
    check(eval(feed("0.9.0")) == .upToDate)                              // rollback: an older signed release is never offered
    check(eval(feed("9.0.0", signedVersion: "0.9.0")) == .invalid("signature")) // old signature relabelled as newer
    var swapped = f; swapped.minimumOS = "11.0"                          // minimum OS is signed too
    check(eval(swapped) == .invalid("signature"))
    let needsNewOS = feed("1.1.0", minOS: "16.0")                       // (Ed25519 signatures here are randomized)
    check(eval(needsNewOS) == .requiresNewerOS(needsNewOS))
    check(eval(feed("1.1.0", url: "http://example.invalid/u.dmg")) == .invalid("fields"))
    var unsigned = f; unsigned.signature = ""
    check(eval(unsigned) == .invalid("signature"))
    check(UpdateVerifier.evaluate(feedData: Data("<html>".utf8), currentVersion: "1.0.0", osVersion: OSVersion(15), publicKey: pub) == .invalid("unreadable"))
}

@Test func diagnosticsSeparateFactsFromLikelyCauses() {
    var s = DiagnosticSnapshot(accessibilityGranted: true, inputMonitoringGranted: true, eventTapActive: true,
                               universalControlProcessRunning: true, awdlInterfaceUp: true, cpuCount: 8,
                               stuttersLast10Min: 6, stuttersCoincidingWithAWDL: 5, mouseMovesObserved: 5000, mode: "enhanced")
    var f = DiagnosticAnalyzer.analyze(s)
    check(f.first { $0.code == "UCF-401" }?.certainty == .confirmed)   // stutters were measured
    check(f.first { $0.code == "UCF-402" }?.certainty == .likely)      // AWDL only correlated
    check(f.first?.severity == .problem)                                // sorted most severe first
    s.stuttersLast10Min = 0; s.mouseMovesObserved = 10
    f = DiagnosticAnalyzer.analyze(s)
    check(f.contains { $0.code == "UCF-404" && $0.certainty == .needsCheck }) // not enough data: say so
    check(!f.contains { $0.code == "UCF-402" })
}

@Test func redactorStripsPersonalData() {
    let raw = "at 12:30:45 /Users/kim/Library at 192.168.0.4 fe80::1:2:3:4%en0 2001:db8:0:0:0:0:0:1 aa:bb:cc:dd:ee:ff kim@example.com from Kim's MacBook"
    let r = Redactor.redact(raw, homeDirectory: "/Users/kim", names: ["Kim's MacBook"])
    for secret in ["kim", "192.168", "fe80", "2001", "en0", "aa:bb", "example.com", "MacBook"] { check(!r.contains(secret), "\(secret)") }
    check(r.contains("12:30:45"))
}

// MARK: - Performance (measured, reported in docs/TEST_RESULTS.md)

@Test func hotPathBenchmarks() throws {
    let p = Pair(aTrustsB: true, bTrustsA: true, allowPairing: false)
    try p.run(p.a.start(), p.b.start())
    let n = 20_000
    var w = SampleWindow(capacity: n)
    for i in 0..<n {
        let t0 = DispatchTime.now().uptimeNanoseconds
        let frame = try p.a.seal(.pointer(x: Float(i), y: 1, dx: 1, dy: 1))
        _ = try p.b.receive(frame)
        w.add(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1000)
    }
    let s = w.summary()!
    print("BENCH seal+open+decode pointer µs: median=\(s.median) p95=\(s.p95) p99=\(s.p99) max=\(s.max) n=\(n)")
    check(s.median < 1000) // < 1 ms target for UC Fix's own processing

    var tracker = KeyStateTracker()
    var t2 = SampleWindow(capacity: n)
    for i in 0..<n {
        let t0 = DispatchTime.now().uptimeNanoseconds
        _ = tracker.admit(.key(code: UInt16(i % 50), down: i % 2 == 0, flags: 0, isRepeat: false))
        t2.add(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1000)
    }
    let s2 = t2.summary()!
    print("BENCH key-state admit µs: median=\(s2.median) p95=\(s2.p95) p99=\(s2.p99) max=\(s2.max) n=\(n)")
}
