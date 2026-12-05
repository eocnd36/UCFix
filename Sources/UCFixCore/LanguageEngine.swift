import Foundation

public struct InputSourceInfo: Equatable, Sendable {
    public var id: String
    public var name: String
    public var languages: [String]
    public init(id: String, name: String, languages: [String]) { self.id = id; self.name = name; self.languages = languages }
}

/// The OS input-source API (TIS in the app; a fake in tests).
public protocol InputSourceSystem: AnyObject {
    func currentSource() -> InputSourceInfo?
    func selectableSources() -> [InputSourceInfo]
    @discardableResult func select(id: String) -> Bool
}

public struct LanguagePreferences: Codable, Equatable, Sendable {
    /// nil = pick automatically.
    public var koreanSourceID: String?
    public var englishSourceID: String?
    public init(koreanSourceID: String? = nil, englishSourceID: String? = nil) {
        self.koreanSourceID = koreanSourceID; self.englishSourceID = englishSourceID
    }
}

public enum SwitchOutcome: Equatable, Sendable {
    case alreadyActive(String)
    case switched(String, attempts: Int)
    case failed(target: String, actual: String?)
    case noSource(LanguageClass)
}

/// Explicit-target input source switching. Never sends "toggle" across the wire: the sender resolves the
/// target language and every Mac selects exactly that, so duplicate deliveries are harmless.
public final class LanguageEngine {
    private let system: InputSourceSystem
    public var preferences: LanguagePreferences
    /// The language we switch *from* Korean/English when toggling (remembered for revert).
    public private(set) var lastToggleFrom: InputSourceInfo?
    private var lastSeqByOrigin: [String: UInt32] = [:]
    private var expectedEcho: (id: String, until: TimeInterval)?
    public private(set) var outgoingSeq: UInt32 = 0

    public init(system: InputSourceSystem, preferences: LanguagePreferences = .init()) {
        self.system = system; self.preferences = preferences
    }

    public static func classify(_ s: InputSourceInfo) -> LanguageClass {
        let id = s.id.lowercased()
        let langs = s.languages.map { $0.lowercased() }
        if id.contains("korean") || id.contains("hangul") || id.contains("gureum") || langs.first == "ko" { return .korean }
        if id.contains("japanese") || id.contains("kotoeri") || langs.first == "ja" { return .japanese }
        if id.contains("scim") || id.contains("tcim") || id.contains("pinyin") || langs.first?.hasPrefix("zh") == true { return .chinese }
        if id.hasPrefix("com.apple.keylayout.") && (langs.first == "en" || langs.isEmpty) { return .english }
        if langs.first == "en" { return .english }
        return .other
    }

    public func source(for language: LanguageClass) -> InputSourceInfo? {
        let all = system.selectableSources()
        let preferred = language == .korean ? preferences.koreanSourceID : language == .english ? preferences.englishSourceID : nil
        if let p = preferred, let s = all.first(where: { $0.id == p }) { return s }
        let matches = all.filter { Self.classify($0) == language }
        if language == .english {
            // ABC first, then U.S., then any other English layout.
            for id in ["com.apple.keylayout.ABC", "com.apple.keylayout.US"] {
                if let s = matches.first(where: { $0.id == id }) { return s }
            }
        }
        if language == .korean {
            // Prefer an input *mode* (e.g. 2SetKorean) over the bare method/layout entry.
            if let s = matches.first(where: { $0.id.hasPrefix("com.apple.inputmethod.Korean.") }) { return s }
        }
        return matches.first
    }

    public var currentLanguage: LanguageClass? { system.currentSource().map(Self.classify) }

    /// Korean <-> English toggle target, resolved locally.
    public func toggleTarget() -> InputSourceInfo? {
        guard let cur = system.currentSource() else { return source(for: .korean) }
        return source(for: Self.classify(cur) == .korean ? .english : .korean)
    }

    /// Select exactly `target`, verify, retry once.
    @discardableResult
    public func apply(_ target: InputSourceInfo, now: TimeInterval) -> SwitchOutcome {
        if system.currentSource()?.id == target.id { return .alreadyActive(target.id) }
        expectedEcho = (target.id, now + 1.0)
        for attempt in 1...2 {
            system.select(id: target.id)
            if system.currentSource()?.id == target.id { return .switched(target.id, attempts: attempt) }
        }
        return .failed(target: target.id, actual: system.currentSource()?.id)
    }

    /// Local toggle (Caps Lock). Returns the explicit target to broadcast with a fresh sequence number.
    public func toggle(now: TimeInterval) -> (outcome: SwitchOutcome, broadcast: Message?) {
        guard let target = toggleTarget() else { return (.noSource(.korean), nil) }
        lastToggleFrom = system.currentSource()
        let outcome = apply(target, now: now)
        return (outcome, broadcastMessage(for: target))
    }

    public func revert(now: TimeInterval) -> (outcome: SwitchOutcome, broadcast: Message?)? {
        guard let from = lastToggleFrom else { return nil }
        lastToggleFrom = nil
        return (apply(from, now: now), broadcastMessage(for: from))
    }

    public func broadcastMessage(for s: InputSourceInfo) -> Message {
        outgoingSeq &+= 1
        return .setInputSource(seq: outgoingSeq, language: Self.classify(s), sourceID: s.id)
    }

    /// Apply a peer's explicit request. Stale (out-of-order) requests are ignored.
    public func handleRemote(seq: UInt32, language: LanguageClass, sourceID: String, origin: String, now: TimeInterval) -> SwitchOutcome? {
        if let last = lastSeqByOrigin[origin], Int32(bitPattern: seq &- last) <= 0 { return nil }
        lastSeqByOrigin[origin] = seq
        // Same ID if this Mac has it, otherwise this Mac's own source for that language (e.g. 2-Set vs 3-Set).
        let target = system.selectableSources().first(where: { $0.id == sourceID }) ?? source(for: language)
        guard let target else { return .noSource(language) }
        return apply(target, now: now)
    }

    /// Called for every OS "selected input source changed" notification.
    /// Returns a message to broadcast only for changes the user made (not echoes of our own selects).
    public func sourceDidChange(now: TimeInterval) -> Message? {
        guard let cur = system.currentSource() else { return nil }
        if let e = expectedEcho, now <= e.until {
            if e.id == cur.id { expectedEcho = nil; return nil }
        }
        expectedEcho = nil
        return broadcastMessage(for: cur)
    }

    /// A new session from `origin` restarts its sequence numbers.
    public func resetOrigin(_ origin: String) { lastSeqByOrigin[origin] = nil }

    /// After (re)connecting: tell peers where we are so both sides converge.
    public func resyncMessage() -> Message? { system.currentSource().map(broadcastMessage(for:)) }
}
