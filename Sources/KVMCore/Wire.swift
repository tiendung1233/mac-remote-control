import Foundation

/// Which side of the MacBook screen the Mac mini sits on.
public enum Edge: UInt8, CaseIterable, Sendable {
    case none = 0, left, right, top, bottom
    public var opposite: Edge {
        switch self {
        case .none: return .none
        case .left: return .right
        case .right: return .left
        case .top: return .bottom
        case .bottom: return .top
        }
    }
}

public enum MouseKind: UInt8, Sendable { case move = 0, down, up }
public enum KeyKind: UInt8, Sendable { case down = 0, up, flags }

public enum Message: Equatable, Sendable {
    /// Start controlling. `edge` is where the mini sits; `ratio` is the position along that edge (0...1),
    /// or negative to leave the cursor where it is (started with the hotkey).
    case enter(edge: Edge, ratio: Double, feel: EdgeFeel)
    case leave
    case mouse(kind: MouseKind, button: UInt8, dx: Double, dy: Double, clicks: UInt8, flags: UInt64)
    case key(kind: KeyKind, code: UInt16, flags: UInt64, isRepeat: Bool)
    /// A complete serialized CGEvent (scroll, gestures, media keys).
    case raw(Data)
    case ping(UInt64)
    case pong(UInt64)
    /// One piece of a clipboard transfer (see ClipboardContent).
    case clipboard(id: UInt32, last: Bool, data: Data)
    /// Controller -> agent: whether clipboards are shared.
    case clipboardSync(Bool)
    /// Controller -> agent: from now on this connection is the one in use (network or Bluetooth).
    case select
    /// Agent -> controller: how the agent's Bluetooth is doing.
    case beaconState(RadioState)
    /// Agent -> controller: the cursor was pushed back through the shared edge.
    case edgeReturn(ratio: Double)
    /// Unlocking, over the network connection only. Controller asks, agent answers `unlockReady` once the lock screen
    /// waits for a password, controller sends it sealed for that key, agent reports how it went.
    case unlockRequest
    case unlockReady(key: Data)
    case unlock(Data)
    case unlockResult(UnlockResult)
    /// Bluetooth only, both ways: this many records have arrived.
    case ack(UInt8)
    /// Agent -> controller: what its screen is doing.
    case screen(ScreenState)
    /// Agent -> controller: whether a password is needed there. Also true while the locked screen is off.
    case locked(Bool)
    /// Agent -> controller: the screen went off or got locked, take mouse and keyboard back.
    case handBack
    /// Controller -> agent: switch the screen on or off. The Mac itself keeps running.
    case display(on: Bool)
    /// Agent -> controller: its network ports, needed to wake it later (see LanPort).
    case lan(Data)
    /// Agent -> controller: whether the agent may inject events.
    case status(canInject: Bool)
}

public enum WireError: Error { case tooLarge, malformed }

public enum Wire {
    public static let maxFrame = 131_072
    public static let maxClipboard = 50_000_000

    public static func encode(_ m: Message) -> Data {
        var w = Writer()
        switch m {
        case let .enter(edge, ratio, feel): w.u8(1); w.u8(edge.rawValue); w.f64(ratio); w.u8(feel.rawValue)
        case .leave: w.u8(2)
        case let .mouse(kind, button, dx, dy, clicks, flags):
            w.u8(3); w.u8(kind.rawValue); w.u8(button); w.f64(dx); w.f64(dy); w.u8(clicks); w.u64(flags)
        case let .key(kind, code, flags, rep):
            w.u8(4); w.u8(kind.rawValue); w.u16(code); w.u64(flags); w.u8(rep ? 1 : 0)
        case let .raw(d): w.u8(5); w.data.append(d)
        case let .ping(t): w.u8(6); w.u64(t)
        case let .pong(t): w.u8(7); w.u64(t)
        case let .clipboard(id, last, d): w.u8(8); w.u32(id); w.u8(last ? 1 : 0); w.data.append(d)
        case let .clipboardSync(on): w.u8(11); w.u8(on ? 1 : 0)
        case let .edgeReturn(ratio): w.u8(9); w.f64(ratio)
        case let .status(ok): w.u8(10); w.u8(ok ? 1 : 0)
        case .select: w.u8(14)
        case let .screen(s): w.u8(15); w.u8(s.rawValue)
        case let .ack(n): w.u8(19); w.u8(n)
        case .unlockRequest: w.u8(20)
        case let .unlockReady(key): w.u8(21); w.data.append(key)
        case let .unlock(d): w.u8(22); w.data.append(d)
        case let .unlockResult(r): w.u8(23); w.u8(r.rawValue)
        case let .locked(on): w.u8(24); w.u8(on ? 1 : 0)
        case .handBack: w.u8(16)
        case let .display(on): w.u8(17); w.u8(on ? 1 : 0)
        case let .lan(d): w.u8(18); w.data.append(d)
        case let .beaconState(s): w.u8(13); w.u8(s.rawValue)
        }
        var out = Writer()
        out.u32(UInt32(w.data.count))
        out.data.append(w.data)
        return out.data
    }

    static func decode(body: Data) throws -> Message {
        var r = Reader(body)
        let m: Message
        switch try r.u8() {
        case 1:
            guard let e = Edge(rawValue: try r.u8()) else { throw WireError.malformed }
            let ratio = try r.finite()
            guard let feel = EdgeFeel(rawValue: try r.u8()) else { throw WireError.malformed }
            m = .enter(edge: e, ratio: ratio, feel: feel)
        case 2: m = .leave
        case 3:
            guard let k = MouseKind(rawValue: try r.u8()) else { throw WireError.malformed }
            m = .mouse(kind: k, button: try r.u8(), dx: try r.finite(), dy: try r.finite(),
                       clicks: try r.u8(), flags: try r.u64())
        case 4:
            guard let k = KeyKind(rawValue: try r.u8()) else { throw WireError.malformed }
            m = .key(kind: k, code: try r.u16(), flags: try r.u64(), isRepeat: try r.u8() != 0)
        case 5: m = .raw(r.rest())
        case 6: m = .ping(try r.u64())
        case 7: m = .pong(try r.u64())
        case 8: m = .clipboard(id: try r.u32(), last: try r.u8() != 0, data: r.rest())
        case 11: m = .clipboardSync(try r.u8() != 0)
        case 9: m = .edgeReturn(ratio: try r.finite())
        case 10: m = .status(canInject: try r.u8() != 0)
        case 15: guard let s = ScreenState(rawValue: try r.u8()) else { throw WireError.malformed }; m = .screen(s)
        case 19: m = .ack(try r.u8())
        case 20: m = .unlockRequest
        case 21: m = .unlockReady(key: Data(r.rest()))
        case 22: m = .unlock(Data(r.rest()))
        case 23: guard let u = UnlockResult(rawValue: try r.u8()) else { throw WireError.malformed }; m = .unlockResult(u)
        case 24: m = .locked(try r.u8() != 0)
        case 16: m = .handBack
        case 17: m = .display(on: try r.u8() != 0)
        case 18: m = .lan(r.rest())
        case 14: m = .select
        case 13:
            guard let s = RadioState(rawValue: try r.u8()) else { throw WireError.malformed }
            m = .beaconState(s)
        default: throw WireError.malformed
        }
        guard r.atEnd else { throw WireError.malformed }
        return m
    }
}

/// Turns a TCP byte stream back into messages.
public struct FrameDecoder {
    private var buffer = Data()
    public init() {}

    public mutating func feed(_ data: Data) throws -> [Message] {
        buffer.append(data)
        var out: [Message] = []
        var offset = 0
        while buffer.count - offset >= 4 {
            let base = buffer.startIndex + offset
            let len = buffer[base..<base + 4].reduce(0) { $0 << 8 | Int($1) }
            guard len > 0, len <= Wire.maxFrame else { throw WireError.tooLarge }
            guard buffer.count - offset >= 4 + len else { break }
            out.append(try Wire.decode(body: Data(buffer[base + 4..<base + 4 + len])))
            offset += 4 + len
        }
        if offset > 0 { buffer = Data(buffer.dropFirst(offset)) }
        return out
    }
}

private struct Writer {
    var data = Data()
    mutating func u8(_ v: UInt8) { data.append(v) }
    mutating func int<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
    mutating func u16(_ v: UInt16) { int(v) }
    mutating func u32(_ v: UInt32) { int(v) }
    mutating func u64(_ v: UInt64) { int(v) }
    mutating func f64(_ v: Double) { int(v.bitPattern) }
}

private struct Reader {
    let data: Data
    var i = 0
    init(_ d: Data) { data = d }
    var atEnd: Bool { i == data.count }
    mutating func int<T: FixedWidthInteger>(_: T.Type) throws -> T {
        let n = MemoryLayout<T>.size
        guard data.count - i >= n else { throw WireError.malformed }
        var v: T = 0
        for k in 0..<n { v = (n == 1 ? 0 : v << 8) | T(truncatingIfNeeded: data[data.startIndex + i + k]) }
        i += n
        return v
    }
    mutating func u8() throws -> UInt8 { try int(UInt8.self) }
    mutating func u16() throws -> UInt16 { try int(UInt16.self) }
    mutating func u32() throws -> UInt32 { try int(UInt32.self) }
    mutating func u64() throws -> UInt64 { try int(UInt64.self) }
    mutating func finite() throws -> Double {
        let v = Double(bitPattern: try u64())
        guard v.isFinite else { throw WireError.malformed }
        return v
    }
    mutating func rest() -> Data { defer { i = data.count }; return data.dropFirst(i) }
}
