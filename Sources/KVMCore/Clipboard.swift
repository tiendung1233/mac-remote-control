import AppKit
import CryptoKit

/// What travels between the Macs: text, formatted text and images, keyed by pasteboard type.
public enum ClipboardContent {
    static let types: [NSPasteboard.PasteboardType] = [.string, .rtf, .html, .png]
    /// Password managers mark secrets with these. Such copies never leave this Mac.
    static let hidden = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
                         "com.agilebits.onepassword"].map { NSPasteboard.PasteboardType($0) }

    public static func read(_ pb: NSPasteboard) -> Data? {
        // Copied files only carry a path that means nothing on the other Mac, so leave those alone.
        guard let present = pb.types, !present.contains(where: hidden.contains), !present.contains(.fileURL) else { return nil }
        var items: [String: Data] = [:]
        for t in types where present.contains(t) { items[t.rawValue] = pb.data(forType: t) }
        if items[NSPasteboard.PasteboardType.png.rawValue] == nil, present.contains(.tiff), let tiff = pb.data(forType: .tiff) {
            items[NSPasteboard.PasteboardType.png.rawValue] = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        }
        guard items.values.contains(where: { !$0.isEmpty }),
              let d = try? PropertyListEncoder.binary.encode(items), d.count <= Wire.maxClipboard else { return nil }
        return d
    }

    /// Identifies what the user sees (image, else text), ignoring formatting that apps re-encode.
    static func fingerprint(_ data: Data) -> Data? {
        guard let items = try? PropertyListDecoder().decode([String: Data].self, from: data),
              let main = [.png, .string, .html, .rtf].lazy.compactMap({ (t: NSPasteboard.PasteboardType) in items[t.rawValue] }).first
        else { return nil }
        return Data(SHA256.hash(data: main))
    }

    /// Only the known types are ever written, whatever the other side sends.
    /// Returns the change count of this write, or nil if there was nothing usable.
    public static func write(_ data: Data, to pb: NSPasteboard) -> Int? {
        guard let items = try? PropertyListDecoder().decode([String: Data].self, from: data) else { return nil }
        let known = types.filter { items[$0.rawValue] != nil }
        guard !known.isEmpty else { return nil }
        let count = pb.clearContents()
        for t in known { pb.setData(items[t.rawValue]!, forType: t) }
        return count
    }
}

private extension PropertyListEncoder {
    static var binary: PropertyListEncoder { let e = PropertyListEncoder(); e.outputFormat = .binary; return e }
}

/// Puts chunks back together. A new transfer id replaces an unfinished one.
public struct ClipboardAssembler {
    private var id: UInt32?, buffer = Data()
    public init() {}
    public mutating func add(id: UInt32, last: Bool, data: Data) -> Data? {
        if id != self.id { self.id = id; buffer = Data() }
        guard buffer.count + data.count <= Wire.maxClipboard else { self.id = nil; buffer = Data(); return nil }
        buffer.append(data)
        guard last else { return nil }
        defer { self.id = nil; buffer = Data() }
        return buffer
    }
}

/// Keeps the clipboards of both Macs the same. Works on its own queue: reading a big image takes a while
/// and must never hold up switching between the Macs.
public final class ClipboardSync {
    /// Sends one chunk; the callback (any thread) says it was handed to the network.
    public var send: ((Message, @escaping (Bool) -> Void) -> Void)?
    private var enabled = false, connected = false

    private var chunk = 32_768, limit = Wire.maxClipboard
    private let pb: NSPasteboard
    private var lastSeen: Int
    private var known: Data?
    private var transfer: UInt32 = 0
    private var sending = false
    private var incoming = ClipboardAssembler()
    private var timer: DispatchSourceTimer?
    private let queue: DispatchQueue

    public init(pasteboard: NSPasteboard = .general, queue: DispatchQueue = DispatchQueue(label: "macremote.clipboard", qos: .utility)) {
        self.queue = queue
        pb = pasteboard; lastSeen = pasteboard.changeCount
    }

    public func setEnabled(_ on: Bool) {
        queue.async { [self] in
            if on, !enabled { lastSeen = pb.changeCount }
            enabled = on
        }
    }
    /// Bluetooth is slow: only short copies, in small pieces between the mouse movements.
    public func setSlow(_ on: Bool) {
        queue.async { [self] in chunk = on ? 1024 : 32_768; limit = on ? 65_536 : Wire.maxClipboard }
    }
    public func setConnected(_ on: Bool) {
        queue.async { [self] in
            connected = on
            if !on { interrupted() }
        }
    }

    /// macOS has no "clipboard changed" notification; comparing a counter is the usual, cheap way.
    public func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.3, repeating: 0.3, leeway: .milliseconds(100))
        t.setEventHandler { [weak self] in self?.checkNow() }
        t.resume()
        timer = t
    }

    public func poll() { queue.async { self.checkNow() } }

    private func checkNow() {
        guard enabled, connected, case let .copied(d) = check() else { return }
        transfer &+= 1 // also abandons an older transfer still under way
        sending = d != nil && d!.count <= limit
        if let d, sending { sendChunk(of: d, at: 0, id: transfer) }
    }

    private enum Change { case none, copied(Data?) } // nil: something that must stay here

    /// Clipboard managers and some apps rewrite the clipboard with the same content right after it arrives.
    /// That bumps the counter but is not a new copy; sending it back would overwrite a newer one.
    private func check() -> Change {
        guard pb.changeCount != lastSeen else { return .none }
        let resend = lastSeen == -1
        lastSeen = pb.changeCount
        guard let d = ClipboardContent.read(pb) else { known = nil; return .copied(nil) }
        let f = ClipboardContent.fingerprint(d)
        if f == known, !resend { return .none }
        known = f
        return .copied(d)
    }

    /// One chunk at a time, so mouse and keys slip in between and stay fast during a big image.
    private func sendChunk(of d: Data, at offset: Int, id: UInt32) {
        guard id == transfer, connected else { return }
        let end = min(offset + chunk, d.count), last = end == d.count
        send?(.clipboard(id: id, last: last, data: d.subdata(in: offset..<end))) { [weak self, queue] ok in
            queue.async {
                guard let self, ok, id == self.transfer else { return }
                if last { self.sending = false } else { self.sendChunk(of: d, at: end, id: id) }
            }
        }
    }

    public func receive(id: UInt32, last: Bool, data: Data) {
        queue.async { self.accept(id: id, last: last, data: data) }
    }

    private func accept(id: UInt32, last: Bool, data: Data) {
        guard enabled, let d = incoming.add(id: id, last: last, data: data) else { return }
        // Something copied here a moment ago is newer: keep it and send it over instead.
        if case let .copied(mine) = check() {
            transfer &+= 1
            sending = mine != nil && mine!.count <= limit
            if let mine, sending { sendChunk(of: mine, at: 0, id: transfer) }
            return
        }
        if let count = ClipboardContent.write(d, to: pb) {
            transfer &+= 1
            sending = false
            lastSeen = count // not pb.changeCount: a copy made meanwhile must still be noticed
            known = ClipboardContent.fingerprint(d)
        }
    }

    private func interrupted() {
        if sending { lastSeen = -1; sending = false } // send it again after reconnecting
        incoming = ClipboardAssembler()
    }
}
