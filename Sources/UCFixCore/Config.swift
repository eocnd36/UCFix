import Foundation

public enum OperatingMode: String, Codable, CaseIterable, Sendable {
    /// Apple Universal Control untouched; UC Fix only diagnoses.
    case native
    /// Universal Control + corrections that work through public APIs (Caps Lock, input source sync, scroll).
    case enhanced
    /// UC Fix's own encrypted keyboard/mouse sharing. Requires Universal Control to be turned off by the user.
    case independent
}

public enum InputSourceSyncPolicy: String, Codable, CaseIterable, Sendable {
    /// Each Mac keeps its own input source.
    case independent
    /// Caps Lock and menu changes are applied on every paired Mac (explicit target, no toggles).
    case synchronized
}

public struct TrustedPeer: Codable, Equatable, Sendable {
    public var deviceID: String
    public var name: String
    public var publicKey: Data
    public var pairedAt: Date
    /// Last known address for manual connection ("host:port"), if the user entered one.
    public var manualAddress: String?
    public init(deviceID: String, name: String, publicKey: Data, pairedAt: Date, manualAddress: String? = nil) {
        self.deviceID = deviceID; self.name = name; self.publicKey = publicKey
        self.pairedAt = pairedAt; self.manualAddress = manualAddress
    }
}

public struct AppConfig: Codable, Equatable, Sendable {
    public static let currentSchema = 2

    public var schemaVersion = AppConfig.currentSchema
    public var mode: OperatingMode = .native
    public var paused = false
    // Keyboard / language
    public var capsLockPolicy: CapsLockPolicy = .system
    public var capsLockHoldThreshold: Double = 0.35
    public var capsLockOptimistic = true
    public var inputSourceSync: InputSourceSyncPolicy = .synchronized
    public var language = LanguagePreferences()
    public var releaseStuckModifiersOnWake = true
    // Pointer / scroll
    public var scroll = ScrollProfile()
    public var pointerProfiles: [String: PointerProfile] = [:]
    public var edgeResistance: Double = 0
    public var screenWorld = ScreenWorld(devices: [])
    // Network / recovery
    public var autoReconnect = true
    public var listenPort: UInt16 = 0 // 0 = system-assigned, advertised via Bonjour
    public var heartbeatInterval: Double = 1.0
    public var peerTimeout: Double = 4.0
    // Clipboard / files (off until the user opts in)
    public var clipboardSync = false
    public var fileTransfer = false
    // Independent mode safety gate
    public var userConfirmedUniversalControlOff = false
    // General
    public var launchAtLogin = false
    public var stutterDiagnostics = true
    /// Daily check of the signed release feed. Replaces the never-exposed `updateChecks` (saved as false everywhere).
    public var autoUpdateCheck = true

    public init() {}

    /// Decodes any older schema, filling new fields with safe defaults.
    public static func load(from data: Data) throws -> AppConfig {
        var obj = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let version = obj["schemaVersion"] as? Int ?? 1
        if version > currentSchema { throw ConfigError.newerSchema(version) }
        if version < 2 {
            // v1 stored a boolean "capsLockSwitch"; v2 has a policy enum.
            if let on = obj.removeValue(forKey: "capsLockSwitch") as? Bool {
                obj["capsLockPolicy"] = on ? CapsLockPolicy.tapSwitchHoldCaps.rawValue : CapsLockPolicy.system.rawValue
            }
            obj["schemaVersion"] = 2
        }
        // Decode field by field so one unknown/invalid value doesn't wipe the rest.
        let defaults = try JSONSerialization.jsonObject(with: JSONEncoder().encode(AppConfig())) as! [String: Any]
        var merged = defaults
        for (k, v) in obj where defaults[k] != nil {
            var probe = defaults
            probe[k] = v
            if let d = try? JSONSerialization.data(withJSONObject: probe), (try? JSONDecoder().decode(AppConfig.self, from: d)) != nil {
                merged[k] = v
            }
        }
        return try JSONDecoder().decode(AppConfig.self, from: JSONSerialization.data(withJSONObject: merged))
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(self)
    }
}

public enum ConfigError: Error, Equatable { case newerSchema(Int) }

// MARK: - Compatibility

public struct OSVersion: Comparable, Codable, Sendable, CustomStringConvertible {
    public var major: Int, minor: Int, patch: Int
    public init(_ major: Int, _ minor: Int = 0, _ patch: Int = 0) { self.major = major; self.minor = minor; self.patch = patch }
    public init?(_ s: String) {
        let p = s.split(separator: ".").map { Int($0) }
        guard let a = p.first ?? nil else { return nil }
        self.init(a, p.count > 1 ? p[1] ?? 0 : 0, p.count > 2 ? p[2] ?? 0 : 0)
    }
    public static func < (a: Self, b: Self) -> Bool { (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch) }
    public var description: String { "\(major).\(minor).\(patch)" }

    public var marketingName: String {
        switch major {
        case 12: return "Monterey"
        case 13: return "Ventura"
        case 14: return "Sonoma"
        case 15: return "Sequoia"
        case 26: return "Tahoe"
        default: return "macOS \(major)"
        }
    }
}

public enum Feature: String, CaseIterable, Sendable {
    case universalControl        // Apple: macOS 12.4+
    case smAppServiceLoginItem   // ServiceManagement SMAppService: 13.0+
    case inputMonitoringAPI      // IOHIDCheckAccess / IOHIDRequestAccess: 10.15+
    case localNetworkPrompt      // Local Network privacy prompt for Bonjour/LAN: 15.0+
    case wifiChannelReadable     // CoreWLAN channel; may need Location Services on 14+
}

public enum Compatibility {
    public static let minimumOS = OSVersion(12, 4)

    public static func supports(_ f: Feature, on v: OSVersion) -> Bool {
        switch f {
        case .universalControl: return v >= OSVersion(12, 4)
        case .smAppServiceLoginItem: return v >= OSVersion(13)
        case .inputMonitoringAPI: return v >= OSVersion(10, 15)
        case .localNetworkPrompt: return v >= OSVersion(15)
        case .wifiChannelReadable: return true
        }
    }

    public enum Issue: Equatable, Sendable {
        case belowMinimum(OSVersion)
        case protocolMissing(String)
        case largeOSGap(OSVersion, OSVersion)
        case pointerSpeedMismatch(Double, Double)
        case scrollDirectionMismatch
    }

    /// Feature-based checks between two Macs (from exchanged DeviceInfo), not just version numbers.
    public static func check(local: DeviceInfo, remote: DeviceInfo) -> [Issue] {
        var out: [Issue] = []
        if let r = OSVersion(remote.osVersion), r < minimumOS { out.append(.belowMinimum(r)) }
        for cap in local.capabilities where !remote.capabilities.contains(cap) { out.append(.protocolMissing(cap)) }
        if let a = OSVersion(local.osVersion), let b = OSVersion(remote.osVersion), abs(a.major - b.major) >= 2,
           !(a.major >= 26 && b.major == 15) && !(b.major >= 26 && a.major == 15) {
            out.append(.largeOSGap(a, b))
        }
        if let a = local.mouseScaling, let b = remote.mouseScaling, abs(a - b) > 0.25 { out.append(.pointerSpeedMismatch(a, b)) }
        if let a = local.scrollNatural, let b = remote.scrollNatural, a != b { out.append(.scrollDirectionMismatch) }
        return out
    }
}
