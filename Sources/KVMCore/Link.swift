import Foundation
import Network
import Security

public struct Settings: Codable {
    public var host: String        // Mac mini's Tailscale address
    public var port: UInt16
    public var peer: String        // MacBook's Tailscale address (the only client the agent accepts)

    public static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/MacRemote")

    public static func load() throws -> Settings {
        try JSONDecoder().decode(Settings.self, from: Data(contentsOf: directory.appendingPathComponent("config.json")))
    }

    /// 32 random bytes, base64, readable only by the owner.
    public static func loadSecret() throws -> Data {
        let url = directory.appendingPathComponent("secret.key")
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int ?? 0o777
        guard mode & 0o077 == 0 else { throw LinkError.insecureSecret }
        let text = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let d = Data(base64Encoded: text), d.count == 32 else { throw LinkError.badSecret }
        return d
    }
}

public enum LinkError: Error { case insecureSecret, badSecret }

/// Mutually authenticated, encrypted TCP: TLS 1.2 with a pre-shared key. Without the key the handshake fails.
public func secureParameters(secret: Data) -> NWParameters {
    let tls = NWProtocolTLS.Options()
    let opts = tls.securityProtocolOptions
    let psk = secret.withUnsafeBytes { DispatchData(bytes: $0) }
    let identity = Data("macremote-v1".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
    sec_protocol_options_add_pre_shared_key(opts, psk as __DispatchData, identity as __DispatchData)
    sec_protocol_options_append_tls_ciphersuite(opts, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
    sec_protocol_options_set_min_tls_protocol_version(opts, .TLSv12)
    sec_protocol_options_set_max_tls_protocol_version(opts, .TLSv12)
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    tcp.connectionTimeout = 5
    tcp.enableKeepalive = true
    tcp.keepaliveIdle = 5
    let p = NWParameters(tls: tls, tcp: tcp)
    p.serviceClass = .interactiveVideo
    return p
}

/// One live connection. All callbacks arrive on `queue`.
public final class Link: MessageLink {
    public let isBluetooth = false
    public let connection: NWConnection
    public var onMessage: ((Message) -> Void)?
    public var onReady: (() -> Void)?
    public var onClose: ((String) -> Void)?
    private let queue: DispatchQueue
    private var decoder = FrameDecoder()
    private var closed = false

    public init(_ c: NWConnection, queue: DispatchQueue) { connection = c; self.queue = queue }

    public func start() {
        connection.stateUpdateHandler = { [weak self] s in
            guard let self else { return }
            switch s {
            case .ready: self.onReady?(); self.receive()
            case let .waiting(e): self.close("waiting: \(e)")
            case let .failed(e): self.close("failed: \(e)")
            case .cancelled: self.close("cancelled")
            default: break
            }
        }
        connection.start(queue: queue)
    }

    public func send(_ m: Message, done: ((Bool) -> Void)?) {
        connection.send(content: Wire.encode(m), completion: .contentProcessed { done?($0 == nil) })
    }

    public func close(_ why: String) {
        guard !closed else { return }
        closed = true
        connection.forceCancel() // not cancel(): old input must not arrive late, after control moved elsewhere
        onClose?(why)
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, err in
            guard let self, !self.closed else { return }
            if let data, !data.isEmpty {
                do { for m in try self.decoder.feed(data) { self.onMessage?(m) } }
                catch { self.close("bad data"); return }
            }
            if done || err != nil { self.close(err.map { "\($0)" } ?? "peer closed") } else { self.receive() }
        }
    }
}
