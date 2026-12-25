import AppKit
import CoreBluetooth
import KVMCore
import Network

setvbuf(stdout, nil, _IOLBF, 0)
func log(_ s: String) { print("\(ISO8601DateFormatter().string(from: Date())) \(s)") }

/// Listens on the Tailscale address only, accepts one MacBook, replays its input.
final class Server {
    private let settings: Settings
    private let secret: Data
    private let queue = DispatchQueue(label: "macremote.agent", qos: .userInteractive)
    private let injector = Injector()
    private let unlocker = Unlocker()
    private var ticket: UnlockTicket?, unlocking = false
    private let clipboard = ClipboardSync()
    private let advertiser: Advertiser // main thread only
    private var listener: NWListener?
    private var pending: [ObjectIdentifier: MessageLink] = [:]
    /// Authenticated connections. Only `active`, the one the MacBook selected last, may control this Mac.
    private var network: MessageLink?, bluetooth: MessageLink?
    private var active: MessageLink?
    private var lastPing: [ObjectIdentifier: Double] = [:]
    private var controlling = false
    private var trusted = Injector.canInject

    init(settings: Settings, secret: Data) {
        self.settings = settings
        self.secret = secret
        advertiser = Advertiser(uuid: Beacon.uuid(secret: secret))
        injector.onEdgeReturn = { [weak self] r in self?.active?.send(.edgeReturn(ratio: r)) }
    }

    func start() {
        clipboard.send = { [weak self] m, done in
            self?.queue.async { if let a = self?.active { a.send(m, done: done) } else { done(false) } }
        }
        clipboard.start()
        advertiser.onState = { [weak self] s in self?.queue.async { self?.active?.send(.beaconState(s)) } }
        watchScreen()
        advertiser.onChannel = { [weak self] c in self?.queue.async { self?.accept(c) } }
        // Always reachable: the MacBook alone decides which path to use, and if it changes to Bluetooth while the network
        // is down or switched off there would be no other way to tell this Mac. Control still needs the shared key.
        DispatchQueue.main.async { self.advertiser.start() }
        queue.async { self.listen() }
        // Permission can be granted while we run; tell the MacBook as soon as it changes.
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [self] in
            dropSilentLinks()
            screenChanged() // in case a notification was missed
            let ok = Injector.canInject
            guard ok != trusted else { return }
            trusted = ok
            log("accessibility permission: \(ok)")
            active?.send(.status(canInject: ok))
        }
        t.resume()
        timer = t
    }
    private var timer: DispatchSourceTimer?

    // MARK: Screen

    private var screen = ScreenState.current(saver: false, sleeping: false)
    private var saver = false, sleeping = false

    private func watchScreen() {
        func on(_ c: NotificationCenter, _ name: String, _ change: @escaping (Server) -> Void) {
            c.addObserver(forName: .init(name), object: nil, queue: nil) { [weak self] _ in
                guard let self else { return }
                self.queue.async { change(self); self.screenChanged() }
            }
        }
        let w = NSWorkspace.shared.notificationCenter, d = DistributedNotificationCenter.default()
        for n in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification] { on(w, n.rawValue) { _ in } }
        on(w, NSWorkspace.willSleepNotification.rawValue) { $0.sleeping = true }
        on(w, NSWorkspace.didWakeNotification.rawValue) { $0.sleeping = false }
        for n in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] { on(d, n) { _ in } }
        on(d, "com.apple.screensaver.didstart") { $0.saver = true }
        on(d, "com.apple.screensaver.didstop") { $0.saver = false }
    }

    private var locked = Unlocker.locked

    private func screenChanged() {
        if Unlocker.locked != locked { locked.toggle(); active?.send(.locked(locked)) }
        let new = ScreenState.current(saver: saver, sleeping: sleeping), old = screen
        guard new != old else { return }
        screen = new
        log("screen: \(new)")
        active?.send(.screen(new))
        if new.endsControl(after: old) { handBack() }
    }

    /// With nothing to see here the mouse would look lost, so give it back at once.
    private func handBack() {
        guard controlling else { return }
        log("handing control back")
        stopControl()
        active?.send(.handBack)
    }

    // MARK: Unlocking

    private func finishUnlock(_ r: UnlockResult, _ link: MessageLink) {
        unlocking = false
        ticket = nil
        log("unlock: \(r)") // never anything about the password itself
        link.send(.unlockResult(r))
    }

    private func prepareUnlock(_ link: MessageLink) {
        guard !link.isBluetooth, !unlocking else { return link.send(.unlockResult(.notAllowed)) }
        guard Unlocker.locked else { return finishUnlock(.notLocked, link) }
        unlocking = true
        stopControl()
        injector.wakeDisplay()
        injector.nudge()
        unlocker.prepare { [self] problem in
            queue.async { [self] in
                if let problem { return finishUnlock(problem, link) }
                guard link === active else { unlocking = false; return }
                let t = UnlockTicket(now: now)
                ticket = t
                unlocking = false
                link.send(.unlockReady(key: t.publicKey))
            }
        }
    }

    private func unlock(_ sealed: Data, _ link: MessageLink) {
        let password = ticket?.open(sealed, now: now)
        ticket = nil
        guard !link.isBluetooth, !unlocking, let password else { return link.send(.unlockResult(.notAllowed)) }
        unlocking = true
        stopControl()
        unlocker.type(password) { [self] r in queue.async { self.finishUnlock(r, link) } }
    }

    private func setDisplay(on: Bool) {
        if on { injector.wakeDisplay(); return }
        handBack()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["displaysleepnow"] // screen only; the Mac keeps running
        do { try p.run() } catch { log("display off: \(error)") }
    }

    private func listen() {
        let p = secureParameters(secret: secret)
        p.allowLocalEndpointReuse = true
        p.requiredLocalEndpoint = .hostPort(host: .init(settings.host), port: .init(rawValue: settings.port)!)
        do {
            let l = try NWListener(using: p)
            l.stateUpdateHandler = { [weak self] s in
                switch s {
                case .ready: log("listening on \(self?.settings.host ?? ""):\(self?.settings.port ?? 0)")
                case let .failed(e), let .waiting(e): self?.retry("\(e)")
                default: break
                }
            }
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            listener = l
            l.start(queue: queue)
        } catch { retry("\(error)") }
    }

    /// Tailscale may come up after login, so keep trying.
    private func retry(_ why: String) {
        guard listener != nil || active == nil else { return }
        log("listener: \(why); retrying in 5s")
        listener?.stateUpdateHandler = nil
        listener?.cancel()
        listener = nil
        queue.asyncAfter(deadline: .now() + 5) { self.listen() }
    }

    private func accept(_ c: NWConnection) {
        guard case let .hostPort(host, _) = c.endpoint, "\(host)".split(separator: "%").first.map(String.init) == settings.peer,
              waiting(bluetooth: false) < 4 else { log("refused \(c.endpoint)"); c.cancel(); return }
        adopt(Link(c, queue: queue), name: "\(c.endpoint)")
    }

    /// Counted apart, so strangers knocking over Bluetooth cannot keep the MacBook from connecting over the network.
    private func waiting(bluetooth: Bool) -> Int { pending.values.filter { $0.isBluetooth == bluetooth }.count }

    private func accept(_ c: CBL2CAPChannel) {
        let link = BluetoothLink(c, role: .agent, secret: secret, queue: queue)
        guard waiting(bluetooth: true) < 4 else { log("refused bluetooth channel"); link.close("not wanted"); return }
        adopt(link, name: "bluetooth")
    }

    /// Nothing from `link` counts before it is ready, that is, before it proved to know the shared key.
    private func adopt(_ link: MessageLink, name: String) {
        let id = ObjectIdentifier(link)
        pending[id] = link
        link.onReady = { [weak self, weak link] in
            guard let self, let link else { return }
            self.pending[id] = nil
            self.lastPing[id] = self.now
            if link.isBluetooth { self.bluetooth?.close("replaced"); self.bluetooth = link } else { self.network?.close("replaced"); self.network = link }
            log("connected: \(name)")
        }
        link.onMessage = { [weak self, weak link] m in
            guard let self, let link else { return }
            switch m {
            case let .ping(t): self.lastPing[id] = self.now; link.send(.pong(t))
            case .select: self.select(link)
            default: if link === self.active { self.handle(m) }
            }
        }
        link.onClose = { [weak self, weak link] why in
            guard let self else { return }
            self.pending[id] = nil
            self.lastPing[id] = nil
            guard let link else { return }
            if link === self.network { self.network = nil }
            if link === self.bluetooth { self.bluetooth = nil }
            log("disconnected: \(name): \(why)")
            guard link === self.active else { return }
            self.active = nil
            self.stopControl()
            self.clipboard.setConnected(false)
        }
        link.start()
        queue.asyncAfter(deadline: .now() + 5) { [weak self] in self?.pending[id]?.close("handshake timeout") }
    }

    /// The MacBook moved to another path: let go of everything first, it will say again what it wants.
    private func select(_ link: MessageLink) {
        guard link !== active else { return }
        stopControl()
        active = link
        ticket = nil
        log("using \(link.isBluetooth ? "bluetooth" : "network")")
        link.send(.status(canInject: trusted))
        link.send(.screen(screen))
        link.send(.locked(locked))
        DispatchQueue.main.async { self.advertiser.report() }
        link.send(.lan(LanPort.encode(LanPort.local())))
        clipboard.setConnected(false)
        clipboard.setSlow(link.isBluetooth)
        clipboard.setConnected(true)
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    /// If the MacBook vanishes mid-drag, let go of everything after 3 silent seconds.
    private func dropSilentLinks() {
        for link in [network, bluetooth].compactMap({ $0 }) where now - (lastPing[ObjectIdentifier(link)] ?? now) > (link === active ? 3 : 10) {
            link.close("no heartbeat")
        }
    }

    private func stopControl() {
        guard controlling else { return }
        controlling = false
        injector.releaseAll()
    }

    private func handle(_ m: Message) {
        switch m {
        case let .clipboardSync(on): self.clipboard.setEnabled(on)
        case let .clipboard(id, last, data):
            clipboard.receive(id: id, last: last, data: data)
        case let .enter(edge, ratio, feel):
            guard !unlocking else { active?.send(.handBack); return } // nobody else types meanwhile
            let t0 = DispatchTime.now().uptimeNanoseconds
            stopControl()
            controlling = true
            injector.enter(edge: edge, ratio: ratio, feel: feel)
            if screen.isDark { // give the screen a moment to come on, otherwise do not keep the mouse in the dark
                queue.asyncAfter(deadline: .now() + 6) { [weak self] in
                    guard let self, self.controlling else { return }
                    self.screenChanged()
                    if self.screen.isDark { self.handBack() }
                }
            }
            log(String(format: "control on, took %.1f ms", Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6))
        case let .display(on): setDisplay(on: on)
        case .unlockRequest: if let active { prepareUnlock(active) }
        case let .unlock(d): if let active { unlock(d, active) }
        case .leave:
            stopControl()
            clipboard.poll()
        case let .mouse(kind, button, dx, dy, clicks, flags) where controlling:
            injector.mouse(kind: kind, button: button, dx: dx, dy: dy, clicks: clicks, flags: flags)
        case let .key(kind, code, flags, rep) where controlling:
            injector.key(kind: kind, code: code, flags: flags, isRepeat: rep)
        case let .raw(d) where controlling: injector.raw(d)
        default: break
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
do {
    let server = Server(settings: try Settings.load(), secret: try Settings.loadSecret())
    if !Injector.canInject {
        log("waiting for Accessibility permission")
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }
    log("start: private gesture support = \(HIDEvent.available)")
    server.start()
    withExtendedLifetime(server) { app.run() }
} catch {
    log("cannot start: \(error)")
    exit(1)
}
