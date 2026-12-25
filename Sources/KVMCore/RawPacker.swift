import Compression
import Foundation

/// Shrinks system events for Bluetooth. Events of one kind differ from the previous one in a few bytes only, so send the
/// difference, compressed. Both ends must see the same events in the same order, which the channel guarantees.
struct RawPacker {
    private static let kept = 16, maxSize = 65_535
    private var last: [Int: [UInt8]] = [:]

    private mutating func remember(_ b: [UInt8]) {
        if last[b.count] == nil, last.count >= Self.kept { last = [:] }
        last[b.count] = b
    }

    private static func difference(_ a: [UInt8], _ b: [UInt8]?) -> [UInt8] { b.map { zip(a, $0).map { $0 ^ $1 } } ?? a }

    mutating func pack(_ d: Data) -> Data? {
        let b = [UInt8](d)
        guard !b.isEmpty, b.count <= Self.maxSize else { return nil }
        let diff = Self.difference(b, last[b.count])
        remember(b)
        var out = [UInt8](repeating: 0, count: b.count + 256)
        let n = compression_encode_buffer(&out, out.count, diff, diff.count, nil, COMPRESSION_ZLIB)
        guard n > 0 else { return nil }
        return Data([UInt8(b.count >> 8), UInt8(b.count & 0xff)] + out[0..<n])
    }

    mutating func unpack(_ d: Data) -> Data? {
        let b = [UInt8](d)
        guard b.count > 2 else { return nil }
        let size = Int(b[0]) << 8 | Int(b[1])
        var out = [UInt8](repeating: 0, count: size + 1) // one spare byte exposes output that is too long
        let n = b[2...].withUnsafeBufferPointer { compression_decode_buffer(&out, size + 1, $0.baseAddress!, $0.count, nil, COMPRESSION_ZLIB) }
        guard n == size, size > 0 else { return nil }
        let full = Self.difference(Array(out[0..<size]), last[size])
        remember(full)
        return Data(full)
    }
}
