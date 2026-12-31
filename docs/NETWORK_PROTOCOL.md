# UC Fix network protocol v1

Implementation: `Sources/UCFixCore/{Wire,Message,SecureSession}.swift`, `Sources/UCFix/Network/PeerManager.swift`.

## Transport

- TCP over Wi-Fi/Ethernet, Nagle disabled, keepalive 5 s, connection timeout 5 s, `includePeerToPeer = false`, service class interactive.
- Discovery: Bonjour `_ucfix._tcp`, TXT `id=<deviceID>`, on the local network and over AWDL (peer-to-peer Wi-Fi, 0.1.6+). Manual `host:port` also supported.
- Inbound connections from non-local addresses are refused (allowed: 10/8, 172.16/12, 192.168/16, 169.254/16, 100.64/10, loopback, IPv6 link-local and ULA, IPv4-mapped equivalents).
- Single link per peer: if two links to one peer establish, the one dialed by the lower device ID is kept. Auto-dial is done by the lower device ID.

## Framing

`u32 length (big-endian) || payload`. Max payload 1 MiB; larger → connection closed. Payload type byte:

| Type | Name | Body |
|---|---|---|
| 0x04 | COMMIT | SHA-256 of this side's HELLO (32 B), sent first |
| 0x01 | HELLO | JSON `{minVersion, maxVersion, name, identityKey (Ed25519 raw 32 B), ephemeralKey (X25519 raw 32 B), nonce (32 B), capabilities}` (< 8 KiB) |
| 0x02 | AUTH | Ed25519 signature (64 B) |
| 0x03 | RECORD | ChaCha20-Poly1305 ciphertext ‖ 16 B tag |

## Handshake

Both sides send COMMIT on connect and send HELLO only after the peer's COMMIT arrived; a HELLO must hash to the peer's COMMIT. This stops a man in the middle from picking its keys after seeing both HELLOs to make the 6-digit SAS collide (protocol v2; v1 peers are refused).

```
T      = SHA256("UCFix-handshake-v1" ‖ lp(initiatorHello) ‖ lp(responderHello))   lp = u32 length prefix
shared = X25519(ephemeral_self, ephemeral_peer)
k_c2s  = HKDF-SHA256(shared, salt=T, info="c2s", 32)
k_s2c  = HKDF-SHA256(shared, salt=T, info="s2c", 32)
SAS    = u32(HKDF(shared, salt=T, info="sas")[0..4]) mod 1 000 000   (6 digits)
AUTH   = Ed25519_sign(identity_self, T ‖ role)      role: 1 initiator, 2 responder
```

- Version: `v = min(maxVersions)`, must be ≥ both `minVersion`s, else `protocolMismatch`.
- Capabilities: intersection (`input`, `lang`, `clip`, `file`).
- A HELLO carrying our own identity key is rejected (reflection).
- Peer AUTH verified with the identity key from its HELLO. Then:
  - key trusted → **established**;
  - not trusted and pairing window open (user action, 120 s) → **pairing**: both UIs show the SAS; each user confirms; each side sends an encrypted `pairConfirm`; established only after *both* local and peer confirmation. Any other record during pairing closes the link;
  - otherwise → `untrustedPeer`, closed.
- A man-in-the-middle must run two separate key agreements, so the SAS shown on the two Macs differs (unit test `manInTheMiddleSeesDifferentPairingCodes`).

## Records

Nonce = `0x00000000 ‖ u64 counter (BE)`, separate counter per direction starting at 0. The receiver only tries the expected counter, so a replayed, reordered, dropped or forged record fails authentication and closes the session. Fresh ephemeral keys per connection prevent cross-session replay.

## Messages (record plaintext)

`u8 type` then fields (big-endian; floats are IEEE-754 binary32 and must be finite). Trailing bytes are an error.

| Type | Message | Fields | Priority |
|---|---|---|---|
| 1 | key | u16 code, bool down, u64 flags, bool repeat | input |
| 2 | flagsChanged | u16 code, u64 flags | input |
| 3 | systemKey | i32 data1, u64 flags (NX_SYSDEFINED subtype 8) | input |
| 4 | pointer | f32 x, f32 y (receiver's global coords), f32 dx, f32 dy | input (mergeable) |
| 5 | button | u8 index (<32), bool down, u8 clicks (≤8), f32 x, f32 y | input |
| 6 | scroll | f32 dx, f32 dy, bool continuous, u8 phase, u8 momentum | input |
| 7 | controlBegin | f32 x, f32 y | input |
| 8 | controlEnd | — | input |
| 9 | releaseAll | — | input |
| 20/21 | ping / pong | u32 id, u64 sender nanos | control |
| 22 | deviceInfo | bytes JSON (≤64 KiB) | control |
| 23 | setInputSource | u32 seq, str language, str sourceID | control |
| 24 | inputSourceState | u32 seq, str language, str sourceID, bool applied | control |
| 25 | pairConfirm | — | control |
| 40 | clipboard | u8 n (≤8), n × (str type, bytes data), total ≤ 900 KiB | bulk |
| 41 | fileOffer | bytes JSON {id, name, size, sha256} | bulk |
| 42 | fileResponse | u64 id, bool accept | control |
| 43 | fileChunk | u64 id, u64 offset, bytes (≤64 KiB) | bulk |
| 44 | fileCancel | u64 id | control |

## Reliability and latency classes

| Class | Delivery | Notes |
|---|---|---|
| Keys, buttons, scroll, control begin/end | ordered, never dropped | Pending pointer move is flushed before each, so order is preserved |
| Pointer moves | latest-wins merge under backpressure (≤ 2 in flight), deltas summed | No stale-position backlog; total movement preserved (verified: 300 moves → 3 frames, Σdx = 300) |
| Control (ping, input source) | ordered, ahead of bulk | Input sources use explicit targets + per-origin sequence numbers (stale/duplicate ignored) |
| Bulk (clipboard, file chunks) | ordered, one frame in the socket at a time | Cannot fill the kernel buffer in front of keystrokes |

Queue limit 4096 frames per priority (backpressure: overflow is counted and dropped — only reachable if the socket is stuck, and the heartbeat timeout closes such links).

## Liveness

Ping every 1 s (configurable). No bytes for 4 s → link closed, held input released, reconnect with exponential backoff (0.5 s × 2ⁿ, cap 30 s, full jitter 0.5–1.0, 12 attempts, then manual). Wake, unlock and network changes reset backoff and reconnect immediately. RTT = ping→pong on this link; jitter = RFC 3550-style smoothed |ΔRTT|; "heartbeat loss" = unanswered pings (TCP itself does not lose data — this measures stalls).
