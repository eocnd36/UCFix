import Foundation

public enum LanguageClass: String, Codable, CaseIterable, Sendable {
    case korean, english, japanese, chinese, other
}

public struct WireRect: Codable, Equatable, Sendable {
    public var x, y, width, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public func contains(_ px: Double, _ py: Double) -> Bool { px >= x && px < maxX && py >= y && py < maxY }
}

/// Static facts a device tells its peer after the handshake. Only measured/system-reported values.
public struct DeviceInfo: Codable, Equatable, Sendable {
    public var name: String
    public var osVersion: String          // "15.3.1"
    public var architecture: String       // "arm64" / "x86_64"
    public var appVersion: String
    public var displays: [WireRect]       // CG global coordinates (points, top-left origin)
    public var displayScales: [Double]
    public var mouseScaling: Double?      // system tracking speed as reported by the OS, nil if unreadable
    public var scrollNatural: Bool?
    public var capabilities: [String]
    public var mode: String

    public init(name: String, osVersion: String, architecture: String, appVersion: String,
                displays: [WireRect], displayScales: [Double], mouseScaling: Double?, scrollNatural: Bool?,
                capabilities: [String], mode: String) {
        self.name = name; self.osVersion = osVersion; self.architecture = architecture
        self.appVersion = appVersion; self.displays = displays; self.displayScales = displayScales
        self.mouseScaling = mouseScaling; self.scrollNatural = scrollNatural
        self.capabilities = capabilities; self.mode = mode
    }
}

public struct FileOffer: Codable, Equatable, Sendable {
    public var id: UInt64
    public var name: String
    public var size: UInt64
    public var sha256: Data
    public init(id: UInt64, name: String, size: UInt64, sha256: Data) {
        self.id = id; self.name = name; self.size = size; self.sha256 = sha256
    }
}

public struct ClipboardPayload: Equatable, Sendable {
    public var items: [(type: String, data: Data)]
    public init(items: [(type: String, data: Data)]) { self.items = items }
    public static func == (a: Self, b: Self) -> Bool {
        a.items.count == b.items.count && zip(a.items, b.items).allSatisfy { $0.type == $1.type && $0.data == $1.data }
    }
    public var byteCount: Int { items.reduce(0) { $0 + $1.data.count } }
}

/// Everything that travels inside an encrypted record.
public enum Message: Equatable, Sendable {
    // Input — highest priority, ordered, never dropped (except merged pointer moves).
    case key(code: UInt16, down: Bool, flags: UInt64, isRepeat: Bool)
    case flagsChanged(code: UInt16, flags: UInt64)
    case systemKey(data1: Int32, flags: UInt64)
    /// Absolute position in the receiver's global display space plus the raw delta (games/3D apps read deltas).
    case pointer(x: Float, y: Float, dx: Float, dy: Float)
    case button(index: UInt8, down: Bool, clickCount: UInt8, x: Float, y: Float)
    case scroll(dx: Float, dy: Float, continuous: Bool, phase: UInt8, momentum: UInt8)
    case controlBegin(x: Float, y: Float)
    case controlEnd
    case releaseAll
    // Control
    case ping(id: UInt32, sentNanos: UInt64)
    case pong(id: UInt32, sentNanos: UInt64)
    case deviceInfo(DeviceInfo)
    case setInputSource(seq: UInt32, language: LanguageClass, sourceID: String)
    case inputSourceState(seq: UInt32, language: LanguageClass, sourceID: String, applied: Bool)
    case pairConfirm
    // Bulk — sent one chunk at a time behind input.
    case clipboard(ClipboardPayload)
    case fileOffer(FileOffer)
    case fileResponse(id: UInt64, accept: Bool)
    case fileChunk(id: UInt64, offset: UInt64, data: Data)
    case fileCancel(id: UInt64)

    public enum Priority: Int, Comparable, Sendable {
        case input = 0, control = 1, bulk = 2
        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    public var priority: Priority {
        switch self {
        case .key, .flagsChanged, .systemKey, .pointer, .button, .scroll, .controlBegin, .controlEnd, .releaseAll:
            return .input
        case .ping, .pong, .deviceInfo, .setInputSource, .inputSourceState, .pairConfirm, .fileResponse, .fileCancel:
            return .control
        case .clipboard, .fileOffer, .fileChunk:
            return .bulk
        }
    }

    /// Log-safe name. Never includes key codes, characters or payload bytes.
    public var kindName: String {
        switch self {
        case .key: return "key"
        case .flagsChanged: return "flags"
        case .systemKey: return "systemKey"
        case .pointer: return "pointer"
        case .button: return "button"
        case .scroll: return "scroll"
        case .controlBegin: return "controlBegin"
        case .controlEnd: return "controlEnd"
        case .releaseAll: return "releaseAll"
        case .ping: return "ping"
        case .pong: return "pong"
        case .deviceInfo: return "deviceInfo"
        case .setInputSource: return "setInputSource"
        case .inputSourceState: return "inputSourceState"
        case .pairConfirm: return "pairConfirm"
        case .clipboard: return "clipboard"
        case .fileOffer: return "fileOffer"
        case .fileResponse: return "fileResponse"
        case .fileChunk: return "fileChunk"
        case .fileCancel: return "fileCancel"
        }
    }
}

// MARK: - Binary codec

public enum MessageCodec {
    // shortcut: clipboard rides in one frame (< FrameDecoder.maxFrame) so big images are refused, not chunked;
    // upgrade by routing large clipboards through the file-transfer chunk path.
    public static let maxClipboardBytes = 900 << 10
    public static let maxChunk = 64 << 10
    static let maxClipboardItems = 8

    public static func encode(_ m: Message) -> Data {
        var w = WireWriter()
        switch m {
        case let .key(code, down, flags, rep):
            w.u8(1); w.u16(code); w.bool(down); w.u64(flags); w.bool(rep)
        case let .flagsChanged(code, flags):
            w.u8(2); w.u16(code); w.u64(flags)
        case let .systemKey(data1, flags):
            w.u8(3); w.i32(data1); w.u64(flags)
        case let .pointer(x, y, dx, dy):
            w.u8(4); w.f32(x); w.f32(y); w.f32(dx); w.f32(dy)
        case let .button(i, down, clicks, x, y):
            w.u8(5); w.u8(i); w.bool(down); w.u8(clicks); w.f32(x); w.f32(y)
        case let .scroll(dx, dy, cont, phase, momentum):
            w.u8(6); w.f32(dx); w.f32(dy); w.bool(cont); w.u8(phase); w.u8(momentum)
        case let .controlBegin(x, y):
            w.u8(7); w.f32(x); w.f32(y)
        case .controlEnd: w.u8(8)
        case .releaseAll: w.u8(9)
        case let .ping(id, t): w.u8(20); w.u32(id); w.u64(t)
        case let .pong(id, t): w.u8(21); w.u32(id); w.u64(t)
        case let .deviceInfo(info):
            w.u8(22); w.bytes((try? JSONEncoder().encode(info)) ?? Data())
        case let .setInputSource(seq, lang, id):
            w.u8(23); w.u32(seq); w.string(lang.rawValue); w.string(id)
        case let .inputSourceState(seq, lang, id, applied):
            w.u8(24); w.u32(seq); w.string(lang.rawValue); w.string(id); w.bool(applied)
        case .pairConfirm: w.u8(25)
        case let .clipboard(p):
            w.u8(40); w.u8(UInt8(min(p.items.count, maxClipboardItems)))
            for item in p.items.prefix(maxClipboardItems) { w.string(item.type); w.bytes(item.data) }
        case let .fileOffer(o):
            w.u8(41); w.bytes((try? JSONEncoder().encode(o)) ?? Data())
        case let .fileResponse(id, accept): w.u8(42); w.u64(id); w.bool(accept)
        case let .fileChunk(id, off, data): w.u8(43); w.u64(id); w.u64(off); w.bytes(data)
        case let .fileCancel(id): w.u8(44); w.u64(id)
        }
        return w.data
    }

    public static func decode(_ data: Data) throws -> Message {
        var r = WireReader(data)
        let m: Message
        switch try r.u8() {
        case 1: m = .key(code: try r.u16(), down: try r.bool(), flags: try r.u64(), isRepeat: try r.bool())
        case 2: m = .flagsChanged(code: try r.u16(), flags: try r.u64())
        case 3: m = .systemKey(data1: try r.i32(), flags: try r.u64())
        case 4: m = .pointer(x: try r.f32(), y: try r.f32(), dx: try r.f32(), dy: try r.f32())
        case 5:
            let i = try r.u8(), down = try r.bool(), clicks = try r.u8()
            guard i < 32, clicks <= 8 else { throw WireError.invalid("button") }
            m = .button(index: i, down: down, clickCount: clicks, x: try r.f32(), y: try r.f32())
        case 6:
            m = .scroll(dx: try r.f32(), dy: try r.f32(), continuous: try r.bool(), phase: try r.u8(), momentum: try r.u8())
        case 7: m = .controlBegin(x: try r.f32(), y: try r.f32())
        case 8: m = .controlEnd
        case 9: m = .releaseAll
        case 20: m = .ping(id: try r.u32(), sentNanos: try r.u64())
        case 21: m = .pong(id: try r.u32(), sentNanos: try r.u64())
        case 22: m = .deviceInfo(try JSONDecoder().decode(DeviceInfo.self, from: r.bytes(max: 64 << 10)))
        case 23:
            m = .setInputSource(seq: try r.u32(), language: try lang(&r), sourceID: try r.string(max: 256))
        case 24:
            m = .inputSourceState(seq: try r.u32(), language: try lang(&r), sourceID: try r.string(max: 256), applied: try r.bool())
        case 25: m = .pairConfirm
        case 40:
            let n = Int(try r.u8())
            guard n <= maxClipboardItems else { throw WireError.invalid("clipboard items") }
            var items: [(String, Data)] = []
            var total = 0
            for _ in 0..<n {
                let type = try r.string(max: 256)
                let d = try r.bytes(max: maxClipboardBytes)
                total += d.count
                guard total <= maxClipboardBytes else { throw WireError.tooLarge }
                items.append((type, d))
            }
            m = .clipboard(ClipboardPayload(items: items.map { (type: $0.0, data: $0.1) }))
        case 41: m = .fileOffer(try JSONDecoder().decode(FileOffer.self, from: r.bytes(max: 8 << 10)))
        case 42: m = .fileResponse(id: try r.u64(), accept: try r.bool())
        case 43: m = .fileChunk(id: try r.u64(), offset: try r.u64(), data: try r.bytes(max: maxChunk))
        case 44: m = .fileCancel(id: try r.u64())
        case let t: throw WireError.invalid("message type \(t)")
        }
        guard r.isAtEnd else { throw WireError.invalid("trailing bytes") }
        return m
    }

    private static func lang(_ r: inout WireReader) throws -> LanguageClass {
        guard let l = LanguageClass(rawValue: try r.string(max: 32)) else { throw WireError.invalid("language") }
        return l
    }
}
