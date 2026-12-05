import Foundation

/// Receiver-side view of what the remote controller is currently holding down.
/// Drops duplicate downs and orphan ups, and can release everything on disconnect so nothing stays stuck.
public struct KeyStateTracker: Sendable {
    public private(set) var keys: Set<UInt16> = []
    public private(set) var buttons: Set<UInt8> = []
    public private(set) var flags: UInt64 = 0
    public private(set) var droppedDuplicates = 0
    public private(set) var droppedOrphans = 0
    public init() {}

    public var isIdle: Bool { keys.isEmpty && buttons.isEmpty && flags & ModifierFlags.deviceIndependentMask == 0 }

    /// Returns whether the event should be injected.
    public mutating func admit(_ m: Message) -> Bool {
        switch m {
        case let .key(code, down, flags, isRepeat):
            self.flags = flags
            if down {
                if keys.contains(code) && !isRepeat { droppedDuplicates += 1; return false }
                if !keys.contains(code) && isRepeat { droppedOrphans += 1; return false } // repeat without a down
                keys.insert(code)
            } else {
                guard keys.remove(code) != nil else { droppedOrphans += 1; return false }
            }
            return true
        case let .flagsChanged(_, flags):
            self.flags = flags
            return true
        case let .button(i, down, _, _, _):
            if down {
                guard buttons.insert(i).inserted else { droppedDuplicates += 1; return false }
            } else {
                guard buttons.remove(i) != nil else { droppedOrphans += 1; return false }
            }
            return true
        default:
            return true
        }
    }

    /// Events that bring the receiver back to "nothing pressed", in a safe order (buttons, keys, then modifiers).
    public mutating func releaseAll(at x: Float = 0, _ y: Float = 0) -> [Message] {
        var out: [Message] = buttons.sorted().map { .button(index: $0, down: false, clickCount: 1, x: x, y: y) }
        out += keys.sorted().map { .key(code: $0, down: false, flags: 0, isRepeat: false) }
        if flags & ModifierFlags.deviceIndependentMask != 0 {
            out += ModifierFlags.keyCodes(for: flags).map { .flagsChanged(code: $0, flags: 0) }
        }
        keys = []; buttons = []; flags = 0
        return out
    }
}

/// CGEventFlags bit values (stable public constants) so Core stays free of CoreGraphics.
public enum ModifierFlags {
    public static let capsLock: UInt64 = 0x10000
    public static let shift: UInt64 = 0x20000
    public static let control: UInt64 = 0x40000
    public static let option: UInt64 = 0x80000
    public static let command: UInt64 = 0x100000
    public static let numericPad: UInt64 = 0x200000
    public static let secondaryFn: UInt64 = 0x800000
    public static let deviceIndependentMask: UInt64 = shift | control | option | command | secondaryFn

    /// Virtual key codes to send key-up for each held modifier (left-side variants; any side clears the flag).
    public static func keyCodes(for flags: UInt64) -> [UInt16] {
        var codes: [UInt16] = []
        if flags & shift != 0 { codes.append(56) }
        if flags & control != 0 { codes.append(59) }
        if flags & option != 0 { codes.append(58) }
        if flags & command != 0 { codes.append(55) }
        if flags & secondaryFn != 0 { codes.append(63) }
        return codes
    }
}

/// Controller side: a key-up always goes to the device that received its key-down,
/// even if the control target changed while the key was held. Prevents stuck keys on the old target.
public struct KeyRouter<Target: Hashable> {
    private var downTargets: [UInt16: Target] = [:]
    public init() {}

    public mutating func route(code: UInt16, down: Bool, isRepeat: Bool = false, current: Target) -> Target {
        if down {
            if isRepeat, let t = downTargets[code] { return t }
            downTargets[code] = current
            return current
        }
        return downTargets.removeValue(forKey: code) ?? current
    }

    public var heldKeys: [UInt16: Target] { downTargets }
    public mutating func reset() { downTargets = [:] }
}

// MARK: - Caps Lock

public enum CapsLockPolicy: String, Codable, CaseIterable, Sendable {
    /// Leave Caps Lock to macOS.
    case system
    /// Every press switches Korean/English; Caps Lock itself is never engaged (Shift+Caps toggles it).
    case switchOnly
    /// Short press switches, holding past the threshold engages Caps Lock.
    case tapSwitchHoldCaps
}

public enum CapsLockAction: Equatable, Sendable {
    case toggleLanguage
    case revertLanguage
    case setCapsLock(Bool)
}

/// Pure state machine for the physical Caps Lock key (driven by IOHID down/up timestamps).
public struct CapsLockEngine: Sendable {
    public var policy: CapsLockPolicy
    public var holdThreshold: TimeInterval
    /// Switch on key-down (fast) and undo if it turns into a hold, instead of waiting for key-up.
    public var optimistic: Bool

    private var downAt: TimeInterval?
    private var capsWasOn = false
    private var switched = false
    private var holdFired = false

    public init(policy: CapsLockPolicy = .tapSwitchHoldCaps, holdThreshold: TimeInterval = 0.35, optimistic: Bool = true) {
        self.policy = policy; self.holdThreshold = holdThreshold; self.optimistic = optimistic
    }

    public var isHeld: Bool { downAt != nil }

    public mutating func keyDown(at t: TimeInterval, capsLockOn: Bool, shift: Bool) -> [CapsLockAction] {
        guard policy != .system, downAt == nil else { return [] }
        downAt = t; capsWasOn = capsLockOn; switched = false; holdFired = false
        if shift { downAt = nil; return [.setCapsLock(!capsLockOn)] }    // Shift+Caps: plain Caps Lock toggle
        if capsLockOn { downAt = nil; return [.setCapsLock(false)] }    // Caps on: a press only turns it off
        switch policy {
        case .switchOnly:
            downAt = nil
            return [.setCapsLock(false), .toggleLanguage]
        case .tapSwitchHoldCaps:
            if optimistic { switched = true; return [.setCapsLock(false), .toggleLanguage] }
            return [.setCapsLock(false)]
        case .system:
            return []
        }
    }

    /// Call periodically (or from a one-shot timer at downAt + threshold) while the key is held.
    public mutating func tick(at t: TimeInterval) -> [CapsLockAction] {
        guard policy == .tapSwitchHoldCaps, let d = downAt, !holdFired, t - d >= holdThreshold else { return [] }
        holdFired = true
        var out: [CapsLockAction] = []
        if switched { out.append(.revertLanguage); switched = false }
        out.append(.setCapsLock(true))
        return out
    }

    public mutating func keyUp(at t: TimeInterval) -> [CapsLockAction] {
        guard let d = downAt else { return [] }
        var out = tick(at: t)
        downAt = nil
        if out.isEmpty && !holdFired && !optimistic && t - d < holdThreshold { out = [.toggleLanguage] }
        return out
    }
}
