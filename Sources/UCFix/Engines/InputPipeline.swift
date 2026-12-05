import AppKit
import CoreGraphics
import UCFixCore

/// The event-tap callback body. Runs on the tap thread; all state sits behind one lock so main/network threads can
/// end control safely (disconnect, lock screen, emergency stop).
final class InputPipeline {
    struct Settings {
        var mode: OperatingMode = .native
        var paused = false
        var scroll = ScrollProfile()
        var world = ScreenWorld(devices: [])
        var localID = ""
        var profiles: [String: PointerProfile] = [:]
        var edgeResistance: Double = 0
        var independentAllowed = false
        var connected: Set<String> = []
        var stutterDiagnostics = true
    }

    struct Control {
        var target: String?
        var x = 0.0, y = 0.0
        var router = KeyRouter<String>()
        var edge = EdgeResistance()
        var lastMove: TimeInterval = 0
        var buttonsDown: Set<Int64> = []
    }

    struct StutterContext {
        var detector = StutterDetector()
        var withAWDL = 0
        var withLoad = 0
    }

    static let local = "local"
    let settings = Locked(Settings())
    let stutter = Locked(StutterContext())
    private let control = Locked(Control())
    private let peers: PeerManager
    var onControlChanged: ((String?) -> Void)?
    var onEmergency: (() -> Void)?

    init(peers: PeerManager) { self.peers = peers }

    var currentTarget: String? { control.read { $0.target } }

    // MARK: Tap callback

    func process(_ type: CGEventType, _ event: CGEvent) -> CGEvent? {
        // Hot path (every input event): read only the flags; the full settings (arrangement, profiles) only for Independent.
        let (mode, paused, stutterOn, scroll) = settings.read { ($0.mode, $0.paused, $0.stutterDiagnostics, $0.scroll) }
        // Emergency release: Control-Option-Command-Escape, always handled first, in every mode.
        if type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == 53 {
            let f = event.flags
            if f.contains(.maskControl) && f.contains(.maskAlternate) && f.contains(.maskCommand) {
                endControl(reason: "emergency hotkey")
                DispatchQueue.main.async { self.onEmergency?() }
                return nil
            }
        }
        if stutterOn, type == .mouseMoved || type == .leftMouseDragged || type == .rightMouseDragged || type == .otherMouseDragged {
            let dx = Double(event.getIntegerValueField(.mouseEventDeltaX)), dy = Double(event.getIntegerValueField(.mouseEventDeltaY))
            let froze = stutter.write { $0.detector.observe(at: uptimeSeconds(), dx: dx, dy: dy) != nil }
            if froze {
                // Correlate with the state at this moment (rare event), off the tap thread.
                DispatchQueue.global(qos: .utility).async { [stutter] in
                    let awdl = SystemMonitor.interfaceUp("awdl0") == true
                    let high = (SystemMonitor.loadAverage1m ?? 0) > Double(ProcessInfo.processInfo.activeProcessorCount) * 1.5
                    stutter.write { c in
                        if awdl { c.withAWDL += 1 }
                        if high { c.withLoad += 1 }
                    }
                }
            }
        }
        guard !paused, mode != .native else { return event }
        if mode == .enhanced { return type == .scrollWheel ? normalizeScroll(event, scroll) : event }
        let s = settings.read { $0 }
        // Independent mode
        guard s.independentAllowed else { return type == .scrollWheel ? normalizeScroll(event, s.scroll) : event }
        if let target = control.read({ $0.target }) {
            guard s.connected.contains(target) else { endControl(reason: "peer gone"); return event }
            return forward(type, event, to: target, s)
        }
        trackButtons(type, event)
        if type == .mouseMoved, let hop = edgeCrossing(event, s) { beginControl(hop.0, x: hop.1, y: hop.2); return nil }
        // Key-ups for keys pressed while a remote Mac had control still go there.
        if type == .keyUp || type == .keyDown {
            let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            let rep = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            let dest = control.write { $0.router.route(code: code, down: type == .keyDown, isRepeat: rep, current: Self.local) }
            if dest != Self.local {
                peers.sendOrdered(.key(code: code, down: type == .keyDown, flags: event.flags.rawValue, isRepeat: rep), to: dest)
                return nil
            }
        }
        return type == .scrollWheel ? normalizeScroll(event, s.scroll) : event
    }

    // MARK: Independent mode

    private func trackButtons(_ type: CGEventType, _ event: CGEvent) {
        let n = event.getIntegerValueField(.mouseEventButtonNumber)
        switch type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: control.write { _ = $0.buttonsDown.insert(n) }
        case .leftMouseUp, .rightMouseUp, .otherMouseUp: control.write { _ = $0.buttonsDown.remove(n) }
        default: break
        }
    }

    private func edgeCrossing(_ event: CGEvent, _ s: Settings) -> (String, Double, Double)? {
        // Never hop mid-drag: the remote would get a drag without a mouse-down (stuck button / lost drop).
        guard control.read({ $0.buttonsDown.isEmpty }) else { return nil }
        let p = event.location
        let dx = Double(event.getIntegerValueField(.mouseEventDeltaX)), dy = Double(event.getIntegerValueField(.mouseEventDeltaY))
        guard dx != 0 || dy != 0, let hit = s.world.crossing(from: s.localID, x: p.x, y: p.y, dx: dx, dy: dy),
              s.connected.contains(hit.deviceID) else { return nil }
        let pass = control.write { c -> Bool in
            c.edge.threshold = s.edgeResistance
            return c.edge.push(abs(dx) + abs(dy), at: uptimeSeconds())
        }
        return pass ? (hit.deviceID, hit.x, hit.y) : nil
    }

    private func beginControl(_ target: String, x: Double, y: Double) {
        control.write { $0.target = target; $0.x = x; $0.y = y; $0.lastMove = uptimeSeconds(); $0.edge.reset() }
        CGAssociateMouseAndMouseCursorPosition(0) // freeze the local cursor at the edge; deltas still arrive
        peers.sendOrdered(.controlBegin(x: Float(x), y: Float(y)), to: target)
        DispatchQueue.main.async { self.onControlChanged?(target) }
    }

    /// Ends remote control from any thread. Safe to call repeatedly.
    func endControl(reason: String, at point: CGPoint? = nil) {
        guard let old = control.write({ c -> String? in let t = c.target; c.target = nil; return t }) else { return }
        peers.sendOrdered(.controlEnd, to: old)
        if let point { CGWarpMouseCursorPosition(point) }
        CGAssociateMouseAndMouseCursorPosition(1)
        DispatchQueue.main.async { self.onControlChanged?(nil) }
        EventLog.shared.add("input", "Control returned to this Mac (\(reason))")
    }

    private func forward(_ type: CGEventType, _ event: CGEvent, to target: String, _ s: Settings) -> CGEvent? {
        switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            let rdx = Double(event.getIntegerValueField(.mouseEventDeltaX)), rdy = Double(event.getIntegerValueField(.mouseEventDeltaY))
            let now = uptimeSeconds()
            let profile = s.profiles[target] ?? PointerProfile()
            let (dx, dy) = control.read { profile.apply(dx: rdx, dy: rdy, dt: now - $0.lastMove) }
            let (cx, cy, held) = control.read { ($0.x, $0.y, !$0.buttonsDown.isEmpty) }
            if !held, let hit = s.world.crossing(from: target, x: cx, y: cy, dx: dx, dy: dy) {
                if hit.deviceID == s.localID {
                    endControl(reason: "edge", at: CGPoint(x: hit.x, y: hit.y))
                    return nil
                }
                if s.connected.contains(hit.deviceID) {
                    peers.sendOrdered(.controlEnd, to: target)
                    control.write { $0.target = hit.deviceID; $0.x = hit.x; $0.y = hit.y; $0.lastMove = now }
                    peers.sendOrdered(.controlBegin(x: Float(hit.x), y: Float(hit.y)), to: hit.deviceID)
                    DispatchQueue.main.async { self.onControlChanged?(hit.deviceID) }
                    return nil
                }
            }
            let displays = s.world.placement(target)?.displays ?? []
            let p = ScreenWorld.clamp(cx + dx, cy + dy, to: displays)
            control.write { $0.x = p.x; $0.y = p.y; $0.lastMove = now }
            peers.sendPointer(x: Float(p.x), y: Float(p.y), dx: Float(dx), dy: Float(dy), to: target)
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp:
            trackButtons(type, event)
            let down = type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown
            let (x, y) = control.read { ($0.x, $0.y) }
            peers.sendOrdered(.button(index: UInt8(clamping: event.getIntegerValueField(.mouseEventButtonNumber)), down: down,
                                      clickCount: UInt8(clamping: event.getIntegerValueField(.mouseEventClickState)),
                                      x: Float(x), y: Float(y)), to: target)
        case .scrollWheel:
            let continuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
            var dy = continuous ? event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1) : event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
            var dx = continuous ? event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2) : event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
            (dx, dy) = s.scroll.apply(dx: dx, dy: dy, continuous: continuous)
            peers.sendOrdered(.scroll(dx: Float(dx), dy: Float(dy), continuous: continuous,
                                      phase: UInt8(clamping: event.getIntegerValueField(.scrollWheelEventScrollPhase)),
                                      momentum: UInt8(clamping: event.getIntegerValueField(.scrollWheelEventMomentumPhase))), to: target)
        case .keyDown, .keyUp:
            let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            let rep = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            let dest = control.write { $0.router.route(code: code, down: type == .keyDown, isRepeat: rep, current: target) }
            if dest == Self.local { return event } // key went down locally before the hop: let its up through here
            peers.sendOrdered(.key(code: code, down: type == .keyDown, flags: event.flags.rawValue, isRepeat: rep), to: dest)
        case .flagsChanged:
            let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            if code == 57 { return nil } // Caps Lock: handled by the language engine, never toggled remotely
            peers.sendOrdered(.flagsChanged(code: code, flags: event.flags.rawValue), to: target)
        default:
            // NX_SYSDEFINED (14): media / brightness keys, subtype 8.
            if type.rawValue == 14, let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 {
                peers.sendOrdered(.systemKey(data1: Int32(truncatingIfNeeded: ns.data1), flags: event.flags.rawValue), to: target)
                return nil
            }
            return event
        }
        return nil
    }

    // MARK: Enhanced mode

    private func normalizeScroll(_ event: CGEvent, _ p: ScrollProfile) -> CGEvent? {
        guard p.enabled else { return event }
        let continuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        if continuous {
            let (x, y) = p.apply(dx: event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2),
                                 dy: event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1), continuous: true)
            event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: y)
            event.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: x)
        } else {
            let (x, y) = p.apply(dx: event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2),
                                 dy: event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1), continuous: false)
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: y)
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: x)
            event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64(y.rounded(.awayFromZero)))
            event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64(x.rounded(.awayFromZero)))
            let pt1 = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
            if pt1 != 0 { event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: y * 10) }
        }
        return event
    }

    static let independentMask = EventTap.mask([.keyDown, .keyUp, .flagsChanged, .mouseMoved, .leftMouseDown, .leftMouseUp,
                                                .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
                                                .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel,
                                                CGEventType(rawValue: 14)!])
    static let enhancedMask = EventTap.mask([.keyDown, .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel])
    static let observeMask = EventTap.mask([.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged])
}
