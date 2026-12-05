import AppKit
import Carbon
import CoreWLAN
import Darwin
import Network
import UCFixCore

/// Reads system state through public interfaces only. Nothing here changes system settings.
final class SystemMonitor {
    struct NetworkState: Equatable {
        var interfaces: [String] = []
        var usesWiFi = false
        var usesEthernet = false
        var satisfied = false
        var vpnLikely = false
    }

    var onSleep: (() -> Void)?
    var onWake: (() -> Void)?
    var onLock: (() -> Void)?
    var onUnlock: (() -> Void)?
    var onNetworkChange: ((NetworkState) -> Void)?
    var onDisplaysChange: (() -> Void)?

    private(set) var network = NetworkState()
    private var hasPath = false
    private let pathMonitor = NWPathMonitor()
    private var observers: [NSObjectProtocol] = []
    private var lastCPU: (wall: TimeInterval, cpu: TimeInterval)?

    func start() {
        let ws = NSWorkspace.shared.notificationCenter
        observers.append(ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.onSleep?() })
        observers.append(ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.onWake?() })
        observers.append(ws.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.onLock?() })
        observers.append(ws.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.onUnlock?() })
        // Widely used but not formally documented: treated as a hint, the CGSession check below is authoritative.
        let dnc = DistributedNotificationCenter.default()
        observers.append(dnc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in self?.onLock?() })
        observers.append(dnc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in self?.onUnlock?() })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.onDisplaysChange?() })
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let s = NetworkState(interfaces: path.availableInterfaces.map(\.name),
                                 usesWiFi: path.usesInterfaceType(.wifi), usesEthernet: path.usesInterfaceType(.wiredEthernet),
                                 satisfied: path.status == .satisfied, vpnLikely: Self.vpnLikely())
            DispatchQueue.main.async {
                guard let self, s != self.network else { return }
                let initial = !self.hasPath
                self.hasPath = true
                self.network = s
                if !initial { self.onNetworkChange?(s) } // the first callback is the current state, not a change
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "app.ucfix.path"))
    }

    // MARK: Point-in-time reads

    static var screenLocked: Bool {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (d["CGSSessionScreenIsLocked"] as? Bool) == true || (d[kCGSessionOnConsoleKey as String] as? Bool) == false
    }

    static var secureInput: Bool { IsSecureEventInputEnabled() }

    static func interfaceUp(_ name: String) -> Bool? {
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0, let first = addrs else { return nil }
        defer { freeifaddrs(addrs) }
        var found: Bool?
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) where String(cString: p.pointee.ifa_name) == name {
            let flags = Int32(p.pointee.ifa_flags)
            found = (found ?? false) || (flags & IFF_UP != 0 && flags & IFF_RUNNING != 0)
        }
        return found
    }

    /// A utun/ipsec/ppp interface carrying an IPv4 address usually means a VPN is up.
    static func vpnLikely() -> Bool {
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0, let first = addrs else { return false }
        defer { freeifaddrs(addrs) }
        return sequence(first: first, next: { $0.pointee.ifa_next }).contains { p in
            let n = String(cString: p.pointee.ifa_name)
            return (n.hasPrefix("utun") || n.hasPrefix("ipsec") || n.hasPrefix("ppp"))
                && p.pointee.ifa_addr?.pointee.sa_family == sa_family_t(AF_INET)
        }
    }

    struct WiFi { var channel: Int?; var band: String?; var rssi: Int?; var noise: Int? }

    static func wifi() -> WiFi {
        guard let i = CWWiFiClient.shared().interface() else { return WiFi() }
        let ch = i.wlanChannel()
        let band: String?
        switch ch?.channelBand.rawValue {
        case 1?: band = "2.4 GHz"
        case 2?: band = "5 GHz"
        case 3?: band = "6 GHz"
        default: band = nil
        }
        let rssi = i.rssiValue(), noise = i.noiseMeasurement()
        return WiFi(channel: ch?.channelNumber, band: band, rssi: rssi == 0 ? nil : rssi, noise: noise == 0 ? nil : noise)
    }

    static var loadAverage1m: Double? {
        var l = [Double](repeating: 0, count: 3)
        return getloadavg(&l, 3) > 0 ? l[0] : nil
    }

    static var appMemoryMB: Double? {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : nil
    }

    /// This process's CPU % (of one core) since the previous call.
    func appCPUPercent() -> Double? {
        var u = rusage()
        guard getrusage(RUSAGE_SELF, &u) == 0 else { return nil }
        let cpu = Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
        let now = uptimeSeconds()
        defer { lastCPU = (now, cpu) }
        guard let last = lastCPU, now > last.wall else { return nil }
        return (cpu - last.cpu) / (now - last.wall) * 100
    }

    /// Whether Apple's UniversalControl agent process is running. It is a hint: the process may exist while the
    /// feature is idle, so Independent mode still asks the user to confirm Universal Control is off.
    static var universalControlRunning: Bool {
        var pids = [pid_t](repeating: 0, count: 4096)
        let n = proc_listallpids(&pids, Int32(MemoryLayout<pid_t>.size * pids.count))
        guard n > 0 else { return false }
        var name = [CChar](repeating: 0, count: 256)
        for pid in pids.prefix(Int(n)) where pid > 0 {
            if proc_name(pid, &name, UInt32(name.count)) > 0, String(cString: name) == "UniversalControl" { return true }
        }
        return false
    }

    static var conflictingApps: [String] {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        return Array(Set(DiagnosticAnalyzer.inputUtilities.filter { running.contains($0.key) }.map(\.value))).sorted()
    }

    static func displays() -> (rects: [WireRect], scales: [Double]) {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return ([], []) }
        var rects: [WireRect] = [], scales: [Double] = []
        for id in ids.prefix(Int(count)) where CGDisplayMirrorsDisplay(id) == kCGNullDirectDisplay {
            let b = CGDisplayBounds(id)
            rects.append(WireRect(x: b.minX, y: b.minY, width: b.width, height: b.height))
            let mode = CGDisplayCopyDisplayMode(id)
            scales.append(mode.map { Double($0.pixelWidth) / Double(max(1, $0.width)) } ?? 1)
        }
        return (rects, scales)
    }

    static var mouseScaling: Double? { UserDefaults.standard.object(forKey: "com.apple.mouse.scaling") as? Double }
    static var trackpadScaling: Double? { UserDefaults.standard.object(forKey: "com.apple.trackpad.scaling") as? Double }
    static var scrollNatural: Bool? { UserDefaults.standard.object(forKey: "com.apple.swipescrolldirection") as? Bool }

    static var osVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    static var architecture: String {
        #if arch(arm64)
        return "arm64"
        #else
        // A Rosetta-translated build would report x86_64 here; the shipped binary is universal so this is native.
        return "x86_64"
        #endif
    }
}
