import CryptoKit
import Foundation
import KVMCore
import LocalAuthentication
import Security

/// Keeps the Mac mini's password on this MacBook, encrypted for a key that lives inside the Secure Enclave and that the
/// chip uses only after a Touch ID match with the fingers enrolled when the password was saved. The Keychain holds the
/// encrypted form. (A Keychain item tied to Touch ID directly needs a provisioning profile this app does not have.)
struct PasswordVault {
    enum Failure: Error { case none, keychain(OSStatus), damaged }
    typealias Key = SecureEnclave.P256.KeyAgreement.PrivateKey
    private struct Box: Codable { var key: Data, enc: Data, sealed: Data }
    private static let suite = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256
    private static let info = Data("macremote-vault-v1".utf8)
    var service = (Bundle.main.bundleIdentifier ?? "macremote") + ".unlock"

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "macmini"]
    }
    static func access() throws -> SecAccessControl {
        var e: Unmanaged<CFError>?
        guard let a = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .biometryCurrentSet], &e) else { throw e!.takeRetainedValue() }
        return a
    }

    var exists: Bool { SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess }

    func save(_ password: Data) throws {
        let key = try Key(accessControl: Self.access())
        var s = try HPKE.Sender(recipientKey: key.publicKey, ciphersuite: Self.suite, info: Self.info)
        let box = try JSONEncoder().encode(Box(key: key.dataRepresentation, enc: s.encapsulatedKey, sealed: s.seal(password)))
        try delete()
        var q = query
        q[kSecValueData as String] = box
        q[kSecAttrSynchronizable as String] = false
        q[kSecAttrLabel as String] = "MacRemote: mật khẩu Mac mini (đã mã hoá, cần Touch ID)"
        let r = SecItemAdd(q as CFDictionary, nil)
        guard r == errSecSuccess else { throw Failure.keychain(r) }
    }

    func delete() throws {
        let r = SecItemDelete(query as CFDictionary)
        guard r == errSecSuccess || r == errSecItemNotFound else { throw Failure.keychain(r) }
    }

    /// `context` must already have passed Touch ID, otherwise macOS asks now.
    func load(_ context: LAContext) throws -> Data {
        var q = query, out: CFTypeRef?
        q[kSecReturnData as String] = true
        let r = SecItemCopyMatching(q as CFDictionary, &out)
        guard r == errSecSuccess, let d = out as? Data else { throw r == errSecItemNotFound ? Failure.none : Failure.keychain(r) }
        guard let box = try? JSONDecoder().decode(Box.self, from: d) else { throw Failure.damaged }
        let key = try Key(dataRepresentation: box.key, authenticationContext: context)
        var recipient = try HPKE.Recipient(privateKey: key, ciphersuite: Self.suite, info: Self.info, encapsulatedKey: box.enc)
        return try recipient.open(box.sealed)
    }
}
