import Foundation
import os
import Security
import UCFixCore

let log = Logger(subsystem: "app.ucfix", category: "core")

/// Localized string from the app bundle (ko.lproj / en.lproj). English text is the key.
func L(_ key: String) -> String { NSLocalizedString(key, bundle: .main, comment: "") }

/// Substitutes {name} placeholders after localization.
func L(_ key: String, _ values: [String: String]) -> String {
    values.reduce(L(key)) { $0.replacingOccurrences(of: "{\($1.key)}", with: $1.value) }
}

/// Minimal lock-protected box for state shared between the event-tap thread, the network queue and main.
final class Locked<T> {
    private var value: T
    private let lock = NSLock()
    init(_ value: T) { self.value = value }
    func read<R>(_ f: (T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return f(value) }
    @discardableResult func write<R>(_ f: (inout T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return f(&value) }
}

func uptimeNanos() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
func uptimeSeconds() -> TimeInterval { Double(uptimeNanos()) / 1e9 }

/// Distributed-notification observer that also fires while the app is in the background. AppKit suspends delivery once
/// the app has been active and loses focus (e.g. after closing Settings); block-based observers then hear nothing.
final class DistributedObserver: NSObject {
    private let handler: () -> Void

    /// Keep the returned object alive. The handler runs on main.
    init(_ name: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init()
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(fire), name: .init(name), object: nil,
                                                            suspensionBehavior: .deliverImmediately)
    }

    @objc private func fire() { handler() }

    deinit { DistributedNotificationCenter.default().removeObserver(self) }
}

/// In-app event history for the diagnostics page. Only event *kinds* — never key codes, text or clipboard content.
final class EventLog: ObservableObject {
    struct Entry: Identifiable, Codable {
        var id = UUID()
        var date: Date
        var category: String
        var message: String
    }
    static let shared = EventLog()
    static let capacity = 500
    @Published private(set) var entries: [Entry] = []

    func add(_ category: String, _ message: String) {
        log.notice("[\(category, privacy: .public)] \(message, privacy: .private)") // messages can hold device names
        let e = Entry(date: Date(), category: category, message: message)
        let apply = { [self] in
            entries.append(e)
            if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
        }
        Thread.isMainThread ? apply() : DispatchQueue.main.async(execute: apply)
    }
}

/// Keychain storage for the device identity and the list of trusted peers.
enum KeychainStore {
    static let service = "app.ucfix.UCFix"

    static func load(_ account: String) -> Data? { read(account).data }

    /// The status tells "not stored yet" (errSecItemNotFound) apart from "access denied/failed", which must never
    /// be treated as missing — that would replace the device key and break every pairing.
    /// May show the system Keychain prompt and block until it's answered: call off the main thread.
    static func read(_ account: String) -> (data: Data?, status: OSStatus) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        return (status == errSecSuccess ? out as? Data : nil, status)
    }

    @discardableResult
    static func save(_ data: Data, _ account: String) -> Bool {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = q
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }

    static func delete(_ account: String) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                       kSecAttrAccount as String: account] as CFDictionary)
    }
}

/// Config file in ~/Library/Application Support/UC Fix/config.json (no secrets: keys live in the Keychain).
enum ConfigStore {
    static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("UC Fix", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("config.json")
    }

    static func load() -> AppConfig {
        guard let d = try? Data(contentsOf: url) else { return AppConfig() }
        do { return try AppConfig.load(from: d) } catch {
            // Keep the unreadable file for the user instead of silently overwriting it.
            try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970))"))
            EventLog.shared.add("config", "Config could not be read; defaults restored (old file kept).")
            return AppConfig()
        }
    }

    static func save(_ c: AppConfig) {
        do { try c.encoded().write(to: url, options: .atomic) } catch {
            EventLog.shared.add("config", "Config save failed: \(error.localizedDescription)")
        }
    }
}
