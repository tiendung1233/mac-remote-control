import CoreBluetooth
import Foundation
import KVMCore
import Network

/// Reaches the Mac mini over the network or Bluetooth, whichever is switched on and works, and moves between them on its own.
final class Client {
    /// Called on the main thread.
    var onChange: (() -> Void)?
    var onMessage: ((Message) -> Void)?
    var onBluetoothClosed: (() -> Void)?
    /// Any thread: whether a key or button is being held on the Mac mini right now.
    var anythingHeld: (() -> Bool)?

    // Main thread copies for the user interface.
    private(set) var path = LinkPath.none
    private(set) var networkReady = false, bluetoothReady = false
    private(set) var remoteCanInject = false
    private(set) var latencyMs: Double?
    private(set) var lastError = ""
    var connected: Bool { path != .none }

    private let settings: Settings, secret: Data
    private let queue = DispatchQueue(label: "macremote.client", qos: .userInteractive)
    private var timer: DispatchSourceTimer?, ticks = 0

    private struct Line { var link: MessageLink?, ready = false, pong = 0.0, started = 0.0, goodSince = 0.0 }
    private var net = Line(), bt = Line()
    private var current = LinkPath.none, chooser = PathChooser()
    private var retryAt = 0.0, downSince = 0.0
    /// Sent again after a change of path, so control simply goes on. Set while the Mac mini is being driven.
    private var resume: Message?
    /// Time of the last switch request; its echo tells how long switching really took.
    private var traced: UInt64 = 0

    init(settings: Settings, secret: Data) { self.settings = settings; self.secret = secret }

    private var now: Double { ProcessInfo.processInfo.systemUptime }
    static func ms(since t: UInt64) -> Double {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return Double(mach_absolute_time() - t) * Double(tb.numer) / Double(tb.denom) / 1e6
    }

    func start() {
        downSince = now
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 0.25)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func send(_ m: Message, done: ((Bool) -> Void)? = nil) {
        queue.async { [self] in
            if case let .enter(edge, _, feel) = m { resume = .enter(edge: edge, ratio: -1, feel: feel) }
            if case .leave = m { resume = nil }
            if let l = active { l.send(m, done: done) } else { done?(false) }
        }
    }
    /// For the password: only over the network's TLS connection, never over Bluetooth.
    func sendOverNetwork(_ m: Message, done: @escaping (Bool) -> Void) {
        queue.async { [self] in
            guard current == .network, net.ready, !blocked, let l = net.link else { return DispatchQueue.main.async { done(false) } }
            l.send(m) { ok in DispatchQueue.main.async { done(ok) } }
        }
    }
    func traceSwitch(_ t: UInt64) { queue.async { self.traced = t; self.active?.send(.ping(t)) } }

    private var active: MessageLink? {
        switch current {
        case .network: return blocked ? nil : net.link
        case .bluetooth: return bt.link
        case .none: return nil
        }
    }

    // MARK: Upkeep

    private func tick() {
        ticks += 1
        let driving = resume != nil
        if let l = net.link {
            if !net.ready { if now - net.started > 8 { l.close("bắt tay quá lâu") } }
            else if now - net.pong > 2 { l.close("mất tín hiệu") }
            else if driving || ticks % 2 == 0, !blocked { l.send(.ping(mach_absolute_time())) }
        } else if now >= retryAt, !blocked, chooser.useNetwork { connect() }
        if let l = bt.link {
            if !bt.ready { if now - bt.started > 6 { l.close("bắt tay quá lâu") } }
            else if now - bt.pong > (current == .bluetooth ? 3 : 8) { l.close("mất tín hiệu") }
            else if current == .bluetooth || ticks % 8 == 0 { l.send(.ping(mach_absolute_time())) }
        }
        choosePath()
    }

    private func choosePath() {
        let fresh = net.ready && now - net.pong < (resume != nil ? 0.8 : 1.5)
        if !fresh { net.goodSince = now }
        let next = chooser.choose(now: current, networkReady: net.ready, networkFresh: fresh, networkSteady: now - net.goodSince > 2,
                                  bluetoothReady: bt.ready, waited: now - downSince > 1.5, held: anythingHeld?() == true)
        let stalled = current == .network && next == .bluetooth && chooser.useNetwork
        use(next)
        if stalled { net.link?.close("mạng không phản hồi, sang Bluetooth") }
    }

    private func use(_ p: LinkPath) {
        guard p != current else { return }
        current = p
        if p == .none { downSince = now }
        print(String(format: "path: %@ at %.2f", p.rawValue, now))
        active?.send(.select)
        if let resume { active?.send(resume) }
        publish { $0.path = p; $0.latencyMs = nil; if p == .none { $0.remoteCanInject = false } }
    }

    private func connect() {
        let c = NWConnection(host: .init(settings.host), port: .init(rawValue: settings.port)!, using: secureParameters(secret: secret))
        adopt(Link(c, queue: queue), as: \.net)
    }

    /// A Bluetooth channel to the Mac mini was opened. It stays in reserve until the network fails.
    func attach(_ c: CBL2CAPChannel) {
        queue.async { [self] in
            bt.link?.close("replaced")
            guard chooser.useBluetooth else { return publish { $0.onBluetoothClosed?() } }
            adopt(BluetoothLink(c, role: .controller, secret: secret, queue: queue), as: \.bt)
        }
    }
    /// Takes effect at once, also while driving: first move over to the other path, then hang up the one switched off.
    func setPaths(network: Bool, bluetooth: Bool) {
        queue.async { [self] in
            if network, !chooser.useNetwork { retryAt = 0; downSince = now }
            chooser.useNetwork = network
            chooser.useBluetooth = bluetooth
            choosePath()
            if !network { net.link?.close("đã tắt") }
            if !bluetooth { bt.link?.close("đã tắt") }
        }
    }

    private func adopt(_ l: MessageLink, as line: ReferenceWritableKeyPath<Client, Line>) {
        self[keyPath: line] = Line(link: l, started: now)
        l.onReady = { [weak self, weak l] in
            guard let self, l === self[keyPath: line].link else { return }
            self[keyPath: line].ready = true
            self[keyPath: line].pong = self.now
            self[keyPath: line].goodSince = self.now
            if l?.isBluetooth == true { self.publish { $0.bluetoothReady = true } } else { self.publish { $0.networkReady = true; $0.lastError = "" } }
            self.choosePath()
        }
        l.onMessage = { [weak self, weak l] m in
            guard let self, let l, l === self[keyPath: line].link, l.isBluetooth || !self.blocked else { return }
            self.received(m, from: l, line)
        }
        l.onClose = { [weak self, weak l] why in
            guard let self, l === self[keyPath: line].link else { return }
            self[keyPath: line] = Line()
            print(String(format: "%@ closed at %.2f: %@", l?.isBluetooth == true ? "bluetooth" : "network", self.now, why))
            if l?.isBluetooth == true {
                self.publish { $0.bluetoothReady = false; $0.onBluetoothClosed?() }
            } else {
                self.retryAt = self.now + 2
                self.publish { $0.networkReady = false; $0.lastError = why }
            }
            self.choosePath()
        }
        l.start()
    }

    private func received(_ m: Message, from l: MessageLink, _ line: ReferenceWritableKeyPath<Client, Line>) {
        if case let .pong(t) = m {
            self[keyPath: line].pong = now
            guard l === active else { return }
            let ms = Self.ms(since: t)
            onPong?(ms)
            if t == traced { print(String(format: "switch: Mac mini in control %.1f ms after the push/hotkey (incl. way back)", ms)) }
            else { publish { $0.latencyMs = ms } }
            return
        }
        guard l === active else { return }
        if case let .status(ok) = m { publish { $0.remoteCanInject = ok }; return }
        DispatchQueue.main.async { self.onMessage?(m) }
    }

    private func publish(_ change: @escaping (Client) -> Void) {
        DispatchQueue.main.async { change(self); self.onChange?() }
    }

    // MARK: Testing (used by Bench only)

    /// Pretends the network went dead without touching the real one: nothing goes out or comes in over it.
    private var blocked = false
    var onPong: ((Double) -> Void)?
    func simulateNetworkLoss(_ on: Bool) { queue.async { self.blocked = on } }
}
