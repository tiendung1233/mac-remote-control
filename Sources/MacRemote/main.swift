import AppKit
import Carbon.HIToolbox
import CoreBluetooth
import LocalAuthentication
import KVMCore
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let client: Client
    private let capture = Capture()
    private let clipboard = ClipboardSync()
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let defaults = UserDefaults.standard
    private var remote = false
    private var home: CGPoint?
    private var captureOK = false

    private let distance: Distance
    private var miniRadio = RadioState.starting
    private var wasNear = false
    private var lastPath = LinkPath.none
    private var measuring: String?
    private var miniScreen = ScreenState.on
    private var waking: (until: Date, timer: Timer)?
    private var wakeText: String?
    private let vault = PasswordVault()
    private var miniLocked = false
    private let flow = UnlockFlow<Crossing>()
    private var touchID: LAContext?
    private weak var screenItem: NSMenuItem?
    private weak var statusItem: NSMenuItem?
    private weak var distanceItem: NSMenuItem?
    private weak var pathItem: NSMenuItem?, networkItem: NSMenuItem?, bluetoothItem: NSMenuItem?

    init(client: Client, beacon: CBUUID) {
        self.client = client
        distance = Distance(uuid: beacon, reference: UserDefaults.standard.object(forKey: "nearRSSI") as? Double ?? ProximityFilter.defaultReference)
    }

    /// Side of the MacBook where the Mac mini sits. The way back is always the opposite side of the Mac mini.
    private var edge: Edge {
        get { (defaults.object(forKey: "edge") as? Int).flatMap { Edge(rawValue: UInt8(clamping: $0)) } ?? .top }
        set { defaults.set(Int(newValue.rawValue), forKey: "edge") }
    }
    private var mapGestures: Bool {
        get { defaults.bool(forKey: "mapGestures") }
        set { defaults.set(newValue, forKey: "mapGestures") }
    }
    private var fastSpaces: Bool {
        get { defaults.object(forKey: "fastSpaces") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "fastSpaces") }
    }
    private var shareClipboard: Bool {
        get { defaults.object(forKey: "clipboard") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "clipboard") }
    }

    private var autoWake: Bool {
        get { defaults.object(forKey: "autoWake") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "autoWake") }
    }
    private var askTouchID: Bool {
        get { defaults.object(forKey: "askTouchID") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "askTouchID") }
    }
    private var feel: EdgeFeel {
        get { (defaults.object(forKey: "edgeFeel") as? Int).flatMap { EdgeFeel(rawValue: UInt8(clamping: $0)) } ?? .normal }
        set { defaults.set(Int(newValue.rawValue), forKey: "edgeFeel") }
    }
    private var useDistance: Bool {
        get { defaults.object(forKey: "useDistance") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "useDistance") }
    }
    private var useNetwork: Bool {
        get { defaults.object(forKey: "useNetwork") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "useNetwork") }
    }
    /// "fallback" is what this switch was called before the network could be switched off too.
    private var useBluetooth: Bool {
        get { (defaults.object(forKey: "useBluetooth") ?? defaults.object(forKey: "fallback")) as? Bool ?? true }
        set { defaults.set(newValue, forKey: "useBluetooth") }
    }
    private var allOff: Bool { !useNetwork && !useBluetooth }

    /// Measuring distance keeps its own Bluetooth connection, whether or not Bluetooth also carries input.
    private func updateRadio() {
        distance.wantsChannel = useBluetooth
        useDistance || useBluetooth ? distance.start() : distance.stop()
    }
    private func pathsChanged() {
        // Come home first if nothing that works is left; otherwise control moves to the other path by itself.
        if remote, !(useNetwork && client.networkReady), !(useBluetooth && client.bluetoothReady) { leave() }
        client.setPaths(network: useNetwork, bluetooth: useBluetooth)
        updateRadio()
        if allOff { stopWaking(nil); stopUnlock() }
        applySettings()
        refresh()
    }
    private var calibrated: Bool { defaults.object(forKey: "nearRSSI") != nil }

    func applicationDidFinishLaunching(_: Notification) {
        Cursor.prepare()
        item.menu = NSMenu()
        item.menu?.delegate = self
        capture.send = { [client] in client.send($0) }
        capture.onToggle = { [weak self] t in self.map { $0.remote ? $0.leave() : $0.enter(at: t) } }
        capture.onPanic = { [weak self] in self?.stopUnlock(); self?.leave() }
        capture.onEdge = { [weak self] r, t in self?.enter(through: r, at: t) }
        prepareUnlockFlow()
        client.onChange = { [weak self] in
            guard let self else { return }
            if self.remote, !self.client.connected || !self.client.remoteCanInject { self.leave() }
            if self.remote, IsSecureEventInputEnabled() { self.leave(); self.alertText = Self.secureInputText }
            if self.client.path != self.lastPath {
                if self.lastPath == .none { self.miniRadio = .starting }
                self.lastPath = self.client.path
                self.clipboard.setConnected(false)
                self.clipboard.setSlow(self.client.path == .bluetooth)
                self.clipboard.setConnected(self.client.connected)
                if self.client.connected { self.wakeSucceeded() }
                self.client.send(.clipboardSync(self.shareClipboard))
            }
            self.refresh()
        }
        clipboard.setEnabled(shareClipboard)
        clipboard.send = { [client] in client.send($0, done: $1) }
        clipboard.start()
        client.onMessage = { [weak self] m in
            guard let self else { return }
            switch m {
            case let .edgeReturn(r) where self.remote: self.leave(ratio: r)
            case let .locked(on): self.miniLocked = on; self.refresh()
            case let .screen(s):
                self.miniScreen = s
                if !s.isDark { self.wakeText = nil }
                self.applySettings()
                self.refresh()
            case .handBack: self.leave()
            case let .unlockReady(key): self.flow.ready(key: key)
            case let .unlockResult(r): self.unlockEnded(r)
            case let .lan(d): self.learned(d)
            case let .beaconState(s):
                if s == .ready, self.miniRadio != .ready { self.distance.restart() }
                self.miniRadio = s
                self.distanceChanged()
            case let .clipboard(id, last, data): self.clipboard.receive(id: id, last: last, data: data)
            default: break
            }
        }
        for n in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.stopUnlock(); self?.leave() }
        }
        // On the lock screen macOS hides key presses from us, so hand everything back first.
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in self?.stopUnlock(); self?.leave() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.distance.restart() }
        distance.onChange = { [weak self] in self?.distanceChanged() }
        distance.onChannel = { [client] in client.attach($0) }
        client.onBluetoothClosed = { [weak self] in self?.distance.channelClosed() }
        client.anythingHeld = { [capture] in capture.anythingHeld }
        pathsChanged()
        if !AXIsProcessTrusted() {
            AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        }
        startCapture()
        client.start()
        refresh()
    }

    func applicationWillTerminate(_: Notification) { leave() }

    /// The tap can only be created once Accessibility is granted; poll until then.
    private func startCapture() {
        captureOK = AXIsProcessTrusted() && capture.start()
        refresh()
        if !captureOK { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.startCapture() } }
    }

    private var near: ProximityFilter.State { miniRadio == .ready ? distance.state : .unknown }
    /// Pushing through the edge works only nearby (unless that condition is switched off); the hotkey always works.
    private var edgeActive: Bool { !allOff && edge != .none && (!useDistance || near == .near) && (autoWake || !miniScreen.isDark) }

    private func applySettings() { capture.configure(edge: edgeActive ? edge : .none, feel: miniScreen.isDark ? .firm : feel, mapGestures: mapGestures, fastSpaces: fastSpaces) }

    private func distanceChanged() {
        // Only a real "walked away" brings the mouse home; losing Bluetooth does not interrupt work.
        if useDistance, wasNear, near == .far, remote { leave() }
        if near != .unknown { wasNear = near == .near }
        applySettings()
        refresh()
    }

    /// `through`: position along the edge the mouse was pushed through; nil when started by hotkey or menu.
    private func enter(through ratio: Double? = nil, at time: UInt64 = mach_absolute_time()) {
        let byHand = ratio == nil
        if ScreenState.sessionLocked { return } // whoever is at a locked MacBook must not reach the Mac mini
        if allOff { if byHand { NSSound.beep() }; return }
        if flow.busy { if byHand { flow.hotkey(Crossing(ratio: nil, time: time)) }; return } // pushing the edge meanwhile does nothing
        if !remote, !client.connected, autoWake, byHand || miniScreen == .sleeping { wake(); return }
        if !remote, miniScreen.isDark, !autoWake {
            NSSound.beep()
            wakeText = "Màn hình Mac mini đang tắt. Bấm \"Đánh thức Mac mini\" trước"
            refresh()
            return
        }
        guard !remote, captureOK, client.connected, client.remoteCanInject, !capture.anyButtonDown else {
            if byHand { NSSound.beep() }
            return
        }
        // While a password field has focus macOS hides all key presses from us, so typing would stay here.
        if IsSecureEventInputEnabled() {
            if byHand { NSSound.beep() }
            alertText = Self.secureInputText
            refresh()
            return
        }
        alertText = nil
        wakeText = nil
        let crossing = Crossing(ratio: ratio, time: time)
        if flow.shouldAsk(possible: canAskTouchID) { flow.begin(crossing) } else { cross(crossing) }
    }

    /// The switch itself, all questions answered.
    private func cross(_ c: Crossing, attempt: Int = 0) {
        guard !ScreenState.sessionLocked, !remote, captureOK, client.connected, client.remoteCanInject else { return refresh() }
        // The Touch ID prompt may still be closing and hold back the keyboard, or the click on its button is not over yet.
        if IsSecureEventInputEnabled() || capture.anyButtonDown {
            guard attempt < 20 else { if IsSecureEventInputEnabled() { alertText = Self.secureInputText }; return refresh() }
            let mine = stops
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { if !self.flow.busy, self.stops == mine { self.cross(c, attempt: attempt + 1) } }
            return
        }
        remote = true
        home = CGEvent(source: nil)?.location
        client.send(.enter(edge: edge, ratio: c.ratio ?? -1, feel: feel))
        capture.setRemote(true)
        client.traceSwitch(c.time)
        Cursor.grab()
        clipboard.poll()
        refresh()
    }
    private var alertText: String?
    private static let secureInputText = "Một ô mật khẩu đang mở trên MacBook. Bấm ra chỗ khác rồi thử lại."

    private func leave(ratio: Double? = nil) {
        guard remote else { return }
        remote = false
        capture.setRemote(false)
        client.send(.leave)
        let p = ratio.flatMap { ScreenLayout.current().arrival(edge: edge, ratio: $0) } ?? home
        Cursor.release(to: p)
        refresh()
    }

    // MARK: Waking the Mac mini

    /// Connected: only the screen is off, the agent switches it on. Not connected: it may be asleep, so call it
    /// over the local network until it answers.
    @objc private func wake() {
        guard !allOff else { return } // no way to see whether it woke up
        if client.connected { wakeText = nil; client.send(.display(on: true)); refresh(); return }
        guard waking == nil else { return }
        guard let mini = defaults.data(forKey: "miniLan").flatMap(LanPort.decode) else { return wakeFailed("Chưa biết địa chỉ Mac mini, cần nối được một lần trước") }
        guard !WakeOnLan.routes(from: LanPort.local(), to: mini).isEmpty else {
            return wakeFailed("Không đánh thức được: hai máy không cùng mạng LAN")
        }
        wakeText = "Đang gọi Mac mini dậy…"
        let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in self?.callMini(mini) }
        RunLoop.main.add(t, forMode: .common)
        waking = (Date(timeIntervalSinceNow: 60), t)
        callMini(mini)
        refresh()
    }

    private func learned(_ d: Data) {
        guard let mini = LanPort.decode(d), !mini.isEmpty else { return }
        defaults.set(d, forKey: "miniLan")
        // One packet while it is awake (no effect there) makes macOS ask for local network access now,
        // instead of at the moment the Mac mini is asleep and has to be woken.
        guard !defaults.bool(forKey: "lanAsked") else { return }
        for r in WakeOnLan.routes(from: LanPort.local(), to: mini) {
            defaults.set(true, forKey: "lanAsked")
            print("first wake packet: \(WakeOnLan.send(mac: r.mac, from: r.from) ?? "sent")")
        }
    }

    private func callMini(_ mini: [LanPort]) {
        guard let waking else { return }
        guard Date() < waking.until else { return wakeFailed("Mac mini không trả lời sau 1 phút (có thể đã tắt hẳn hoặc mất mạng)") }
        let errors = WakeOnLan.routes(from: LanPort.local(), to: mini).map { WakeOnLan.send(mac: $0.mac, from: $0.from) }
        if !errors.contains(nil) {
            print("wake packet: \(errors.first.flatMap { $0 } ?? "no shared network")")
            wakeText = "Chưa gửi được gói đánh thức. Kiểm tra quyền Mạng cục bộ của MacRemote"
            refresh()
        }
    }

    private func wakeFailed(_ why: String) {
        stopWaking(why)
        NSSound.beep()
        refresh()
    }

    private func stopWaking(_ text: String?) {
        waking?.timer.invalidate()
        waking = nil
        wakeText = text
    }

    private func wakeSucceeded() {
        wakeText = nil
        guard let w = waking else { return }
        w.timer.invalidate()
        waking = nil
        client.send(.display(on: true))
    }

    @objc private func displayOff() { leave(); wakeText = nil; client.send(.display(on: false)) }
    @objc private func flipAutoWake() { autoWake.toggle(); applySettings(); refresh() }

    private var screenText: String {
        if let wakeText { return wakeText }
        if allOff { return "Mac mini: không rõ, đã tắt cả hai đường" }
        if !client.connected { return miniScreen == .sleeping ? "Mac mini đang ngủ" : "Mac mini: không rõ, chưa nối được" }
        switch miniScreen {
        case .on: return "Màn hình Mac mini: đang bật"
        case .locked: return "Màn hình Mac mini: đang khoá"
        case .saver: return "Màn hình Mac mini: đang chạy màn hình chờ"
        case .off: return "Màn hình Mac mini: đang tắt"
        case .sleeping: return "Mac mini đang ngủ"
        }
    }

    // MARK: Unlocking the Mac mini

    private struct Crossing { var ratio: Double?, time: UInt64 }

    private func prepareUnlockFlow() {
        flow.ask = { [unowned self] answer in
            let context = LAContext()
            touchID = context
            guard let access = try? PasswordVault.access() else { return answer(.dropped) }
            context.evaluateAccessControl(access, operation: .useKeyKeyExchange, localizedReason: "mở khoá Mac mini") { ok, error in
                let code = (error as? LAError)?.code
                DispatchQueue.main.async { answer(ok ? .approved : [.systemCancel, .appCancel, .invalidContext, .notInteractive].contains(code) ? .dropped : .declined) }
            }
        }
        flow.stopAsking = { [unowned self] in endTouchID() }
        flow.request = { [unowned self] in
            refresh()
            client.sendOverNetwork(.unlockRequest) { if !$0 { self.flow.failed("Mất kết nối mạng tới Mac mini.") } }
        }
        flow.sendPassword = { [unowned self] key in sendPassword(key) }
        flow.cross = { [unowned self] c in cross(c) }
        flow.tell = { [unowned self] why, over in
            endTouchID()
            // Control is over there, so a dialog here could not be answered: say it in the menu and beside the icon.
            guard over else { return tell("Chưa mở khoá được Mac mini", why) }
            wakeText = "Chưa mở khoá được: \(why)"
            item.button?.title = " chưa mở khoá"
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { self.item.button?.title = "" }
            refresh()
        }
    }

    private func endTouchID() { touchID?.invalidate(); touchID = nil }

    /// Whether switching over now should offer Touch ID first. Every condition missing means: switch as usual.
    private var canAskTouchID: Bool {
        askTouchID && miniLocked && client.path == .network && vault.exists
            && ScreenState.current(saver: false, sleeping: false) == .on
            && LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    @objc private func unlockMini() {
        guard !flow.busy else { return }
        guard vault.exists else { return savePassword() }
        guard client.path == .network else { return tell("Cần nối qua Mạng để mở khoá", "Mật khẩu không được gửi qua Bluetooth. Bật \"Mạng (Tailscale)\" rồi thử lại.") }
        leave()
        flow.begin(nil)
    }

    private func sendPassword(_ key: Data) {
        guard let context = touchID else { return flow.failed("Touch ID chưa xác nhận.") }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            var sealed: Data?
            do {
                var password = try vault.load(context)
                defer { password.wipe() }
                sealed = try UnlockCrypto.seal(password, for: key)
            } catch {}
            DispatchQueue.main.async { [self] in
                guard touchID === context else { return } // stopped meanwhile: do not send
                endTouchID()
                guard let sealed else { return flow.failed("Không đọc được mật khẩu đã lưu. Nếu vừa đổi vân tay trên MacBook thì cần lưu lại mật khẩu.") }
                client.sendOverNetwork(.unlock(sealed)) { if !$0 { self.flow.failed("Mất kết nối mạng tới Mac mini.") } }
            }
        }
    }

    private func unlockEnded(_ r: UnlockResult) {
        endTouchID()
        switch r {
        case .unlocked: miniLocked = false; flow.unlocked()
        case .stillLocked: flow.failed("Đã nhập một lần nhưng máy vẫn khoá. App không tự thử lại. Kiểm tra lại mật khẩu đã lưu, rồi mở khoá bằng tay.")
        case .notLocked: miniLocked = false; flow.alreadyOpen("Mac mini đang không khoá, nên app không gõ gì.")
        case .noField: flow.failed("Không thấy ô mật khẩu trên màn hình khoá. App chưa gõ gì.")
        case .fieldInUse: flow.failed("Ô mật khẩu trên Mac mini đang có sẵn chữ. Xoá đi rồi thử lại. App chưa gõ gì.")
        case .notAllowed: flow.failed("Mac mini từ chối yêu cầu. App chưa gõ gì.")
        case .typingFailed: flow.failed("Mật khẩu không vào đủ ký tự nên app đã dừng, chưa bấm Return.")
        case .rehearsed: flow.failed("Agent đang ở chế độ chạy thử.")
        }
    }

    private var stops = 0 // also ends a switch that is still waiting for the keyboard
    private func stopUnlock() { stops += 1; endTouchID(); flow.abort() }
    @objc private func flipAskTouchID() { askTouchID.toggle() }

    @objc private func savePassword() {
        let first = NSSecureTextField(frame: NSRect(x: 0, y: 32, width: 260, height: 24)), second = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        first.placeholderString = "Mật khẩu đăng nhập Mac mini"
        second.placeholderString = "Nhập lại"
        first.nextKeyView = second
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 56))
        box.addSubview(first)
        box.addSubview(second)
        let a = NSAlert()
        a.messageText = "Lưu mật khẩu Mac mini"
        a.informativeText = "Chỉ lưu trên MacBook này, đã mã hoá, chỉ mở được bằng Touch ID. Đổi vân tay trên MacBook thì phải lưu lại."
        a.accessoryView = box
        a.addButton(withTitle: "Lưu")
        a.addButton(withTitle: "Huỷ")
        a.window.initialFirstResponder = first
        leave()
        NSApp.activate(ignoringOtherApps: true)
        let answer = a.runModal()
        var password = Data(first.stringValue.utf8), again = Data(second.stringValue.utf8)
        first.stringValue = ""
        second.stringValue = ""
        defer { password.wipe(); again.wipe() }
        guard answer == .alertFirstButtonReturn else { return }
        guard password == again else { return tell("Hai lần nhập không giống nhau", "Chưa lưu gì. Hãy thử lại.") }
        guard UnlockCrypto.isTypable(password) else { return tell("Mật khẩu trống hoặc có ký tự không gõ được", "Chưa lưu gì.") }
        do { try vault.save(password); tell("Đã lưu mật khẩu", "Bấm \"Mở khoá Mac mini\" trong menu khi máy đang khoá.") }
        catch { tell("Chưa lưu được mật khẩu", "\(error)") }
    }

    @objc private func deletePassword() {
        do { try vault.delete(); tell("Đã xoá mật khẩu đã lưu", "") } catch { tell("Chưa xoá được", "\(error)") }
    }

    private func tell(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    private func addUnlockItems(_ menu: NSMenu) {
        let saved = vault.exists
        if saved, client.path == .network, miniLocked, !flow.busy { add(menu, "Mở khoá Mac mini (Touch ID)", #selector(unlockMini)) }
        else {
            let why = !saved ? "chưa lưu mật khẩu" : flow.busy ? "đang mở…" : client.path != .network ? "cần nối qua Mạng" : "máy đang không khoá"
            menu.addItem(withTitle: "Mở khoá Mac mini (\(why))", action: nil, keyEquivalent: "")
        }
        add(menu, "Tự hỏi Touch ID khi chuyển sang máy đang khoá", #selector(flipAskTouchID)).state = askTouchID ? .on : .off
        add(menu, saved ? "Đổi mật khẩu Mac mini đã lưu…" : "Lưu mật khẩu Mac mini…", #selector(savePassword))
        if saved { add(menu, "Xoá mật khẩu Mac mini đã lưu", #selector(deletePassword)) }
    }

    // MARK: Menu

    private var statusText: String {
        if let alertText { return alertText }
        if !captureOK { return "Thiếu quyền Trợ năng trên MacBook" }
        if allOff { return "Đã tắt cả hai đường" }
        if !client.connected { return "Chưa nối được Mac mini" }
        if !client.remoteCanInject { return "Thiếu quyền Trợ năng trên Mac mini" }
        return remote ? "Đang điều khiển Mac mini" : "Sẵn sàng"
    }

    private func refresh() {
        let ok = captureOK && client.connected && client.remoteCanInject
        let name = remote ? "macmini.fill" : ok ? "laptopcomputer" : "exclamationmark.triangle"
        item.button?.image = NSImage(systemSymbolName: name, accessibilityDescription: statusText)
        item.button?.toolTip = statusText
        statusItem?.title = statusText
        distanceItem?.title = distanceText
        pathItem?.title = pathText
        networkItem?.title = networkText
        bluetoothItem?.title = bluetoothText
        screenItem?.title = screenText
    }

    private var pathText: String {
        let ms = client.latencyMs.map { String(format: ", khứ hồi %.0f ms", max(1, $0)) } ?? ""
        switch client.path {
        case .network: return "Đường truyền: đang dùng Mạng\(ms)"
        case .bluetooth: return "Đường truyền: đang dùng Bluetooth\(ms)"
        case .none: return allOff ? "Đường truyền: đã tắt cả hai đường" : "Đường truyền: chưa nối"
        }
    }
    private var networkText: String {
        "Mạng (Tailscale): " + (!useNetwork ? "tắt" : client.networkReady ? "đã nối" : "đang tìm…")
    }
    private var bluetoothText: String {
        if !useBluetooth { return "Bluetooth: tắt" + (useDistance ? " (vẫn dùng để đo khoảng cách)" : "") }
        if client.bluetoothReady { return "Bluetooth: đã nối" }
        if distance.radio == .denied { return "Bluetooth: không có quyền trên MacBook" }
        if let p = radioProblem(distance.radio, on: "MacBook") { return "Bluetooth: \(p)" }
        if client.connected, let p = radioProblem(miniRadio, on: "Mac mini") { return "Bluetooth: \(p)" }
        return "Bluetooth: đang tìm…"
    }

    private static func name(_ e: Edge) -> String {
        switch e {
        case .top: return "mép trên"
        case .bottom: return "mép dưới"
        case .left: return "mép trái"
        case .right: return "mép phải"
        case .none: return "tắt"
        }
    }

    private func radioProblem(_ r: RadioState, on mac: String) -> String? {
        switch r {
        case .ready: return nil
        case .starting: return "đang khởi động Bluetooth trên \(mac)…"
        case .off: return "Bluetooth trên \(mac) đang tắt"
        case .denied: return "\(mac) chưa cho phép Bluetooth"
        case .waitingForPermission: return "cần bấm Cho phép Bluetooth trên \(mac)"
        case .unsupported: return "không dùng được Bluetooth trên \(mac)"
        }
    }

    private var distanceText: String {
        if let measuring { return measuring }
        guard useDistance else { return "Khoảng cách: không xét, mép luôn bật" }
        let off = edge == .none ? "" : ". Mép đang tắt"
        if let p = radioProblem(distance.radio, on: "MacBook") { return "Khoảng cách: \(p)\(off)" }
        guard client.connected else { return "Khoảng cách: chờ nối Mac mini" }
        if let p = radioProblem(miniRadio, on: "Mac mini") { return "Khoảng cách: \(p)\(off)" }
        let about = distance.filter.metres.map { String(format: ", ước chừng %.1f m", $0) } ?? ""
        let level = distance.filter.level.map { String(format: " (%.0f dBm)", $0) } ?? ""
        switch near {
        case .near: return "Khoảng cách: gần\(about)\(level)"
        case .far: return "Khoảng cách: xa\(about)\(level)\(off)"
        case .unknown: return "Khoảng cách: đang đo…"
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        statusItem = menu.addItem(withTitle: statusText, action: nil, keyEquivalent: "")
        if !captureOK { add(menu, "Mở cài đặt Trợ năng…", #selector(openAccessibility)) }
        menu.addItem(.separator())
        add(menu, remote ? "Quay lại MacBook (⌃⌥M)" : "Điều khiển Mac mini (⌃⌥M)", #selector(toggle))
        menu.addItem(.separator())
        pathItem = menu.addItem(withTitle: pathText, action: nil, keyEquivalent: "")
        networkItem = add(menu, networkText, #selector(flipNetwork))
        networkItem?.state = useNetwork ? .on : .off
        bluetoothItem = add(menu, bluetoothText, #selector(flipBluetooth))
        bluetoothItem?.state = useBluetooth ? .on : .off
        if useBluetooth, distance.radio == .denied { add(menu, "Mở cài đặt Bluetooth trên MacBook…", #selector(openBluetooth)) }
        menu.addItem(.separator())
        screenItem = menu.addItem(withTitle: screenText, action: nil, keyEquivalent: "")
        if allOff { menu.addItem(withTitle: "Đánh thức Mac mini (cần bật ít nhất một đường)", action: nil, keyEquivalent: "") }
        else { add(menu, "Đánh thức Mac mini", #selector(wake)) }
        addUnlockItems(menu)
        if client.connected, !miniScreen.isDark { add(menu, "Tắt màn hình Mac mini (máy vẫn chạy)", #selector(displayOff)) }
        add(menu, "Tự đánh thức khi chuyển sang Mac mini", #selector(flipAutoWake)).state = autoWake ? .on : .off
        menu.addItem(.separator())

        let sub = NSMenu()
        for (e, title) in [(Edge.top, "Mép trên"), (.bottom, "Mép dưới"), (.left, "Mép trái"), (.right, "Mép phải"), (.none, "Tắt")] {
            let i = add(sub, title, #selector(pickEdge(_:)))
            i.tag = Int(e.rawValue)
            i.state = e == edge ? .on : .off
            i.image = EdgePicture.image(e)
        }
        sub.addItem(.separator())
        sub.addItem(withTitle: "Khung rỗng: MacBook. Khung đặc: Mac mini", action: nil, keyEquivalent: "")
        let feelMenu = NSMenu()
        for (f, title) in [(EdgeFeel.quick, "Nhẹ, chuyển nhanh nhất"), (.normal, "Vừa"), (.firm, "Mạnh, ít nhầm nhất")] {
            let i = add(feelMenu, title, #selector(pickFeel(_:)))
            i.tag = Int(f.rawValue)
            i.state = f == feel ? .on : .off
        }
        let parent = menu.addItem(withTitle: "Đẩy chuột để chuyển máy: \(Self.name(edge))", action: nil, keyEquivalent: "")
        parent.submenu = sub
        parent.image = EdgePicture.image(edge)
        if edge != .none {
            menu.addItem(withTitle: "Lực đẩy vào mép", action: nil, keyEquivalent: "").submenu = feelMenu
            menu.addItem(withTitle: "Sang Mac mini: \(Self.name(edge)) · Quay về: \(Self.name(edge.opposite))", action: nil, keyEquivalent: "")
        }

        add(menu, "Chỉ chuyển bằng mép khi ở gần (khoảng 2 m)", #selector(flipDistance)).state = useDistance ? .on : .off
        distanceItem = menu.addItem(withTitle: distanceText, action: nil, keyEquivalent: "")
        if useDistance {
            if distance.radio == .ready, miniRadio == .ready {
                add(menu, calibrated ? "Đặt lại khoảng cách tại đây" : "Đặt khoảng cách tại đây (chưa chỉnh)", #selector(calibrate))
            }
            if distance.radio == .denied, !useBluetooth { add(menu, "Mở cài đặt Bluetooth trên MacBook…", #selector(openBluetooth)) }
        }
        menu.addItem(.separator())
        add(menu, "Copy máy này, dán máy kia", #selector(flipClipboard)).state = shareClipboard ? .on : .off
        add(menu, "Đổi Space nhanh trên Mac mini", #selector(flipFast)).state = fastSpaces ? .on : .off
        add(menu, "Đổi vuốt 3 ngón thành phím tắt (dự phòng)", #selector(flipMap)).state = mapGestures ? .on : .off
        add(menu, "Mở khi đăng nhập", #selector(flipLogin)).state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator())
        menu.addItem(withTitle: "Thoát khẩn cấp: ⌃⌥⌘Esc", action: nil, keyEquivalent: "")
        add(menu, "Tắt MacRemote", #selector(quit))
    }

    @discardableResult
    private func add(_ m: NSMenu, _ title: String, _ sel: Selector) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        i.target = self
        m.addItem(i)
        return i
    }

    @objc private func toggle() { remote ? leave() : enter() }
    @objc private func pickEdge(_ i: NSMenuItem) { leave(); edge = Edge(rawValue: UInt8(i.tag)) ?? .none; applySettings(); refresh() }
    @objc private func pickFeel(_ i: NSMenuItem) { feel = EdgeFeel(rawValue: UInt8(i.tag)) ?? .normal; applySettings() }
    @objc private func flipClipboard() {
        shareClipboard.toggle()
        clipboard.setEnabled(shareClipboard)
        client.send(.clipboardSync(shareClipboard))
    }
    @objc private func flipFast() { fastSpaces.toggle(); applySettings() }
    @objc private func flipMap() { mapGestures.toggle(); applySettings() }
    @objc private func flipLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch { NSAlert(error: error).runModal() }
    }
    @objc private func flipDistance() {
        useDistance.toggle()
        wasNear = false
        updateRadio()
        distanceChanged()
    }
    @objc private func flipNetwork() { useNetwork.toggle(); pathsChanged() }
    @objc private func flipBluetooth() { useBluetooth.toggle(); pathsChanged() }
    @objc private func calibrate() {
        measuring = "Đang đo khoảng cách, giữ yên MacBook 8 giây…"
        item.button?.title = " đo…"
        refresh()
        distance.calibrate { [self] result in
            item.button?.title = result == nil ? " chưa đo được" : " ✓ đã đặt"
            if let result {
                defaults.set(result.level, forKey: "nearRSSI")
                print("calibrated: \(result)")
            }
            measuring = nil
            distanceChanged()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.item.button?.title = "" }
        }
    }
    @objc private func openBluetooth() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")!)
    }
    @objc private func openAccessibility() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc private func quit() { NSApp.terminate(nil) }
}

setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
do {
    let secret = try Settings.loadSecret()
    let client = Client(settings: try Settings.load(), secret: secret)
    if CommandLine.arguments.contains("--check-password") { // is the saved one still readable by this version, and only with a finger?
        let v = PasswordVault(), c = LAContext()
        c.interactionNotAllowed = true
        do { _ = try v.load(c); print("opened without Touch ID") } catch { print("saved:", v.exists, "result:", error) }
        exit(0)
    }
    if CommandLine.arguments.contains("--bench") { Bench.run(client, beacon: Beacon.uuid(secret: secret)) }
    let delegate = AppDelegate(client: client, beacon: Beacon.uuid(secret: secret))
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
} catch {
    let a = NSAlert()
    a.messageText = "MacRemote chưa được cài đặt đúng"
    a.informativeText = "Hãy chạy scripts/install.sh. Lỗi: \(error)"
    a.runModal()
}
