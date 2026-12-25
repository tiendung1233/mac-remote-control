import CoreBluetooth
import Foundation

/// What the network and the Bluetooth connection have in common. All callbacks arrive on the queue given at creation.
public protocol MessageLink: AnyObject {
    var isBluetooth: Bool { get }
    var onMessage: ((Message) -> Void)? { get set }
    var onReady: (() -> Void)? { get set }
    var onClose: ((String) -> Void)? { get set }
    func start()
    func send(_ m: Message, done: ((Bool) -> Void)?)
    /// Ends the connection now; anything not sent yet is dropped.
    func close(_ why: String)
}
public extension MessageLink { func send(_ m: Message) { send(m, done: nil) } }

/// The same messages over a Bluetooth LE channel, encrypted with SecureChannel. Bluetooth pairing is neither used nor trusted.
public final class BluetoothLink: NSObject, MessageLink, StreamDelegate {
    public let isBluetooth = true
    public var onMessage: ((Message) -> Void)?
    public var onReady: (() -> Void)?
    public var onClose: ((String) -> Void)?

    /// Bytes per encrypted record: small, so a new key press never waits behind much.
    static let record = 400
    /// Records on their way. macOS would happily queue seconds of input in its own buffers, where movements can no longer
    /// be merged, so wait for the other side to confirm. Everything else stays in the outbox.
    static let window = 4
    private var flying = 0, unconfirmed = 0
    private var packer = RawPacker(), unpacker = RawPacker()
    private let channel: CBL2CAPChannel, queue: DispatchQueue
    private var secure: SecureChannel
    private var decoder = FrameDecoder(), outbox = Outbox()
    private var unsent = Data(), closed = false

    public init(_ channel: CBL2CAPChannel, role: SecureChannel.Role, secret: Data, queue: DispatchQueue) {
        self.channel = channel
        self.queue = queue
        secure = SecureChannel(role: role, secret: secret)
    }

    public func start() {
        guard let input = channel.inputStream, let output = channel.outputStream else { return close("no streams") }
        for s in [input, output] as [Stream] { s.delegate = self }
        CFReadStreamSetDispatchQueue(input, queue)
        CFWriteStreamSetDispatchQueue(output, queue)
        input.open()
        output.open()
        unsent = secure.hello()
        flush()
    }

    public func send(_ m: Message, done: ((Bool) -> Void)?) {
        guard !closed, secure.ready else { done?(false); return }
        outbox.add(m, done: done)
        flush()
    }

    public func close(_ why: String) {
        guard !closed else { return }
        closed = true
        for i in outbox.items { i.done?(false) }
        outbox = Outbox()
        for s in [channel.inputStream, channel.outputStream] as [Stream?] { s?.delegate = nil; s?.close() }
        onClose?(why)
    }

    private func flush() {
        guard let out = channel.outputStream else { return }
        while !closed, out.streamStatus == .open, out.hasSpaceAvailable {
            if unsent.isEmpty {
                guard secure.ready else { return }
                var data = Data(), done: [(Bool) -> Void] = []
                if unconfirmed > 0 {
                    let n = min(unconfirmed, 255)
                    unconfirmed -= n
                    data = Wire.encode(.ack(UInt8(n)))
                } else if !outbox.isEmpty, flying < Self.window {
                    (data, done) = outbox.next(limit: Self.record) { m in
                        if case let .raw(d) = m { return packer.pack(d).map { .raw($0) } }
                        return m
                    }
                    guard !data.isEmpty else { continue }
                    flying += 1
                } else { return }
                do {
                    var i = 0
                    while i < data.count { // one big message may need several records
                        let end = min(i + SecureChannel.maxPlain, data.count)
                        unsent += try secure.seal(data.subdata(in: i..<end))
                        i = end
                    }
                } catch { return close("encryption: \(error)") }
                done.forEach { $0(true) }
            }
            let n = unsent.withUnsafeBytes { out.write($0.bindMemory(to: UInt8.self).baseAddress!, maxLength: $0.count) }
            if n < 0 { return close("write failed") }
            if n == 0 { return }
            unsent = Data(unsent.dropFirst(n))
        }
    }

    public func stream(_ s: Stream, handle event: Stream.Event) {
        guard !closed else { return }
        switch event {
        case .hasBytesAvailable: read()
        case .openCompleted, .hasSpaceAvailable: flush()
        case .errorOccurred: close("bluetooth: \(s.streamError.map { "\($0.localizedDescription)" } ?? "error")")
        case .endEncountered: close("peer closed")
        default: break
        }
    }

    private func read() {
        guard let input = channel.inputStream else { return }
        var chunk = [UInt8](repeating: 0, count: 8192)
        while !closed, input.hasBytesAvailable {
            let n = input.read(&chunk, maxLength: chunk.count)
            guard n > 0 else { if n < 0 { close("read failed") }; return }
            do {
                let was = secure.ready
                let (reply, plain) = try secure.feed(Data(chunk[0..<n]))
                unsent += reply
                if !was, secure.ready { onReady?() }
                for p in plain {
                    var counts = true
                    for m in try decoder.feed(p) where !closed {
                        switch m {
                        case let .ack(n): flying = max(0, flying - Int(n)); counts = false
                        case let .raw(d):
                            guard let full = unpacker.unpack(d) else { throw WireError.malformed }
                            onMessage?(.raw(full))
                        default: onMessage?(m)
                        }
                    }
                    if counts { unconfirmed += 1 }
                }
                flush()
            } catch { return close("rejected: \(error)") }
        }
    }
}
