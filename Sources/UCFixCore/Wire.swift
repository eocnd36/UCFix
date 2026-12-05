import Foundation

public enum WireError: Error, Equatable {
    case truncated
    case invalid(String)
    case tooLarge
}

/// Big-endian writer used for every frame on the wire.
public struct WireWriter {
    public private(set) var data = Data()
    public init(capacity: Int = 32) { data.reserveCapacity(capacity) }

    public mutating func u8(_ v: UInt8) { data.append(v) }
    public mutating func bool(_ v: Bool) { data.append(v ? 1 : 0) }
    public mutating func u16(_ v: UInt16) { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
    public mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
    public mutating func u64(_ v: UInt64) { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
    public mutating func i32(_ v: Int32) { u32(UInt32(bitPattern: v)) }
    public mutating func f32(_ v: Float) { u32(v.bitPattern) }
    public mutating func bytes(_ v: Data) { u32(UInt32(v.count)); data.append(v) }
    public mutating func string(_ v: String) { bytes(Data(v.utf8)) }
}

/// Bounds-checked reader. Every read throws instead of trapping: input comes from the network.
public struct WireReader {
    private let data: Data
    private var offset: Int
    public init(_ data: Data) { self.data = data; self.offset = data.startIndex }

    public var isAtEnd: Bool { offset == data.endIndex }

    private mutating func take(_ n: Int) throws -> Data {
        guard n >= 0, data.endIndex - offset >= n else { throw WireError.truncated }
        defer { offset += n }
        return data[offset..<offset + n]
    }

    private mutating func int<T: FixedWidthInteger>(_: T.Type) throws -> T {
        let d = try take(MemoryLayout<T>.size)
        return d.reduce(T(0)) { ($0 << 8) | T($1) }
    }

    public mutating func u8() throws -> UInt8 { try int(UInt8.self) }
    public mutating func bool() throws -> Bool {
        switch try u8() { case 0: return false; case 1: return true; default: throw WireError.invalid("bool") }
    }
    public mutating func u16() throws -> UInt16 { try int(UInt16.self) }
    public mutating func u32() throws -> UInt32 { try int(UInt32.self) }
    public mutating func u64() throws -> UInt64 { try int(UInt64.self) }
    public mutating func i32() throws -> Int32 { Int32(bitPattern: try u32()) }
    public mutating func f32() throws -> Float {
        let v = Float(bitPattern: try u32())
        guard v.isFinite else { throw WireError.invalid("non-finite float") }
        return v
    }
    public mutating func bytes(max: Int) throws -> Data {
        let n = Int(try u32())
        guard n <= max else { throw WireError.tooLarge }
        return Data(try take(n))
    }
    public mutating func string(max: Int = 1024) throws -> String {
        guard let s = String(data: try bytes(max: max), encoding: .utf8) else { throw WireError.invalid("utf8") }
        return s
    }
}

/// Splits a TCP byte stream into length-prefixed frames (u32 length + payload).
public struct FrameDecoder {
    public static let maxFrame = 1 << 20 // 1 MiB: bulk chunks are 64 KiB, so anything bigger is hostile.
    private var buffer = Data()
    public init() {}

    public static func frame(_ payload: Data) -> Data {
        var w = WireWriter(capacity: payload.count + 4)
        w.bytes(payload)
        return w.data
    }

    public mutating func append(_ bytes: Data) throws -> [Data] {
        buffer.append(bytes)
        var frames: [Data] = []
        while buffer.count >= 4 {
            let len = buffer.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
            guard len <= Self.maxFrame else { throw WireError.tooLarge }
            guard buffer.count >= 4 + len else { break }
            frames.append(Data(buffer.dropFirst(4).prefix(len)))
            buffer = Data(buffer.dropFirst(4 + len))
        }
        return frames
    }
}
