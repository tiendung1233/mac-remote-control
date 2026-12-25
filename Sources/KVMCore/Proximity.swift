import CoreBluetooth
import CryptoKit
import Foundation

/// Near/far from Bluetooth signal strength. Only a convenience switch: never proof of who is on the other end.
public struct ProximityFilter {
    public enum State: Equatable { case unknown, near, far }

    /// Typical Mac-to-Mac strength at about 2 m, until the owner calibrates.
    public static let defaultReference = -62.0
    /// Near above reference - 3 dB, far below reference - 9 dB; in between nothing changes.
    static let enterMargin = 3.0, exitMargin = 9.0
    static let window = 4.0, minSamples = 3
    static let enterHold = 1.0, exitHold = 3.0, lostAfter = 12.0

    public var reference: Double
    public private(set) var state = State.unknown
    private var samples: [(t: Double, rssi: Double)] = []
    private var lastHeard: Double, pendingSince: Double?, pending = State.unknown

    public init(reference: Double, now: Double) { self.reference = reference; lastHeard = now }

    public mutating func add(rssi: Int, now: Double) {
        guard rssi < 0, rssi > -120 else { return } // 127 = "not available"
        samples.append((now, Double(rssi)))
        lastHeard = now
    }

    /// Median of the last seconds: single wild readings (a hand, a reflection) do not count.
    public var level: Double? { samples.count >= Self.minSamples ? Self.median(samples.map(\.rssi)) : nil }

    public static func median(_ v: [Double]) -> Double {
        let s = v.sorted(), m = s.count / 2
        return s.count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) / 2
    }

    public mutating func update(now: Double) -> State {
        samples.removeAll { now - $0.t > Self.window }
        if now - lastHeard > Self.lostAfter { state = .far; pendingSince = nil; return state }
        guard let level else { return state }
        let want: State = level >= reference - Self.enterMargin ? .near
            : level < reference - Self.exitMargin ? .far : (state == .unknown ? .far : state)
        guard want != state else { pendingSince = nil; return state }
        if pending != want || pendingSince == nil { pending = want; pendingSince = now }
        if now - pendingSince! >= (want == .near ? Self.enterHold : Self.exitHold) { state = want; pendingSince = nil }
        return state
    }

    /// Rough metres, assuming `reference` was measured at 2 m. Indoors expect it to be off by up to a factor of two.
    public var metres: Double? { level.map { 2 * pow(10, (reference - $0) / 22) } }
}

public enum Beacon {
    /// The Bluetooth channel number, hidden in the last two bytes of an otherwise fixed identifier.
    public static func channelUUID(_ base: CBUUID, number: UInt16) -> CBUUID {
        CBUUID(data: Data(base.data.prefix(14)) + [UInt8(number >> 8), UInt8(number & 0xff)])
    }
    public static func channelNumber(_ id: CBUUID, of base: CBUUID) -> UInt16? {
        guard id.data.count == 16, id.data.prefix(14) == base.data.prefix(14) else { return nil }
        return id.data.suffix(2).reduce(0) { $0 << 8 | UInt16($1) }
    }

    /// Both Macs derive the same id from the shared key, so nothing readable is broadcast.
    public static func uuid(secret: Data) -> CBUUID {
        CBUUID(data: Data(HMAC<SHA256>.authenticationCode(for: Data("macremote-beacon-v1".utf8), using: SymmetricKey(data: secret))).prefix(16))
    }
}

/// Bluetooth condition of one Mac, as shown in the menu.
public enum RadioState: UInt8, Sendable {
    case starting = 0, ready, off, denied, unsupported, waitingForPermission
    public init(_ s: CBManagerState, _ a: CBManagerAuthorization) {
        switch (s, a) {
        case (_, .denied), (_, .restricted), (.unauthorized, _): self = .denied
        case (_, .notDetermined): self = .waitingForPermission
        case (.poweredOn, _): self = .ready
        case (.poweredOff, _): self = .off
        case (.unsupported, _): self = .unsupported
        default: self = .starting
        }
    }
}
