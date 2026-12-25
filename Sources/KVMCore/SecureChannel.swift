import CryptoKit
import Foundation

public enum SecureError: Error { case malformed, authentication, notReady }

/// Encryption for the Bluetooth path, independent of Bluetooth pairing. Both sides prove they hold the shared key.
///
///     controller -> agent:  version, ephemeral X25519 key
///     agent -> controller:  ephemeral X25519 key, proof(agent)
///     controller -> agent:  proof(controller)
///
/// All keys come from HKDF(X25519 result + shared key, salt = hash of both ephemeral keys). Fresh ephemeral keys on both
/// sides make a recorded session useless; the shared key keeps out anyone in the middle. Afterwards every record is
/// ChaCha20-Poly1305 with a per-direction counter as nonce, so a repeated, dropped or reordered record fails.
public struct SecureChannel {
    public enum Role { case controller, agent }
    public static let maxPlain = 16_384
    private static let version: UInt8 = 1

    private let role: Role, secret: Data
    private let mine = Curve25519.KeyAgreement.PrivateKey()
    private var buffer = Data()
    private var sendKey, receiveKey, myProof, peerProof: SymmetricKey?
    private var transcript = Data()
    private var sent: UInt64 = 0, received: UInt64 = 0
    /// True once the other side has proved it knows the shared key.
    public private(set) var ready = false

    public init(role: Role, secret: Data) { self.role = role; self.secret = secret }

    /// First bytes to send; only the controller speaks first.
    public func hello() -> Data { role == .controller ? Data([Self.version]) + mine.publicKey.rawRepresentation : Data() }

    /// Feeds received bytes. `reply` must be sent before anything else; `plain` is decrypted data in order.
    public mutating func feed(_ data: Data) throws -> (reply: Data, plain: [Data]) {
        buffer.append(data)
        var reply = Data(), plain: [Data] = []
        while true {
            if !ready {
                switch (role, sendKey == nil) {
                case (.agent, true):
                    guard let m = take(33) else { return (reply, plain) }
                    guard m[0] == Self.version else { throw SecureError.malformed }
                    try derive(peer: Data(m.dropFirst()))
                    reply += mine.publicKey.rawRepresentation + proof(myProof!)
                case (.controller, _):
                    guard let m = take(64) else { return (reply, plain) }
                    try derive(peer: Data(m.prefix(32)))
                    try check(Data(m.suffix(32)))
                    reply += proof(myProof!)
                    ready = true
                case (.agent, false):
                    guard let m = take(32) else { return (reply, plain) }
                    try check(m)
                    ready = true
                }
            } else {
                guard buffer.count >= 2 else { return (reply, plain) }
                let header = Data(buffer.prefix(2)), n = Int(header[0]) << 8 | Int(header[1])
                guard n > 16, n <= Self.maxPlain + 16 else { throw SecureError.malformed }
                guard buffer.count >= 2 + n else { return (reply, plain) }
                let body = Data(take(2 + n)!.dropFirst(2))
                guard let box = try? ChaChaPoly.SealedBox(nonce: Self.nonce(received), ciphertext: body.dropLast(16), tag: body.suffix(16)),
                      let p = try? ChaChaPoly.open(box, using: receiveKey!, authenticating: header) else { throw SecureError.authentication }
                received += 1
                plain.append(p)
            }
        }
    }

    public mutating func seal(_ plain: Data) throws -> Data {
        guard ready else { throw SecureError.notReady }
        guard !plain.isEmpty, plain.count <= Self.maxPlain else { throw SecureError.malformed }
        let n = plain.count + 16, header = Data([UInt8(n >> 8), UInt8(n & 0xff)])
        let box = try ChaChaPoly.seal(plain, using: sendKey!, nonce: Self.nonce(sent), authenticating: header)
        sent += 1
        return header + box.ciphertext + box.tag
    }

    private mutating func take(_ n: Int) -> Data? {
        guard buffer.count >= n else { return nil }
        defer { buffer = Data(buffer.dropFirst(n)) }
        return Data(buffer.prefix(n))
    }

    private static func nonce(_ n: UInt64) -> ChaChaPoly.Nonce {
        try! ChaChaPoly.Nonce(data: Data(count: 4) + withUnsafeBytes(of: n.littleEndian) { Data($0) })
    }

    private mutating func derive(peer: Data) throws {
        let theirs = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: peer)
        let shared = try mine.sharedSecretFromKeyAgreement(with: theirs).withUnsafeBytes { Data($0) }
        let own = mine.publicKey.rawRepresentation
        transcript = Data("macremote-bt-v1".utf8) + (role == .controller ? own + peer : peer + own)
        let input = SymmetricKey(data: shared + secret), salt = Data(SHA256.hash(data: transcript))
        func key(_ name: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: input, salt: salt, info: Data(name.utf8), outputByteCount: 32)
        }
        let c = role == .controller
        sendKey = key(c ? "controller data" : "agent data"); receiveKey = key(c ? "agent data" : "controller data")
        myProof = key(c ? "controller proof" : "agent proof"); peerProof = key(c ? "agent proof" : "controller proof")
    }

    private func proof(_ k: SymmetricKey) -> Data { Data(HMAC<SHA256>.authenticationCode(for: transcript, using: k)) }
    private func check(_ mac: Data) throws {
        guard HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: transcript, using: peerProof!) else { throw SecureError.authentication }
    }
}
