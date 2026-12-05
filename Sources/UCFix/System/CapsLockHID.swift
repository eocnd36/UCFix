import Foundation
import IOKit
import IOKit.hid
import IOKit.hidsystem

/// Watches Caps Lock (and Shift) at the HID level. This sees the *physical* press with real down/up timing, which
/// CGEvent flagsChanged doesn't give for Caps Lock. Requires Input Monitoring. Does not block or alter any key.
final class CapsLockHID {
    enum Source { case physical, universalControl }

    /// (isDown, source, timestamp seconds)
    var onCapsLock: ((Bool, Source, TimeInterval) -> Void)?
    private(set) var shiftDown = false
    private var manager: IOHIDManager?
    private(set) var isRunning = false

    private static let capsUsage: UInt32 = 0x39
    private static let shiftUsages: Set<UInt32> = [0xE1, 0xE5]

    @discardableResult
    func start() -> Bool {
        guard manager == nil else { return true }
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(m, [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
                                          kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard] as CFDictionary)
        // Only the keys we need are delivered to us — not general typing.
        let filter = ([Self.capsUsage] + Array(Self.shiftUsages)).map {
            [kIOHIDElementUsagePageKey: kHIDPage_KeyboardOrKeypad, kIOHIDElementUsageKey: $0] as CFDictionary
        }
        IOHIDManagerSetInputValueMatchingMultiple(m, filter as CFArray)
        IOHIDManagerRegisterInputValueCallback(m, { ctx, _, _, value in
            guard let ctx else { return }
            Unmanaged<CapsLockHID>.fromOpaque(ctx).takeUnretainedValue().handle(value)
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        guard IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            IOHIDManagerUnscheduleFromRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            return false
        }
        manager = m
        isRunning = true
        return true
    }

    func stop() {
        guard let m = manager else { return }
        IOHIDManagerUnscheduleFromRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerClose(m, IOOptionBits(kIOHIDOptionsTypeNone))
        manager = nil
        isRunning = false
    }

    deinit { stop() }

    private func handle(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        guard IOHIDElementGetUsagePage(element) == UInt32(kHIDPage_KeyboardOrKeypad) else { return }
        let usage = IOHIDElementGetUsage(element)
        let down = IOHIDValueGetIntegerValue(value) != 0
        if Self.shiftUsages.contains(usage) { shiftDown = down; return }
        guard usage == Self.capsUsage else { return }
        let t = IOHIDValueGetTimeStamp(value) // mach absolute time, same clock as DispatchTime.uptimeNanoseconds
        onCapsLock?(down, Self.source(of: IOHIDElementGetDevice(element)), Self.machToSeconds(t))
    }

    /// Universal Control delivers keys on the target Mac through a virtual HID keyboard.
    private static func source(of device: IOHIDDevice) -> Source {
        // Seen on macOS 26.5: transport "UniversalControl", product "V-UC …". Older reports: product "Universal Control".
        func prop(_ k: String) -> String {
            (IOHIDDeviceGetProperty(device, k as CFString) as? String ?? "").lowercased().replacingOccurrences(of: " ", with: "")
        }
        let product = prop(kIOHIDProductKey), transport = prop(kIOHIDTransportKey)
        if product.contains("universalcontrol") || transport.contains("universalcontrol") || product.hasPrefix("v-uc")
            || transport.contains("virtual") || product.contains("virtual") {
            return .universalControl
        }
        return .physical
    }

    private static let timebase: mach_timebase_info_data_t = { var t = mach_timebase_info_data_t(); mach_timebase_info(&t); return t }()
    private static func machToSeconds(_ t: UInt64) -> TimeInterval {
        Double(t) * Double(timebase.numer) / Double(timebase.denom) / 1e9
    }

    // MARK: Caps Lock lock state (IOHIDSystem, public IOKit API)

    static func capsLockState() -> Bool {
        withConnection { c in
            var on = false
            IOHIDGetModifierLockState(c, Int32(kIOHIDCapsLockState), &on)
            return on
        } ?? false
    }

    static func setCapsLock(_ on: Bool) {
        _ = withConnection { c in IOHIDSetModifierLockState(c, Int32(kIOHIDCapsLockState), on) }
    }

    private static func withConnection<R>(_ body: (io_connect_t) -> R) -> R? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var connect: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connect) == KERN_SUCCESS else { return nil }
        defer { IOServiceClose(connect) }
        return body(connect)
    }
}
