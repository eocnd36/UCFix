import CryptoKit
import Foundation

public enum SessionError: Error, Equatable {
    case protocolMismatch
    case badHandshake(String)
    case untrustedPeer
    case authenticationFailed
    case replayOrReorder
    case notEstablished
    case pairingRejected
}

/// Long-term device identity (Ed25519). The private key lives in the Keychain (app layer).
public struct DeviceIdentity {
    public let signingKey: Curve25519.Signing.PrivateKey
    public init(signingKey: Curve25519.Signing.PrivateKey = .init()) { self.signingKey = signingKey }
    public var publicKey: Data { signingKey.publicKey.rawRepresentation }
    public var deviceID: String { Self.deviceID(for: publicKey) }
    public static func deviceID(for publicKey: Data) -> String {
        SHA256.hash(data: publicKey).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

struct Hello: Codable {
    var minVersion: Int
    var maxVersion: Int
    var name: String
    var identityKey: Data
    var ephemeralKey: Data
    var nonce: Data
    var capabilities: [String]
}

public struct PeerIdentity: Equatable, Sendable {
    public var deviceID: String
    public var name: String
    public var publicKey: Data
    public var protocolVersion: Int
    public var capabilities: [String]
}

/// Transport-agnostic secure session. Not thread-safe: confine to one queue.
///
/// Handshake (both sides send immediately, symmetric):
///   0. COMMIT = SHA256(HELLO); HELLO is sent only after the peer's COMMIT arrived and must match it, so a
///      man in the middle can't pick its keys after seeing both HELLOs to make the 6-digit SAS collide.
///   1. HELLO  = {versions, identity Ed25519 pub, ephemeral X25519 pub, 32-byte nonce}
///   2. AUTH   = Ed25519 signature over SHA256(transcript) || role
///   keys      = HKDF-SHA256(X25519 shared, salt: transcript, info: "c2s"/"s2c"/"sas")
/// Unknown peers are only accepted while pairing is allowed AND both users confirm the same 6-digit SAS.
/// Records: ChaCha20-Poly1305, nonce = per-direction counter; any gap or repeat kills the session.
public final class SecureSession {
    public static let protocolVersion = 2
    public static let minSupportedVersion = 2 // v1 had no commitment

    public enum Role: UInt8 { case initiator = 1, responder = 2 }

    public enum Event: Equatable {
        case send(Data)
        case pairingRequested(code: String, peer: PeerIdentity)
        case established(PeerIdentity, newlyPaired: Bool)
        case message(Message)
    }

    private enum State { case awaitingCommit, awaitingHello, awaitingAuth, pairing, established, failed }

    private let role: Role
    private let identity: DeviceIdentity
    private let name: String
    private let capabilities: [String]
    private let isTrusted: (Data) -> Bool
    private let allowPairing: Bool
    private let ephemeral = Curve25519.KeyAgreement.PrivateKey()
    private var decoder = FrameDecoder()
    private var state = State.awaitingCommit
    private var localHello = Data()
    private var peerCommit = Data()
    private var peerHello: Hello?
    private var transcript = Data()
    private var sendKey: SymmetricKey?
    private var recvKey: SymmetricKey?
    private var sendCounter: UInt64 = 0
    private var recvCounter: UInt64 = 0
    private var localConfirmed = false
    private var peerConfirmed = false
    public private(set) var peer: PeerIdentity?
    public private(set) var pairingCode: String?

    public init(role: Role, identity: DeviceIdentity, name: String, capabilities: [String],
                allowPairing: Bool, isTrusted: @escaping (Data) -> Bool) {
        self.role = role; self.identity = identity; self.name = name
        self.capabilities = capabilities; self.allowPairing = allowPairing; self.isTrusted = isTrusted
    }

    public var isEstablished: Bool { state == .established }

    /// Frames to send right after the transport connects.
    public func start() -> [Data] {
        let hello = Hello(minVersion: Self.minSupportedVersion, maxVersion: Self.protocolVersion,
                          name: String(name.prefix(64)), identityKey: identity.publicKey,
                          ephemeralKey: ephemeral.publicKey.rawRepresentation,
                          nonce: Data(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }),
                          capabilities: capabilities)
        localHello = (try? JSONEncoder().encode(hello)) ?? Data()
        return [FrameDecoder.frame(Data([0x04]) + Data(SHA256.hash(data: localHello)))]
    }

    public func receive(_ bytes: Data) throws -> [Event] {
        guard state != .failed else { throw SessionError.notEstablished }
        do {
            var events: [Event] = []
            for frame in try decoder.append(bytes) { events += try handle(frame) }
            return events
        } catch {
            state = .failed
            throw error
        }
    }

    /// Local user confirmed the SAS matches the other Mac.
    public func confirmPairing() throws -> [Event] {
        guard state == .pairing, !localConfirmed else { throw SessionError.notEstablished }
        localConfirmed = true
        var events = [Event.send(try sealRecord(.pairConfirm))]
        if peerConfirmed { events.append(finishPairing()) }
        return events
    }

    public func seal(_ m: Message) throws -> Data {
        guard state == .established else { throw SessionError.notEstablished }
        return try sealRecord(m)
    }

    // MARK: - Internals

    private func handle(_ frame: Data) throws -> [Event] {
        guard let type = frame.first else { throw SessionError.badHandshake("empty") }
        let body = frame.dropFirst()
        switch (type, state) {
        case (0x04, .awaitingCommit):
            guard body.count == 32 else { throw SessionError.badHandshake("commit") }
            peerCommit = Data(body)
            guard peerCommit != Data(SHA256.hash(data: localHello)) else { throw SessionError.badHandshake("self connection") }
            state = .awaitingHello
            return [.send(FrameDecoder.frame(Data([0x01]) + localHello))]
        case (0x01, .awaitingHello):
            return try handleHello(Data(body))
        case (0x02, .awaitingAuth):
            return try handleAuth(Data(body))
        case (0x03, .pairing), (0x03, .established):
            let m = try openRecord(Data(body))
            if state == .pairing {
                guard m == .pairConfirm else { throw SessionError.badHandshake("message before pairing") }
                peerConfirmed = true
                return localConfirmed ? [finishPairing()] : []
            }
            return [.message(m)]
        default:
            throw SessionError.badHandshake("unexpected frame \(type)")
        }
    }

    private func handleHello(_ body: Data) throws -> [Event] {
        guard body.count < 8 << 10, let hello = try? JSONDecoder().decode(Hello.self, from: body) else {
            throw SessionError.badHandshake("hello")
        }
        guard Data(SHA256.hash(data: body)) == peerCommit else { throw SessionError.badHandshake("hello does not match commit") }
        let version = min(hello.maxVersion, Self.protocolVersion)
        guard version >= max(hello.minVersion, Self.minSupportedVersion) else { throw SessionError.protocolMismatch }
        guard hello.identityKey != identity.publicKey else { throw SessionError.badHandshake("self connection") }
        let peerSigning = try Curve25519.Signing.PublicKey(rawRepresentation: hello.identityKey)
        let peerEph = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: hello.ephemeralKey)
        peerHello = hello
        let (first, second) = role == .initiator ? (localHello, body) : (body, localHello)
        var t = Data("UCFix-handshake-v2".utf8)
        for part in [first, second] { var w = WireWriter(); w.bytes(part); t += w.data }
        transcript = Data(SHA256.hash(data: t))
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: peerEph)
        func key(_ info: String) -> SymmetricKey {
            shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: transcript, sharedInfo: Data(info.utf8), outputByteCount: 32)
        }
        sendKey = key(role == .initiator ? "c2s" : "s2c")
        recvKey = key(role == .initiator ? "s2c" : "c2s")
        let sas = key("sas").withUnsafeBytes { Data($0) }.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        pairingCode = String(format: "%06u", sas % 1_000_000)
        peer = PeerIdentity(deviceID: DeviceIdentity.deviceID(for: hello.identityKey), name: String(hello.name.prefix(64)),
                            publicKey: hello.identityKey, protocolVersion: version,
                            capabilities: Array(Set(hello.capabilities).intersection(capabilities)).sorted())
        _ = peerSigning
        state = .awaitingAuth
        let sig = try identity.signingKey.signature(for: transcript + [role.rawValue])
        return [.send(FrameDecoder.frame(Data([0x02]) + sig))]
    }

    private func handleAuth(_ sig: Data) throws -> [Event] {
        guard let hello = peerHello, let peer else { throw SessionError.badHandshake("auth") }
        let peerRole: UInt8 = role == .initiator ? Role.responder.rawValue : Role.initiator.rawValue
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: hello.identityKey)
        guard key.isValidSignature(sig, for: transcript + [peerRole]) else { throw SessionError.authenticationFailed }
        if isTrusted(hello.identityKey) {
            state = .established
            return [.established(peer, newlyPaired: false)]
        }
        guard allowPairing else { throw SessionError.untrustedPeer }
        state = .pairing
        return [.pairingRequested(code: pairingCode ?? "", peer: peer)]
    }

    private func finishPairing() -> Event {
        state = .established
        return .established(peer!, newlyPaired: true)
    }

    private func nonce(_ counter: UInt64) throws -> ChaChaPoly.Nonce {
        var n = Data(count: 4)
        withUnsafeBytes(of: counter.bigEndian) { n.append(contentsOf: $0) }
        return try ChaChaPoly.Nonce(data: n)
    }

    private func sealRecord(_ m: Message) throws -> Data {
        guard let sendKey else { throw SessionError.notEstablished }
        let box = try ChaChaPoly.seal(MessageCodec.encode(m), using: sendKey, nonce: nonce(sendCounter))
        sendCounter += 1
        return FrameDecoder.frame(Data([0x03]) + box.ciphertext + box.tag)
    }

    private func openRecord(_ body: Data) throws -> Message {
        guard let recvKey, body.count >= 16 else { throw SessionError.authenticationFailed }
        let box = try ChaChaPoly.SealedBox(nonce: nonce(recvCounter), ciphertext: body.dropLast(16), tag: body.suffix(16))
        // A replayed/reordered/dropped record fails here because the nonce no longer matches.
        guard let plain = try? ChaChaPoly.open(box, using: recvKey) else { throw SessionError.replayOrReorder }
        recvCounter += 1
        return try MessageCodec.decode(plain)
    }
}
