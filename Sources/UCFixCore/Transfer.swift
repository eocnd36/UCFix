import CryptoKit
import Foundation

// MARK: - Clipboard

/// Loop/echo prevention: content we just applied from a peer is never sent back, and identical content is sent once.
public struct ClipboardSync: Sendable {
    public static let allowedTypes = ["public.utf8-plain-text", "public.rtf", "public.html", "public.png", "public.tiff"]
    private var lastHash: Data?
    public private(set) var skippedTooLarge = 0
    public init() {}

    public static func hash(_ p: ClipboardPayload) -> Data {
        var h = SHA256()
        for i in p.items { h.update(data: Data(i.type.utf8)); h.update(data: withUnsafeBytes(of: UInt64(i.data.count)) { Data($0) }); h.update(data: i.data) }
        return Data(h.finalize())
    }

    /// Filter to allowed types and decide whether a local change should be sent.
    public mutating func outgoing(_ p: ClipboardPayload) -> ClipboardPayload? {
        let filtered = ClipboardPayload(items: p.items.filter { Self.allowedTypes.contains($0.type) && !$0.data.isEmpty })
        guard !filtered.items.isEmpty else { return nil }
        guard filtered.byteCount <= MessageCodec.maxClipboardBytes else { skippedTooLarge += 1; return nil }
        let h = Self.hash(filtered)
        guard h != lastHash else { return nil }
        lastHash = h
        return filtered
    }

    /// Decide whether a received payload should be written to the local pasteboard.
    /// Returns what may be written to the pasteboard: a peer gets the same type allow-list as outgoing data.
    public mutating func incoming(_ p: ClipboardPayload) -> ClipboardPayload? {
        let filtered = ClipboardPayload(items: p.items.filter { Self.allowedTypes.contains($0.type) && !$0.data.isEmpty })
        guard !filtered.items.isEmpty else { return nil }
        let h = Self.hash(filtered)
        guard h != lastHash else { return nil }
        lastHash = h // so the pasteboard change we're about to cause isn't echoed back
        return filtered
    }
}

// MARK: - Files

public enum FileTransferError: Error, Equatable {
    case unexpectedOffset
    case tooLarge
    case integrityMismatch
    case invalidName
}

public enum FileNames {
    /// Strip path components and control characters; refuse empty/hidden-only names.
    public static func sanitize(_ name: String) throws -> String {
        let last = name.split(whereSeparator: { $0 == "/" || $0 == ":" || $0 == "\\" }).last.map(String.init) ?? ""
        let cleaned = String(last.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(200).map(Character.init))
            .trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty, cleaned != ".", cleaned != "..", !cleaned.allSatisfy({ $0 == "." }) else { throw FileTransferError.invalidName }
        return cleaned.hasPrefix(".") ? "_" + cleaned : cleaned
    }

    /// "a.txt" -> "a 2.txt" until `exists` says no.
    public static func unique(_ name: String, exists: (String) -> Bool) -> String {
        guard exists(name) else { return name }
        let ns = name as NSString
        let base = ns.deletingPathExtension, ext = ns.pathExtension
        for i in 2... {
            let candidate = ext.isEmpty ? "\(base) \(i)" : "\(base) \(i).\(ext)"
            if !exists(candidate) { return candidate }
        }
        return name
    }
}

/// Receives chunks strictly in order into a file handle and verifies size + SHA-256 at the end.
public final class FileAssembler {
    public let offer: FileOffer
    private let handle: FileHandle
    private var hasher = SHA256()
    public private(set) var received: UInt64 = 0

    public init(offer: FileOffer, writingTo handle: FileHandle) {
        self.offer = offer; self.handle = handle
    }

    public var progress: Double { offer.size == 0 ? 1 : Double(received) / Double(offer.size) }
    public var isComplete: Bool { received == offer.size }

    public func append(offset: UInt64, data: Data) throws {
        guard offset == received else { throw FileTransferError.unexpectedOffset }
        guard received + UInt64(data.count) <= offer.size else { throw FileTransferError.tooLarge }
        handle.write(data)
        hasher.update(data: data)
        received += UInt64(data.count)
    }

    /// Call when received == size. Throws if the digest doesn't match the offer.
    public func finish() throws {
        try? handle.close()
        guard isComplete, Data(hasher.finalize()) == offer.sha256 else { throw FileTransferError.integrityMismatch }
    }
}

public enum FileDigest {
    /// Streams the file so large files don't land in memory.
    public static func sha256(of url: URL) throws -> Data {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        while true {
            let d = h.readData(ofLength: 1 << 20)
            if d.isEmpty { break }
            hasher.update(data: d)
        }
        return Data(hasher.finalize())
    }
}

// MARK: - Update feed

/// `feed.json`, attached to every GitHub release. Only the signed fields are trusted; `url` just says where to fetch
/// bytes whose hash is signed, and `notes` is never shown.
public struct UpdateFeed: Codable, Equatable, Sendable {
    public var version: String
    public var url: URL
    public var sha256: String          // hex
    public var minimumOS: String
    public var signature: String       // base64 Ed25519 over `UpdateVerifier.signedMessage`
    public var notes: String?
    public init(version: String, url: URL, sha256: String, minimumOS: String, signature: String, notes: String? = nil) {
        self.version = version; self.url = url; self.sha256 = sha256; self.minimumOS = minimumOS; self.signature = signature; self.notes = notes
    }
}

public enum UpdateCheckResult: Equatable, Sendable {
    case available(UpdateFeed)
    case upToDate                          // same or older version (an older signed release is never offered)
    case requiresNewerOS(UpdateFeed)
    case invalid(String)                   // unreadable, unsigned, tampered or not https: ignored
}

public enum UpdateVerifier {
    /// What the release key signs: version, file hash and minimum macOS together, so none can be swapped.
    public static func signedMessage(version: String, sha256: String, minimumOS: String) -> Data {
        Data("UCFix-update-v1\nversion=\(version)\nsha256=\(sha256.lowercased())\nminimumOS=\(minimumOS)\n".utf8)
    }

    /// Strict "major.minor[.patch]" with numbers only (no suffixes that would compare loosely).
    public static func version(_ s: String) -> OSVersion? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.count <= 6 && $0.allSatisfy(\.isASCII) && Int($0) != nil }) else { return nil }
        return OSVersion(s)
    }

    public static func isNewer(_ remote: String, than local: String) -> Bool {
        guard let r = version(remote), let l = version(local) else { return false }
        return r > l
    }

    public static func hasValidSignature(_ feed: UpdateFeed, publicKey: Data) -> Bool {
        guard let sig = Data(base64Encoded: feed.signature),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else { return false }
        return key.isValidSignature(sig, for: signedMessage(version: feed.version, sha256: feed.sha256, minimumOS: feed.minimumOS))
    }

    public static func evaluate(feedData: Data, currentVersion: String, osVersion: OSVersion, publicKey: Data) -> UpdateCheckResult {
        guard feedData.count < 64 << 10, let feed = try? JSONDecoder().decode(UpdateFeed.self, from: feedData) else { return .invalid("unreadable") }
        guard hasValidSignature(feed, publicKey: publicKey) else { return .invalid("signature") }
        guard feed.url.scheme == "https", feed.sha256.count == 64, let minOS = version(feed.minimumOS),
              version(feed.version) != nil else { return .invalid("fields") }
        guard isNewer(feed.version, than: currentVersion) else { return .upToDate }
        return osVersion < minOS ? .requiresNewerOS(feed) : .available(feed)
    }

    /// The downloaded bytes must match the signed hash.
    public static func verify(fileDigest: Data, feed: UpdateFeed, publicKey: Data) -> Bool {
        fileDigest.map({ String(format: "%02x", $0) }).joined() == feed.sha256.lowercased() && hasValidSignature(feed, publicKey: publicKey)
    }
}
