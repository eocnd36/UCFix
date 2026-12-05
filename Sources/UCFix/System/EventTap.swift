import CoreGraphics
import Foundation
import UCFixCore

/// A CGEventTap on its own thread + run loop so input never waits on the main thread.
/// `process` returns the event to pass on (possibly modified) or nil to consume it.
final class EventTap {
    struct Stats {
        var processingMicros = SampleWindow(capacity: 4096)
        var timeoutsRecovered = 0
        var userInputDisabled = 0
        var eventsSeen = 0
    }

    let stats = Locked(Stats())
    private let mask: CGEventMask
    private let listenOnly: Bool
    private let process: (CGEventType, CGEvent) -> CGEvent?
    private var thread: Thread?
    private var runLoop: CFRunLoop?
    private var port: CFMachPort?
    private let ready = DispatchSemaphore(value: 0)
    private(set) var isActive = false

    init(mask: CGEventMask, listenOnly: Bool, process: @escaping (CGEventType, CGEvent) -> CGEvent?) {
        self.mask = mask; self.listenOnly = listenOnly; self.process = process
    }

    /// Returns false when the tap can't be created (missing permission). Never crashes.
    @discardableResult
    func start() -> Bool {
        guard thread == nil else { return isActive }
        let t = Thread { [weak self] in self?.run() }
        t.name = "app.ucfix.eventtap"
        t.qualityOfService = .userInteractive
        thread = t
        t.start()
        ready.wait()
        if !isActive { thread = nil }
        return isActive
    }

    func stop() {
        guard let rl = runLoop else { return }
        if let port { CGEvent.tapEnable(tap: port, enable: false) }
        CFRunLoopStop(rl)
        runLoop = nil; port = nil; thread = nil; isActive = false
    }

    deinit { stop() }

    private func run() {
        let info = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                           options: listenOnly ? .listenOnly : .defaultTap,
                                           eventsOfInterest: mask, callback: Self.callback, userInfo: info) else {
            isActive = false
            ready.signal()
            return
        }
        self.port = port
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        runLoop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(runLoop, src, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        isActive = true
        ready.signal()
        CFRunLoopRun()
    }

    private static let callback: CGEventTapCallBack = { _, type, event, info in
        guard let info else { return Unmanaged.passUnretained(event) }
        let tap = Unmanaged<EventTap>.fromOpaque(info).takeUnretainedValue()
        switch type {
        case .tapDisabledByTimeout:
            // The system disables slow taps; re-enable and record it (shows up in diagnostics).
            if let p = tap.port { CGEvent.tapEnable(tap: p, enable: true) }
            tap.stats.write { $0.timeoutsRecovered += 1 }
            EventLog.shared.add("tap", "Event tap was disabled by timeout and re-enabled")
            return Unmanaged.passUnretained(event)
        case .tapDisabledByUserInput:
            if let p = tap.port { CGEvent.tapEnable(tap: p, enable: true) }
            tap.stats.write { $0.userInputDisabled += 1 }
            return Unmanaged.passUnretained(event)
        default:
            break
        }
        // Our own injected events pass straight through.
        if event.getIntegerValueField(.eventSourceUserData) == ucfixEventMarker { return Unmanaged.passUnretained(event) }
        let t0 = uptimeNanos()
        let out = tap.process(type, event)
        let us = Double(uptimeNanos() - t0) / 1000
        tap.stats.write { $0.processingMicros.add(us); $0.eventsSeen += 1 }
        guard let out else { return nil }
        return out === event ? Unmanaged.passUnretained(event) : Unmanaged.passRetained(out)
    }

    static func mask(_ types: [CGEventType]) -> CGEventMask {
        types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
    }
}
