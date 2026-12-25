import CryptoKit
import Foundation

/// How an attempt to unlock the Mac mini ended.
public enum UnlockResult: UInt8, Sendable {
    case unlocked = 0
    /// Return was pressed once, the screen stayed locked.
    case stillLocked
    /// Nothing was typed because...
    case notLocked, noField, fieldInUse, notAllowed
    /// Not all letters arrived; they were deleted and Return was not pressed.
    case typingFailed
    /// Test runs of the agent only: typed and deleted, Return never pressed.
    case rehearsed
}

/// The password travels inside the TLS connection, sealed once more for a key the Mac mini makes for this one attempt.
/// The TLS connection uses a fixed shared key, so without this a recording could be opened later by whoever gets that key.
public enum UnlockCrypto {
    static let suite = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly
    static let info = Data("macremote-unlock-v1".utf8)
    public static let maxLength = 256

    public static func seal(_ password: Data, for key: Data) throws -> Data {
        var s = try HPKE.Sender(recipientKey: Curve25519.KeyAgreement.PublicKey(rawRepresentation: key), ciphersuite: suite, info: info)
        return try s.encapsulatedKey + s.seal(password)
    }

    /// Letters only: a line break or Tab would press buttons on the lock screen.
    public static func isTypable(_ d: Data) -> Bool {
        guard !d.isEmpty, d.count <= maxLength, let s = String(data: d, encoding: .utf8) else { return false }
        return !s.unicodeScalars.contains { $0.properties.generalCategory == .control || (0xF700...0xF8FF).contains($0.value) }
    }
}

/// Made by the Mac mini when asked to unlock; opens one password, once, within a short time.
public struct UnlockTicket {
    public static let lifetime = 30.0
    private var key: Curve25519.KeyAgreement.PrivateKey?
    private let expires: Double
    public let publicKey: Data

    public init(now: Double) {
        let k = Curve25519.KeyAgreement.PrivateKey()
        key = k
        publicKey = k.publicKey.rawRepresentation
        expires = now + Self.lifetime
    }

    public mutating func open(_ sealed: Data, now: Double) -> Data? {
        defer { key = nil }
        guard let key, now <= expires, sealed.count > 32, sealed.count <= 32 + UnlockCrypto.maxLength + 16 else { return nil }
        guard var r = try? HPKE.Recipient(privateKey: key, ciphersuite: UnlockCrypto.suite, info: UnlockCrypto.info, encapsulatedKey: Data(sealed.prefix(32))),
              let p = try? r.open(Data(sealed.dropFirst(32))), UnlockCrypto.isTypable(p) else { return nil }
        return p
    }
}

public extension Data {
    /// Overwrites the bytes. Copies made by the system along the way are out of reach.
    mutating func wipe() {
        let n = count
        withUnsafeMutableBytes { if let p = $0.baseAddress { _ = memset_s(p, n, 0, n) } }
        self = Data()
    }
}
