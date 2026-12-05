// Signs an update for the in-app updater (Ed25519 over the file's SHA-256) and prints the feed JSON.
//   swift scripts/sign-update.swift keygen                     -> prints a new private key (keep secret) + public key
//   UCFIX_UPDATE_KEY=<base64 private> swift scripts/sign-update.swift "dist/UC Fix 0.2.0.dmg" 0.2.0 https://…/UC%20Fix%200.2.0.dmg
import CryptoKit
import Foundation

let a = CommandLine.arguments
if a.count > 1 && a[1] == "keygen" {
    let k = Curve25519.Signing.PrivateKey()
    print("private (UCFIX_UPDATE_KEY):", k.rawRepresentation.base64EncodedString())
    print("public  (UPDATE_PUBLIC_KEY):", k.publicKey.rawRepresentation.base64EncodedString())
    exit(0)
}
guard a.count == 4, let raw = ProcessInfo.processInfo.environment["UCFIX_UPDATE_KEY"].flatMap({ Data(base64Encoded: $0) }),
      let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
    FileHandle.standardError.write("usage: UCFIX_UPDATE_KEY=… sign-update.swift <file> <version> <url>\n".data(using: .utf8)!); exit(2)
}
let digest = Data(SHA256.hash(data: try Data(contentsOf: URL(fileURLWithPath: a[1]))))
let feed: [String: String] = ["version": a[2], "url": a[3], "sha256": digest.map { String(format: "%02x", $0) }.joined(),
                              "signature": try key.signature(for: digest).base64EncodedString(), "minimumOS": "12.4"]
print(String(data: try JSONSerialization.data(withJSONObject: feed, options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
