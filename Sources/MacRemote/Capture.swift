import AppKit
import KVMCore

/// Grabs keyboard, mouse and trackpad on this Mac. The event tap runs on its own thread so a busy
/// UI never delays typing. All state is touched only on that thread, or under `lock`.
final class Capture {
    var send: ((Message) -> Void)?
    /// Callbacks come on the main thread, with the time of the key press or push that caused them.
    var onToggle: ((UInt64) -> Void)?
    var onPanic: (() -> Void)?
    var onEdge: ((Double, UInt64) -> Void)?

    private let lock = NSLock()
    private var router = KeyRouter()
    private var edge = Edge.none
    private var mapGestures = false, fastSpaces = false
    private var push = EdgePush()
    private var tap: CFMachPort?

    func setRemote(_ on: Bool) { lock.withLock { router.setRemote(on); push.block(now: ProcessInfo.processInfo.systemUptime) } }
    func configure(edge: Edge, feel: EdgeFeel, mapGestures: Bool, fastSpaces: Bool) {
        lock.withLock { self.edge = edge; push.feel = feel; self.mapGestures = mapGestures; self.fastSpaces = fastSpaces }
    }
    var anyButtonDown: Bool { lock.withLock { router.anyButtonDown } }
    var anythingHeld: Bool { lock.withLock { router.anythingHeldRemotely } }
    var running: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    func start() -> Bool {
        guard tap == nil else { return true }
        let types: [UInt32] = [1, 2, 3, 4, 5, 6, 7, 10, 11, 12, 25, 26, 27] + Array(RawEvents.allowed)
        let mask = types.reduce(CGEventMask(0)) { $0 | 1 << CGEventMask($1) }
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: { _, type, event, ref in
            let c = Unmanaged<Capture>.fromOpaque(ref!).takeUnretainedValue()
            return c.handle(type, event) ? Unmanaged.passUnretained(event) : nil
        }, userInfo: me) else { return false }
        tap = t
        let thread = Thread {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
            CFRunLoopRun()
        }
        thread.qualityOfService = .userInteractive
        thread.name = "event tap"
        thread.start()
        return true
    }

    /// true = this Mac also gets the event.
    private func handle(_ type: CGEventType, _ e: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            DispatchQueue.main.async { self.onPanic?() } // state may be out of sync: come home
            return true
        }
        lock.lock()
        defer { lock.unlock() }
        let flags = e.flags.rawValue
        switch type {
        case .keyDown, .keyUp, .flagsChanged:
            let kind: KeyKind = type == .keyDown ? .down : type == .keyUp ? .up : .flags
            let code = UInt16(truncatingIfNeeded: e.getIntegerValueField(.keyboardEventKeycode))
            let rep = e.getIntegerValueField(.keyboardEventAutorepeat) != 0
            return apply(router.key(kind, code: code, flags: flags, isRepeat: rep), e) {
                .key(kind: kind, code: code, flags: $0, isRepeat: rep)
            }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp, .otherMouseUp:
            let down = [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(type)
            let button = UInt8(clamping: e.getIntegerValueField(.mouseEventButtonNumber))
            let clicks = UInt8(clamping: e.getIntegerValueField(.mouseEventClickState))
            return apply(router.button(button, down: down, flags: flags), e) {
                .mouse(kind: down ? .down : .up, button: button, dx: 0, dy: 0, clicks: clicks, flags: $0)
            }
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            let dx = e.getDoubleValueField(.mouseEventDeltaX), dy = e.getDoubleValueField(.mouseEventDeltaY)
            if router.isRemote {
                let clicks = UInt8(clamping: e.getIntegerValueField(.mouseEventClickState))
                send?(.mouse(kind: .move, button: 0, dx: dx, dy: dy, clicks: clicks, flags: router.remoteFlags(flags)))
                return false
            }
            if edge != .none { router.anyButtonDown ? push.reset() : checkEdge(e.location, dx, dy) }
            return true
        default:
            guard router.isRemote else { return true }
            if type.rawValue == RawEvents.systemDefined {
                // Only media/brightness/volume keys (subtype 8) belong to the other Mac.
                guard NSEvent(cgEvent: e)?.subtype.rawValue == 8 else { return true }
            }
            if mapGestures, HIDEvent.isDockSwipe(e) { mapped(e); return false }
            if fastSpaces { HIDEvent.speedUpSpaceSwitch(e) }
            e.flags = CGEventFlags(rawValue: router.remoteFlags(flags))
            if let d = e.data { send?(.raw(d as Data)) }
            return false
        }
    }

    private func apply(_ d: KeyRouter.Decision, _ e: CGEvent, _ make: (UInt64) -> Message) -> Bool {
        switch d {
        case .local: return true
        case .swallow: return false
        case let .remote(flags): send?(make(flags)); return false
        case .toggle:
            let t = mach_absolute_time()
            DispatchQueue.main.async { self.onToggle?(t) }
            return false
        case .panic: DispatchQueue.main.async { self.onPanic?() }; return false
        }
    }

    private func checkEdge(_ p: CGPoint, _ dx: Double, _ dy: Double) {
        guard let hit = ScreenLayout.current().push(at: p, dx: dx, dy: dy, edge: edge) else { push.reset(); return }
        if push.push(hit.outward, along: hit.along, now: ProcessInfo.processInfo.systemUptime) {
            let t = mach_absolute_time()
            DispatchQueue.main.async { self.onEdge?(hit.ratio, t) }
        }
    }

    /// Fallback if a future macOS rejects replayed dock swipes: Ctrl+arrow on release.
    private func mapped(_ e: CGEvent) {
        guard e.getIntegerValueField(HIDEvent.phase) == 4, let p = HIDEvent.dockProgress(e), abs(p) > 0.05 else { return }
        let code: UInt16
        switch e.getIntegerValueField(HIDEvent.motion) {
        case 1: code = p < 0 ? 124 : 123
        case 2: code = p > 0 ? 126 : 125
        default: return
        }
        let arrow = KeyRouter.ctrl | 0x1 | KeyRouter.fn | 0x200000
        send?(.key(kind: .flags, code: 59, flags: KeyRouter.ctrl | 0x1, isRepeat: false))
        send?(.key(kind: .down, code: code, flags: arrow, isRepeat: false))
        send?(.key(kind: .up, code: code, flags: arrow, isRepeat: false))
        send?(.key(kind: .flags, code: 59, flags: 0, isRepeat: false))
    }
}
