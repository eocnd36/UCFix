import Foundation

public enum Certainty: String, Codable, Sendable {
    case confirmed    // directly measured / read from the OS
    case likely       // correlated with a measurement, cause not proven
    case needsCheck   // can't be measured from here; user should verify
}

public enum Severity: String, Codable, Comparable, Sendable {
    case info, warning, problem
    public static func < (a: Self, b: Self) -> Bool { [.info, .warning, .problem].firstIndex(of: a)! < [.info, .warning, .problem].firstIndex(of: b)! }
}

/// `code` is stable (UCF-xxx) and doubles as the localization key prefix in the app.
public struct Finding: Codable, Equatable, Sendable, Identifiable {
    public var code: String
    public var certainty: Certainty
    public var severity: Severity
    public var values: [String: String]
    public var id: String { code }
    public init(_ code: String, _ certainty: Certainty, _ severity: Severity, _ values: [String: String] = [:]) {
        self.code = code; self.certainty = certainty; self.severity = severity; self.values = values
    }
}

/// Everything the analyzer looks at. Optional = not measurable on this Mac / not measured yet.
public struct DiagnosticSnapshot: Codable, Equatable, Sendable {
    public var osVersion: String
    public var architecture: String
    public var accessibilityGranted: Bool
    public var inputMonitoringGranted: Bool
    public var eventTapActive: Bool
    public var eventTapTimeouts: Int
    public var secureInputActive: Bool
    public var screenLocked: Bool
    public var universalControlProcessRunning: Bool
    public var awdlInterfaceUp: Bool?
    public var wifiChannel: Int?
    public var wifiBand: String?
    public var networkInterfaces: [String]
    public var vpnLikelyActive: Bool
    public var loadAverage1m: Double?
    public var cpuCount: Int
    public var appCPUPercent: Double?
    public var appMemoryMB: Double?
    public var tapProcessingP99Micros: Double?
    public var stuttersLast10Min: Int
    public var stuttersCoincidingWithAWDL: Int
    public var stuttersCoincidingWithLoad: Int
    public var mouseMovesObserved: Int
    public var conflictingApps: [String]
    public var peersConnected: Int
    public var peerRttP95Ms: Double?
    public var peerJitterMs: Double?
    public var peerHeartbeatLoss: Double?
    public var inputSourceSwitchFailures: Int
    public var capsLockSystemSwitchEnabled: Bool?
    public var compatibilityIssues: [String]
    public var mode: String

    public init(osVersion: String = "", architecture: String = "", accessibilityGranted: Bool = false,
                inputMonitoringGranted: Bool = false, eventTapActive: Bool = false, eventTapTimeouts: Int = 0,
                secureInputActive: Bool = false, screenLocked: Bool = false, universalControlProcessRunning: Bool = false,
                awdlInterfaceUp: Bool? = nil, wifiChannel: Int? = nil, wifiBand: String? = nil, networkInterfaces: [String] = [],
                vpnLikelyActive: Bool = false, loadAverage1m: Double? = nil, cpuCount: Int = 1, appCPUPercent: Double? = nil,
                appMemoryMB: Double? = nil, tapProcessingP99Micros: Double? = nil, stuttersLast10Min: Int = 0,
                stuttersCoincidingWithAWDL: Int = 0, stuttersCoincidingWithLoad: Int = 0, mouseMovesObserved: Int = 0,
                conflictingApps: [String] = [], peersConnected: Int = 0, peerRttP95Ms: Double? = nil, peerJitterMs: Double? = nil,
                peerHeartbeatLoss: Double? = nil, inputSourceSwitchFailures: Int = 0, capsLockSystemSwitchEnabled: Bool? = nil,
                compatibilityIssues: [String] = [], mode: String = "native") {
        self.osVersion = osVersion; self.architecture = architecture; self.accessibilityGranted = accessibilityGranted
        self.inputMonitoringGranted = inputMonitoringGranted; self.eventTapActive = eventTapActive
        self.eventTapTimeouts = eventTapTimeouts; self.secureInputActive = secureInputActive; self.screenLocked = screenLocked
        self.universalControlProcessRunning = universalControlProcessRunning; self.awdlInterfaceUp = awdlInterfaceUp
        self.wifiChannel = wifiChannel; self.wifiBand = wifiBand; self.networkInterfaces = networkInterfaces
        self.vpnLikelyActive = vpnLikelyActive; self.loadAverage1m = loadAverage1m; self.cpuCount = cpuCount
        self.appCPUPercent = appCPUPercent; self.appMemoryMB = appMemoryMB; self.tapProcessingP99Micros = tapProcessingP99Micros
        self.stuttersLast10Min = stuttersLast10Min; self.stuttersCoincidingWithAWDL = stuttersCoincidingWithAWDL
        self.stuttersCoincidingWithLoad = stuttersCoincidingWithLoad; self.mouseMovesObserved = mouseMovesObserved
        self.conflictingApps = conflictingApps; self.peersConnected = peersConnected; self.peerRttP95Ms = peerRttP95Ms
        self.peerJitterMs = peerJitterMs; self.peerHeartbeatLoss = peerHeartbeatLoss
        self.inputSourceSwitchFailures = inputSourceSwitchFailures; self.capsLockSystemSwitchEnabled = capsLockSystemSwitchEnabled
        self.compatibilityIssues = compatibilityIssues; self.mode = mode
    }
}

public enum DiagnosticAnalyzer {
    /// Known utilities that also hook keyboard/mouse/scroll. Bundle IDs only — presence is a fact, conflict is not.
    public static let inputUtilities: [String: String] = [
        "org.pqrs.Karabiner-Elements.Settings": "Karabiner-Elements",
        "org.pqrs.Karabiner-Menu": "Karabiner-Elements",
        "com.hegenberg.BetterTouchTool": "BetterTouchTool",
        "com.logi.optionsplus": "Logi Options+",
        "com.logitech.manager.daemon": "Logitech Options",
        "com.lujjjh.LinearMouse": "LinearMouse",
        "com.caldis.Mos": "Mos",
        "com.knollsoft.Rectangle": "Rectangle",
        "com.steelseries.gg": "SteelSeries GG",
        "com.razer.Synapse": "Razer Synapse",
        "io.github.gureum": "Gureum (구름 입력기)",
        "io.yoonsungji.UniInputFix": "Universal Control Helper",
        "com.GST.focd": "FOCD",
        "org.deskflow.deskflow": "Deskflow",
        "com.symless.synergy": "Synergy",
        "com.jh.AWDLControl": "AWDL Control",
    ]

    public static func analyze(_ s: DiagnosticSnapshot) -> [Finding] {
        var f: [Finding] = []
        if !s.accessibilityGranted { f.append(Finding("UCF-101", .confirmed, .problem)) }
        if !s.inputMonitoringGranted { f.append(Finding("UCF-102", .confirmed, .warning)) }
        if s.accessibilityGranted && !s.eventTapActive && s.mode != "native" { f.append(Finding("UCF-103", .confirmed, .problem)) }
        if s.eventTapTimeouts > 0 { f.append(Finding("UCF-104", .confirmed, .warning, ["count": "\(s.eventTapTimeouts)"])) }
        if s.secureInputActive { f.append(Finding("UCF-105", .confirmed, .info)) }
        if s.mode == "independent" && s.universalControlProcessRunning {
            f.append(Finding("UCF-201", .needsCheck, .warning))
        }
        if s.mode != "independent" && !s.universalControlProcessRunning { f.append(Finding("UCF-202", .confirmed, .info)) }
        if s.capsLockSystemSwitchEnabled == true && s.mode != "native" { f.append(Finding("UCF-301", .confirmed, .warning)) }
        if s.inputSourceSwitchFailures > 0 { f.append(Finding("UCF-302", .confirmed, .warning, ["count": "\(s.inputSourceSwitchFailures)"])) }
        if s.stuttersLast10Min > 0 {
            f.append(Finding("UCF-401", .confirmed, s.stuttersLast10Min >= 5 ? .problem : .warning, ["count": "\(s.stuttersLast10Min)"]))
            if s.stuttersCoincidingWithAWDL * 2 >= s.stuttersLast10Min && s.awdlInterfaceUp == true {
                f.append(Finding("UCF-402", .likely, .warning, ["count": "\(s.stuttersCoincidingWithAWDL)"]))
            }
            if s.stuttersCoincidingWithLoad * 2 >= s.stuttersLast10Min {
                f.append(Finding("UCF-403", .likely, .warning, ["count": "\(s.stuttersCoincidingWithLoad)"]))
            }
        } else if s.mouseMovesObserved < 200 {
            f.append(Finding("UCF-404", .needsCheck, .info))
        }
        if let ch = s.wifiChannel, (1...14).contains(ch) { f.append(Finding("UCF-501", .confirmed, .info, ["channel": "\(ch)"])) }
        if let ch = s.wifiChannel, [52, 56, 60, 64, 100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140, 144].contains(ch) {
            f.append(Finding("UCF-502", .confirmed, .info, ["channel": "\(ch)"]))
        }
        if s.awdlInterfaceUp == true { f.append(Finding("UCF-503", .confirmed, .info)) }
        if s.vpnLikelyActive { f.append(Finding("UCF-504", .likely, .warning)) }
        if let load = s.loadAverage1m, load > Double(s.cpuCount) * 1.5 {
            f.append(Finding("UCF-601", .confirmed, .warning, ["load": String(format: "%.1f", load)]))
        }
        if let p99 = s.tapProcessingP99Micros, p99 > 1000 {
            f.append(Finding("UCF-602", .confirmed, .warning, ["p99": String(format: "%.0f", p99)]))
        }
        for app in s.conflictingApps { f.append(Finding("UCF-701", .needsCheck, .info, ["app": app])) }
        if let rtt = s.peerRttP95Ms, rtt > 30 { f.append(Finding("UCF-801", .confirmed, .warning, ["p95": String(format: "%.1f", rtt)])) }
        if let j = s.peerJitterMs, j > 10 { f.append(Finding("UCF-802", .confirmed, .warning, ["jitter": String(format: "%.1f", j)])) }
        if let loss = s.peerHeartbeatLoss, loss > 0.02 {
            f.append(Finding("UCF-803", .confirmed, .warning, ["loss": String(format: "%.1f", loss * 100)]))
        }
        for issue in s.compatibilityIssues { f.append(Finding("UCF-901", .confirmed, .warning, ["issue": issue])) }
        return f.sorted { ($0.severity, $1.code) > ($1.severity, $0.code) }
    }
}

/// Redacts anything personal before a report leaves the Mac.
public enum Redactor {
    public static func redact(_ text: String, homeDirectory: String = NSHomeDirectory(), names: [String] = []) -> String {
        var out = text.replacingOccurrences(of: homeDirectory, with: "~")
        out = out.replacingOccurrences(of: #"/Users/[^/\s"]+"#, with: "/Users/<user>", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\b(?:\d{1,3}\.){3}\d{1,3}\b"#, with: "<ipv4>", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\b(?:[0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}\b"#, with: "<mac>", options: .regularExpression)
        // IPv6: full form (7 colons) or any "::" shorthand. Times like 12:30:45 are left alone.
        out = out.replacingOccurrences(of: #"\b(?:[0-9a-fA-F]{1,4}:){7}[0-9a-fA-F]{1,4}\b"#, with: "<ipv6>", options: .regularExpression)
        out = out.replacingOccurrences(of: #"[0-9a-fA-F:]*::[0-9a-fA-F:]*(?:%[A-Za-z0-9]+)?"#, with: "<ipv6>", options: .regularExpression)
        out = out.replacingOccurrences(of: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, with: "<email>", options: .regularExpression)
        for n in names where n.count >= 2 { out = out.replacingOccurrences(of: n, with: "<device>") }
        return out
    }
}
