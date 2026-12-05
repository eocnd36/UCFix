import Foundation

/// Fixed-size ring of samples with percentile summaries. Bounded memory for 24h+ runs.
public struct SampleWindow: Sendable {
    public let capacity: Int
    private var samples: [Double] = []
    private var next = 0
    public private(set) var totalCount = 0
    public private(set) var maxEver: Double = 0

    public init(capacity: Int = 1024) { self.capacity = capacity; samples.reserveCapacity(capacity) }

    public mutating func add(_ v: Double) {
        if samples.count < capacity { samples.append(v) } else { samples[next] = v }
        next = (next + 1) % capacity
        totalCount += 1
        maxEver = max(maxEver, v)
    }

    public var isEmpty: Bool { samples.isEmpty }
    public var values: [Double] { samples }

    public struct Summary: Equatable, Sendable {
        public var count: Int, median: Double, p95: Double, p99: Double, max: Double, mean: Double
    }

    public func summary() -> Summary? {
        guard !samples.isEmpty else { return nil }
        let s = samples.sorted()
        func pct(_ p: Double) -> Double { s[min(s.count - 1, Int((Double(s.count - 1) * p).rounded()))] }
        return Summary(count: s.count, median: pct(0.5), p95: pct(0.95), p99: pct(0.99), max: s.last!,
                       mean: s.reduce(0, +) / Double(s.count))
    }

    public mutating func reset() { samples = []; next = 0; totalCount = 0; maxEver = 0 }
}

/// RTT / jitter / heartbeat-loss for UC Fix's OWN channel. This is not Apple Universal Control's latency.
public struct LinkStats: Sendable {
    public private(set) var rttMs = SampleWindow(capacity: 600)
    /// RFC 3550-style smoothed inter-sample RTT variation.
    public private(set) var jitterMs: Double?
    public private(set) var jitterHistory = SampleWindow(capacity: 600)
    public private(set) var pingsSent = 0
    public private(set) var pongsReceived = 0
    public private(set) var disconnects = 0
    public private(set) var reconnects = 0
    private var lastRtt: Double?
    private var outstanding: [UInt32: UInt64] = [:]

    public init() {}

    public mutating func pingSent(id: UInt32, at nanos: UInt64) {
        pingsSent += 1
        outstanding[id] = nanos
        if outstanding.count > 64 { outstanding.remove(at: outstanding.startIndex) }
    }

    public mutating func pongReceived(id: UInt32, at nanos: UInt64) {
        guard let sent = outstanding.removeValue(forKey: id), nanos >= sent else { return }
        pongsReceived += 1
        let rtt = Double(nanos - sent) / 1e6
        rttMs.add(rtt)
        if let last = lastRtt {
            let d = abs(rtt - last)
            jitterMs = (jitterMs ?? d) + (d - (jitterMs ?? d)) / 16
            jitterHistory.add(jitterMs!)
        }
        lastRtt = rtt
    }

    /// Fraction of heartbeats that never got an answer (ignores the ones still in flight).
    public func heartbeatLoss(inFlightGrace: Int = 1) -> Double? {
        let answered = pongsReceived, judged = pingsSent - min(outstanding.count, inFlightGrace)
        guard judged >= 10 else { return nil }
        return max(0, Double(judged - answered) / Double(judged))
    }

    public mutating func noteDisconnect() { disconnects += 1; lastRtt = nil; outstanding = [:] }
    public mutating func noteReconnect() { reconnects += 1 }
}

/// Spots cursor freezes: a long gap inside continuous motion, often followed by a jump.
/// It records *that* a freeze happened and what else was going on; the cause is reported as "likely", never certain.
public struct StutterDetector: Sendable {
    public struct Event: Equatable, Sendable {
        public var at: TimeInterval
        public var gapMs: Double
        public var jumpDistance: Double
    }

    public var gapThresholdMs: Double = 50
    private var lastAt: TimeInterval?
    private var recentIntervals = SampleWindow(capacity: 32)
    private var recentSteps = SampleWindow(capacity: 32)
    public private(set) var events: [Event] = []
    public private(set) var movesSeen = 0

    public init(gapThresholdMs: Double = 50) { self.gapThresholdMs = gapThresholdMs }

    /// Feed every mouse-moved event: timestamp (s) and delta (points). Returns an event when a stutter is detected.
    public mutating func observe(at t: TimeInterval, dx: Double, dy: Double) -> Event? {
        movesSeen += 1
        defer { lastAt = t }
        guard let last = lastAt else { return nil }
        let ms = (t - last) * 1000
        // A gap only counts as a stutter if motion was continuous before (short intervals) and the gap
        // is short enough to be a freeze, not the user stopping (> 1 s).
        let jump = (dx * dx + dy * dy).squareRoot()
        var found: Event?
        // A freeze delivers the movement that piled up during the gap in one big step; a slow or paused hand
        // produces a gap followed by a normal small step, which is not a stutter.
        // Medians (a sort) only for gap candidates: this runs for every mouse event.
        if ms >= gapThresholdMs, ms < 1000, (recentIntervals.summary()?.median ?? .infinity) < 20,
           jump >= max(10, (recentSteps.summary()?.median ?? .infinity) * 3) {
            found = Event(at: t, gapMs: ms, jumpDistance: jump)
            events.append(found!)
            if events.count > 500 { events.removeFirst(events.count - 500) }
        }
        if ms < 1000 { recentIntervals.add(ms); recentSteps.add(jump) } else { recentIntervals.reset(); recentSteps.reset() }
        return found
    }

    public func count(since t: TimeInterval) -> Int { events.filter { $0.at >= t }.count }
}

/// Exponential backoff with full jitter and a cap; gives up after maxAttempts (then manual recovery).
public struct Backoff: Sendable {
    public var base: TimeInterval = 0.5
    public var cap: TimeInterval = 30
    public var maxAttempts: Int = 12
    public private(set) var attempt = 0
    public init(base: TimeInterval = 0.5, cap: TimeInterval = 30, maxAttempts: Int = 12) {
        self.base = base; self.cap = cap; self.maxAttempts = maxAttempts
    }
    public var exhausted: Bool { attempt >= maxAttempts }
    /// nil when exhausted.
    public mutating func nextDelay(random: Double = Double.random(in: 0.5...1)) -> TimeInterval? {
        guard !exhausted else { return nil }
        let d = min(cap, base * pow(2, Double(attempt)))
        attempt += 1
        return d * random
    }
    public mutating func reset() { attempt = 0 }
}

/// Priority send queue: input jumps ahead of control, control ahead of bulk; at most one bulk frame is handed to the
/// socket at a time so a file transfer can't fill the kernel buffer in front of keystrokes.
public struct SendScheduler: Sendable {
    public static let maxQueued = 4096
    private var queues: [[Data]] = [[], [], []]
    private var bulkInFlight = false
    public private(set) var dropped = 0
    public init() {}

    public var isEmpty: Bool { queues.allSatisfy(\.isEmpty) }

    public mutating func enqueue(_ frame: Data, priority: Message.Priority) -> Bool {
        let i = priority.rawValue
        guard queues[i].count < Self.maxQueued else { dropped += 1; return false }
        queues[i].append(frame)
        return true
    }

    /// Next frame to hand to the transport, with a flag saying whether it is a bulk frame.
    public mutating func next() -> (Data, isBulk: Bool)? {
        for i in 0..<2 where !queues[i].isEmpty { return (queues[i].removeFirst(), false) }
        guard !bulkInFlight, !queues[2].isEmpty else { return nil }
        bulkInFlight = true
        return (queues[2].removeFirst(), true)
    }

    public mutating func bulkCompleted() { bulkInFlight = false }
    public mutating func clear() { queues = [[], [], []]; bulkInFlight = false }
    public var bulkQueued: Int { queues[2].count }
}

/// Scroll correction. Applied only to events the OS marks as discrete wheel or continuous (trackpad/Magic Mouse).
public struct ScrollProfile: Codable, Equatable, Sendable {
    public var enabled = false
    public var wheelSpeed = 1.0
    public var continuousSpeed = 1.0
    /// Reverse only discrete mouse wheels (trackpads keep the system "natural" setting).
    public var reverseWheel = false
    public var reverseHorizontal = false
    /// Lines per notch below which acceleration is cancelled for wheels (0 = keep system acceleration).
    public var flattenWheelAcceleration = false
    public init() {}

    public func apply(dx: Double, dy: Double, continuous: Bool) -> (Double, Double) {
        guard enabled else { return (dx, dy) }
        var x = dx, y = dy
        if continuous {
            x *= continuousSpeed; y *= continuousSpeed
        } else {
            if flattenWheelAcceleration { x = x.sign == .minus ? -min(abs(x), 1) : min(abs(x), 1); y = y.sign == .minus ? -min(abs(y), 1) : min(abs(y), 1) }
            x *= wheelSpeed; y *= wheelSpeed
            if reverseWheel { y = -y }
            if reverseHorizontal { x = -x }
        }
        return (x, y)
    }
}
