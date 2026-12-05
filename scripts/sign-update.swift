// Release signing for the in-app update check. The private key never enters the repository.
//   swift scripts/sign-update.swift keygen        -> writes ~/.ucfix/update-signing.key (0600), prints the public key
//   swift scripts/sign-update.swift <dmg> <version> <url> [minimumOS]   -> prints feed.json
// Signed message: UpdateVerifier.signedMessage (version + sha256 + minimumOS), so a release can't be relabelled.
import CryptoKit
import Foundation

let a = CommandLine.arguments
let keyPath = ProcessInfo.processInfo.environment["UCFIX_UPDATE_KEY_FILE"] ?? NSHomeDirectory() + "/.ucfix/update-signing.key"
func fail(_ s: String) -> Never { FileHandle.standardError.write((s + "\n").data(using: .utf8)!); exit(2) }

if a.count == 2 && a[1] == "keygen" {
    guard !FileManager.default.fileExists(atPath: keyPath) else { fail("\(keyPath) exists; refusing to overwrite the release key") }
    let k = Curve25519.Signing.PrivateKey()
    guard FileManager.default.createFile(atPath: keyPath, contents: Data(k.rawRepresentation.base64EncodedString().utf8),
                                         attributes: [.posixPermissions: 0o600]) else { fail("cannot write \(keyPath)") }
    print("public (UPDATE_PUBLIC_KEY):", k.publicKey.rawRepresentation.base64EncodedString())
    exit(0)
}
guard (4...5).contains(a.count) else { fail("usage: sign-update.swift <dmg> <version> <https url> [minimumOS=12.4]") }
guard let b64 = try? String(contentsOfFile: keyPath, encoding: .utf8), let raw = Data(base64Encoded: b64.trimmingCharacters(in: .whitespacesAndNewlines)),
      let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { fail("cannot read release key at \(keyPath)") }
guard a[3].hasPrefix("https://") else { fail("url must be https") }
let version = a[2], minimumOS = a.count == 5 ? a[4] : "12.4"
let hex = SHA256.hash(data: try Data(contentsOf: URL(fileURLWithPath: a[1]))).map { String(format: "%02x", $0) }.joined()
let message = Data("UCFix-update-v1\nversion=\(version)\nsha256=\(hex)\nminimumOS=\(minimumOS)\n".utf8)
let feed: [String: String] = ["version": version, "url": a[3], "sha256": hex, "minimumOS": minimumOS,
                              "signature": try key.signature(for: message).base64EncodedString()]
print(String(data: try JSONSerialization.data(withJSONObject: feed, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]), encoding: .utf8)!)
