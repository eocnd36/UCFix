import Foundation

public enum Edge: String, Codable, CaseIterable, Sendable { case left, right, top, bottom }

/// One Mac's displays placed in a shared "world" plane. world = local + offset.
public struct DevicePlacement: Codable, Equatable, Sendable {
    public var deviceID: String
    public var displays: [WireRect]
    public var offsetX: Double
    public var offsetY: Double
    public init(deviceID: String, displays: [WireRect], offsetX: Double = 0, offsetY: Double = 0) {
        self.deviceID = deviceID; self.displays = displays; self.offsetX = offsetX; self.offsetY = offsetY
    }
    public var worldDisplays: [WireRect] {
        displays.map { WireRect(x: $0.x + offsetX, y: $0.y + offsetY, width: $0.width, height: $0.height) }
    }
    public var worldBounds: WireRect? {
        let w = worldDisplays
        guard let minX = w.map(\.minX).min(), let minY = w.map(\.minY).min(),
              let maxX = w.map(\.maxX).max(), let maxY = w.map(\.maxY).max() else { return nil }
        return WireRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

/// Independent-mode screen arrangement (NOT Apple's Universal Control arrangement, which is not readable).
public struct ScreenWorld: Codable, Equatable, Sendable {
    public var devices: [DevicePlacement]
    public init(devices: [DevicePlacement]) { self.devices = devices }

    public func placement(_ id: String) -> DevicePlacement? { devices.first { $0.deviceID == id } }

    /// Which device owns a world point, and the point in that device's own coordinates.
    public func locate(_ x: Double, _ y: Double) -> (deviceID: String, x: Double, y: Double)? {
        for d in devices {
            for r in d.worldDisplays where r.contains(x, y) {
                return (d.deviceID, x - d.offsetX, y - d.offsetY)
            }
        }
        return nil
    }

    /// Clamp a device-local point onto that device's displays (handles gaps between mismatched monitors).
    public static func clamp(_ x: Double, _ y: Double, to displays: [WireRect]) -> (x: Double, y: Double) {
        var best: (Double, Double, Double)?
        for r in displays {
            let cx = min(max(x, r.minX), r.maxX - 1), cy = min(max(y, r.minY), r.maxY - 1)
            let d = (cx - x) * (cx - x) + (cy - y) * (cy - y)
            if best == nil || d < best!.2 { best = (cx, cy, d) }
        }
        return best.map { ($0.0, $0.1) } ?? (x, y)
    }

    /// Cursor at device-local (x, y) on `from` moves by (dx, dy). If the move leaves `from`'s displays and lands on
    /// another device, return that device and the entry point in its coordinates. The OS pins the cursor at screen
    /// edges, so the probe is pushed at least `minPush` points outward to cross reliably.
    public func crossing(from: String, x: Double, y: Double, dx: Double, dy: Double, minPush: Double = 2) -> (deviceID: String, x: Double, y: Double)? {
        guard let p = placement(from) else { return nil }
        func push(_ d: Double) -> Double { d > 0 ? max(d, minPush) : d < 0 ? min(d, -minPush) : 0 }
        let wx = x + p.offsetX + push(dx), wy = y + p.offsetY + push(dy)
        if p.worldDisplays.contains(where: { $0.contains(wx, wy) }) { return nil }
        guard let hit = locate(wx, wy), hit.deviceID != from else { return nil }
        return hit
    }

    /// Snap a dragged device so it touches the nearest edge of the union of the others (no overlap, no gap).
    public mutating func snap(_ id: String) {
        guard let i = devices.firstIndex(where: { $0.deviceID == id }), let b = devices[i].worldBounds else { return }
        let others = devices.filter { $0.deviceID != id }.compactMap(\.worldBounds)
        guard let minX = others.map(\.minX).min(), let maxX = others.map(\.maxX).max(),
              let minY = others.map(\.minY).min(), let maxY = others.map(\.maxY).max() else { return }
        let candidates: [(Double, Double)] = [
            (maxX - b.minX, 0), (minX - b.maxX, 0), // right / left
            (0, maxY - b.minY), (0, minY - b.maxY), // below / above
        ]
        // Pick the candidate that moves the least, then keep the cross-axis overlapping at least 100 pt.
        let (mx, my) = candidates.min { abs($0.0) + abs($0.1) < abs($1.0) + abs($1.1) }!
        devices[i].offsetX += mx; devices[i].offsetY += my
        if mx != 0 {
            devices[i].offsetY += Self.overlapFix(b.minY + my, b.maxY + my, minY, maxY)
        } else {
            devices[i].offsetX += Self.overlapFix(b.minX + mx, b.maxX + mx, minX, maxX)
        }
    }

    private static func overlapFix(_ a0: Double, _ a1: Double, _ b0: Double, _ b1: Double, minOverlap: Double = 100) -> Double {
        let need = min(minOverlap, a1 - a0, b1 - b0)
        if a1 - b0 < need { return b0 + need - a1 }
        if b1 - a0 < need { return b1 - need - a0 }
        return 0
    }
}

/// Requires the user to keep pushing past an edge before switching Macs (prevents accidental hops).
public struct EdgeResistance: Sendable {
    public var threshold: Double
    private var accumulated = 0.0
    private var lastAt: TimeInterval = 0
    public init(threshold: Double = 0) { self.threshold = threshold }
    public mutating func push(_ amount: Double, at t: TimeInterval) -> Bool {
        if t - lastAt > 0.3 { accumulated = 0 }
        lastAt = t
        accumulated += abs(amount)
        if accumulated >= threshold { accumulated = 0; return true }
        return false
    }
    public mutating func reset() { accumulated = 0 }
}

/// Sender-side backpressure: while the network is still sending earlier frames, pointer moves are merged into one
/// (latest position, summed delta) instead of queueing up stale positions. Never merges across buttons/keys.
public struct PointerCoalescer: Sendable {
    public let maxInFlight: Int
    private var inFlight = 0
    private var pending: (x: Float, y: Float, dx: Float, dy: Float)?
    public private(set) var merged = 0
    public init(maxInFlight: Int = 2) { self.maxInFlight = maxInFlight }

    public mutating func move(x: Float, y: Float, dx: Float, dy: Float) -> Message? {
        if let p = pending {
            pending = (x, y, p.dx + dx, p.dy + dy); merged += 1
        } else {
            pending = (x, y, dx, dy)
        }
        return inFlight < maxInFlight ? takePending() : nil
    }

    /// Before any ordered event (button/key/scroll): flush the merged move so ordering is preserved.
    public mutating func flush() -> Message? { takePending() }

    public mutating func sendCompleted() -> Message? {
        inFlight = max(0, inFlight - 1)
        return takePending()
    }

    public mutating func reset() { inFlight = 0; pending = nil }

    private mutating func takePending() -> Message? {
        guard let p = pending else { return nil }
        pending = nil; inFlight += 1
        return .pointer(x: p.x, y: p.y, dx: p.dx, dy: p.dy)
    }
}

/// Per-device pointer speed for Independent mode deltas. Linear by default (no hidden smoothing = no added lag).
public struct PointerProfile: Codable, Equatable, Sendable {
    public var sensitivity: Double = 1.0
    /// 0 = linear. >0 adds speed-dependent gain: gain = 1 + acceleration * |v|/1000 (capped at 4x).
    public var acceleration: Double = 0
    public init(sensitivity: Double = 1.0, acceleration: Double = 0) {
        self.sensitivity = sensitivity; self.acceleration = acceleration
    }
    public func apply(dx: Double, dy: Double, dt: TimeInterval) -> (Double, Double) {
        var g = sensitivity
        if acceleration > 0, dt > 0 {
            let speed = (dx * dx + dy * dy).squareRoot() / dt
            g *= min(4, 1 + acceleration * speed / 1000)
        }
        return (dx * g, dy * g)
    }
}
