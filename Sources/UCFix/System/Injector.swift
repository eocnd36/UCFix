import AppKit
import Carbon
import CoreGraphics
import UCFixCore

/// Marks every event UC Fix posts so our own event tap ignores it (no re-processing, no loops).
let ucfixEventMarker: Int64 = 0x5543_4649_5821 // "UCFIX!"

/// Posts input received from a paired controller (Independent mode, receiving side). Runs on the network queue.
final class Injector {
    struct Gate {
        var screenLocked = false
        var paused = false
    }

    private var tracker = KeyStateTracker()
    private var position = CGPoint.zero
    private let source: CGEventSource? = {
        let s = CGEventSource(stateID: .privateState)
        s?.userData = ucfixEventMarker
        return s
    }()
    private(set) var controllingPeer: String?
    let gate = Locked(Gate())
    private(set) var blockedEvents = 0

    var displays: () -> [WireRect] = { [] }

    func begin(peer: String, x: Float, y: Float) {
        // Refresh the gate both ways: a late lock notification must not keep an unlocked Mac blocked.
        let locked = SystemMonitor.screenLocked
        gate.write { $0.screenLocked = locked }
        if locked { return } // don't take control of a locked Mac
        controllingPeer = peer
        warp(to: CGPoint(x: CGFloat(x), y: CGFloat(y)))
        EventLog.shared.add("input", "Remote control started")
    }

    /// Release everything this peer is holding. Called on controlEnd, disconnect, lock, sleep, emergency stop.
    func end(reason: String) {
        for m in tracker.releaseAll(at: Float(position.x), Float(position.y)) { post(m, force: true) }
        if controllingPeer != nil { EventLog.shared.add("input", "Remote control ended: \(reason)") }
        controllingPeer = nil
    }

    func handle(_ m: Message, from peer: String) {
        switch m {
        case let .controlBegin(x, y): begin(peer: peer, x: x, y: y); return
        case .controlEnd: end(reason: "controller left"); return
        case .releaseAll: end(reason: "release requested"); return
        default: break
        }
        guard controllingPeer == peer else { return } // only the peer that took control may inject
        let g = gate.read { $0 }
        if g.screenLocked || g.paused { blockedEvents += 1; end(reason: g.screenLocked ? "screen locked" : "paused"); return }
        // Never type into secure fields remotely. Checked live per key (a cheap local call) rather than polled.
        // Key-ups always pass: they leak nothing, and dropping one would leave the key held down.
        if case let .key(_, down, _, _) = m, down, SystemMonitor.secureInput { blockedEvents += 1; return }
        if case let .systemKey(data1, _) = m, (data1 >> 8) & 0xFF == 0x0A, SystemMonitor.secureInput { blockedEvents += 1; return }
        guard tracker.admit(m) else { return }
        post(m, force: false)
    }

    private func post(_ m: Message, force: Bool) {
        let e: CGEvent?
        switch m {
        case let .key(code, down, flags, isRepeat):
            e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            e?.flags = CGEventFlags(rawValue: flags)
            e?.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
        case let .flagsChanged(code, flags):
            e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
            e?.type = .flagsChanged
            e?.flags = CGEventFlags(rawValue: flags)
        case let .systemKey(data1, flags):
            e = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(flags)),
                                   timestamp: 0, windowNumber: 0, context: nil, subtype: 8, data1: Int(data1), data2: -1)?.cgEvent
        case let .pointer(x, y, dx, dy):
            let p = clamp(CGPoint(x: CGFloat(x), y: CGFloat(y)))
            position = p
            let held = tracker.buttons
            let type: CGEventType = held.contains(0) ? .leftMouseDragged : held.contains(1) ? .rightMouseDragged : held.isEmpty ? .mouseMoved : .otherMouseDragged
            let button: CGMouseButton = held.contains(0) ? .left : held.contains(1) ? .right : .center
            e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: button)
            e?.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx.rounded()))
            e?.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy.rounded()))
        case let .button(index, down, clickCount, x, y):
            let p = clamp(CGPoint(x: CGFloat(x), y: CGFloat(y)))
            position = p
            let type: CGEventType
            switch (index, down) {
            case (0, true): type = .leftMouseDown
            case (0, false): type = .leftMouseUp
            case (1, true): type = .rightMouseDown
            case (1, false): type = .rightMouseUp
            case (_, true): type = .otherMouseDown
            case (_, false): type = .otherMouseUp
            }
            e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p,
                        mouseButton: CGMouseButton(rawValue: UInt32(index)) ?? .center)
            e?.setIntegerValueField(.mouseEventButtonNumber, value: Int64(index))
            e?.setIntegerValueField(.mouseEventClickState, value: Int64(max(1, clickCount)))
        case let .scroll(dx, dy, continuous, phase, momentum):
            e = CGEvent(scrollWheelEvent2Source: source, units: continuous ? .pixel : .line, wheelCount: 2,
                        wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()), wheel3: 0)
            if continuous {
                e?.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                e?.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: Double(dy))
                e?.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: Double(dx))
                e?.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase))
                e?.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum))
            }
        default:
            e = nil
        }
        guard let e else { return }
        e.setIntegerValueField(.eventSourceUserData, value: ucfixEventMarker)
        e.post(tap: .cghidEventTap)
    }

    /// Modifiers the session still thinks are down although no physical key holds them (e.g. a key-up lost during
    /// sleep or a dropped remote session). Posts one flagsChanged with only the physically held modifiers.
    @discardableResult
    static func clearStuckModifiers() -> Bool {
        let mask = CGEventFlags(rawValue: ModifierFlags.deviceIndependentMask)
        let session = CGEventSource.flagsState(.combinedSessionState).intersection(mask)
        let physical = CGEventSource.flagsState(.hidSystemState).intersection(mask)
        guard session != physical else { return false }
        let src = CGEventSource(stateID: .privateState)
        src?.userData = ucfixEventMarker
        for code in ModifierFlags.keyCodes(for: session.subtracting(physical).rawValue) {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false) else { continue }
            e.type = .flagsChanged
            e.flags = physical
            e.setIntegerValueField(.eventSourceUserData, value: ucfixEventMarker)
            e.post(tap: .cghidEventTap)
        }
        EventLog.shared.add("input", "Released stuck modifier keys")
        return true
    }

    private func warp(to p: CGPoint) {
        let c = clamp(p)
        position = c
        CGWarpMouseCursorPosition(c)
        // Warping suppresses local mouse input briefly by default; undo that so the local mouse keeps working.
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    private func clamp(_ p: CGPoint) -> CGPoint {
        let d = displays()
        guard !d.isEmpty else { return p }
        let c = ScreenWorld.clamp(Double(p.x), Double(p.y), to: d)
        return CGPoint(x: c.x, y: c.y)
    }
}
