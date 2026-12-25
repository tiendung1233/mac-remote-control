import AppKit
import IOKit.pwr_mgt
import KVMCore

/// Replays input on this Mac. Used from a single serial queue.
final class Injector {
    var onEdgeReturn: ((Double) -> Void)?
    private let source = CGEventSource(stateID: .hidSystemState)
    private var position = CGPoint.zero
    private var lastMouse = 0.0
    private var keys = Set<UInt16>()
    private var buttons = Set<UInt8>()
    private var openDockSwipe: Data?
    private var returnEdge = Edge.none
    private var push = EdgePush()
    private var assertion = IOPMAssertionID(0)
    private var lastWake = 0.0

    init() { source?.localEventsSuppressionInterval = 0 }

    static var canInject: Bool { AXIsProcessTrusted() }

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    /// Switches the screen on.
    func wakeDisplay() {
        lastWake = now
        IOPMAssertionDeclareUserActivity("MacRemote" as CFString, kIOPMUserActiveLocal, &assertion)
    }

    /// A tiny movement on the spot ends a running screen saver.
    func nudge() {
        position = CGEvent(source: nil)?.location ?? position
        postMouse(.mouseMoved, button: 0, dx: 1, dy: 0, clicks: 0, flags: 0)
    }

    /// Remote input keeps the screen from dimming, but must not switch it back on right after it was switched off.
    private func stayAwake() {
        if now - lastWake > 20, CGDisplayIsAsleep(CGMainDisplayID()) == 0 { wakeDisplay() }
    }

    func enter(edge: Edge, ratio: Double, feel: EdgeFeel) {
        wakeDisplay()
        position = CGEvent(source: nil)?.location ?? .zero
        lastMouse = now
        returnEdge = edge.opposite
        push.feel = feel
        push.block(now: now)
        guard ratio >= 0, let p = ScreenLayout.current().arrival(edge: returnEdge, ratio: ratio) else { return }
        position = p
        postMouse(.mouseMoved, button: 0, dx: 0, dy: 0, clicks: 0, flags: 0)
    }

    func mouse(kind: MouseKind, button: UInt8, dx: Double, dy: Double, clicks: UInt8, flags: UInt64) {
        stayAwake()
        // Someone may also be using the mouse plugged into this Mac: pick up where it left the cursor.
        if now - lastMouse > 0.25, let p = CGEvent(source: nil)?.location { position = p }
        lastMouse = now
        switch kind {
        case .move:
            move(dx: dx, dy: dy)
            let held = buttons.min()
            postMouse(held.map(dragType) ?? .mouseMoved, button: held ?? 0, dx: dx, dy: dy, clicks: clicks, flags: flags)
        case .down:
            buttons.insert(button)
            postMouse(button == 0 ? .leftMouseDown : button == 1 ? .rightMouseDown : .otherMouseDown,
                      button: button, dx: 0, dy: 0, clicks: clicks, flags: flags)
        case .up:
            guard buttons.remove(button) != nil else { return } // already let go, e.g. when the path changed
            postMouse(button == 0 ? .leftMouseUp : button == 1 ? .rightMouseUp : .otherMouseUp,
                      button: button, dx: 0, dy: 0, clicks: clicks, flags: flags)
        }
    }

    private func dragType(_ b: UInt8) -> CGEventType {
        b == 0 ? .leftMouseDragged : b == 1 ? .rightMouseDragged : .otherMouseDragged
    }

    private func move(dx: Double, dy: Double) {
        let layout = ScreenLayout.current(), all = layout.screens
        guard let home = all.first(where: { $0.contains(position) }) ?? all.first else { return }
        let want = CGPoint(x: position.x + dx, y: position.y + dy)
        if all.contains(where: { $0.contains(want) }) { position = want; push.reset(); return }
        position = CGPoint(x: min(max(want.x, home.minX), home.maxX - 1), y: min(max(want.y, home.minY), home.maxY - 1))
        guard returnEdge != .none, buttons.isEmpty else { push.reset(); return }
        // Only what goes past the edge counts as pushing.
        let horizontal = returnEdge == .top || returnEdge == .bottom
        let px = horizontal ? dx : want.x - position.x, py = horizontal ? want.y - position.y : dy
        guard let hit = layout.push(at: position, dx: px, dy: py, edge: returnEdge) else { push.reset(); return }
        if push.push(hit.outward, along: hit.along, now: now) { onEdgeReturn?(hit.ratio) }
    }

    private func postMouse(_ type: CGEventType, button: UInt8, dx: Double, dy: Double, clicks: UInt8, flags: UInt64) {
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: position,
                              mouseButton: CGMouseButton(rawValue: UInt32(button)) ?? .center) else { return }
        e.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
        e.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        e.setDoubleValueField(.mouseEventDeltaX, value: dx)
        e.setDoubleValueField(.mouseEventDeltaY, value: dy)
        e.flags = CGEventFlags(rawValue: flags)
        e.post(tap: .cghidEventTap)
    }

    func key(kind: KeyKind, code: UInt16, flags: UInt64, isRepeat: Bool) {
        stayAwake()
        var down = kind == .down
        if kind == .flags { down = KeyRouter.modifiers[code].map { flags & $0.device != 0 } ?? false }
        if down { keys.insert(code) } else if keys.remove(code) == nil, kind == .up { return }
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        if kind == .flags { e.type = .flagsChanged }
        e.flags = CGEventFlags(rawValue: flags)
        if isRepeat { e.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        e.post(tap: .cghidEventTap)
    }

    func raw(_ data: Data) {
        guard data.count < 65536, let e = CGEvent(withDataAllocator: nil, data: data as CFData),
              RawEvents.allowed.contains(e.type.rawValue) else { return }
        stayAwake()
        var openExpose = false
        if HIDEvent.isDockSwipe(e) {
            let p = e.getIntegerValueField(HIDEvent.phase)
            if e.getIntegerValueField(HIDEvent.motion) == 2 {
                switch expose(phase: p, progress: HIDEvent.dockProgress(e) ?? 0) {
                case .pass: break
                case .drop: return
                case .toggle: openExpose = true
                }
            }
            openDockSwipe = p == 4 || p == 8 ? nil : data
        }
        defer { if openExpose { pressExposeKey() } }
        HIDEvent.retime(e)
        e.location = now - lastMouse > 0.25 ? (CGEvent(source: nil)?.location ?? position) : position
        e.post(tap: .cgSessionEventTap)
    }

    // MARK: App Exposé
    // Dock ignores the three-finger swipe down unless "App Exposé" is switched on in Trackpad settings, which a Mac
    // without a trackpad does not even show. In that case press Ctrl+Down (the system shortcut) instead.

    private enum ExposeStep { case pass, drop, toggle }
    private var overlayAtStart = false, exposeOpen = false, closingExpose = false

    private func expose(phase: Int64, progress: Double) -> ExposeStep {
        if phase == 1 {
            overlayAtStart = overlayVisible()
            if !overlayAtStart { exposeOpen = false }
            closingExpose = exposeOpen && progress > 0
        }
        if closingExpose { // swipe up closes the App Exposé we opened
            guard phase == 4 || phase == 8 else { return .drop }
            closingExpose = false
            if phase == 4 { exposeOpen = false; pressExposeKey() }
            return .drop
        }
        guard phase == 4, progress < -0.03, !overlayAtStart, !exposeGestureEnabled else { return .pass }
        exposeOpen = true
        return .toggle
    }

    private var exposeGestureEnabled: Bool {
        CFPreferencesAppSynchronize("com.apple.dock" as CFString)
        return CFPreferencesCopyAppValue("showAppExposeGestureEnabled" as CFString, "com.apple.dock" as CFString) as? Bool ?? false
    }

    /// Mission Control / App Exposé put a Dock window at layer 20 on screen.
    private func overlayVisible() -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { $0[kCGWindowOwnerName as String] as? String == "Dock" && $0[kCGWindowLayer as String] as? Int == 20 }
    }

    private func pressExposeKey() {
        let flags = KeyRouter.ctrl | 0x1 | KeyRouter.fn | 0x200000
        key(kind: .down, code: 125, flags: flags, isRepeat: false)
        key(kind: .up, code: 125, flags: flags, isRepeat: false)
    }

    /// Called whenever control ends for any reason, so nothing stays pressed.
    func releaseAll() {
        for b in buttons { mouse(kind: .up, button: b, dx: 0, dy: 0, clicks: 1, flags: 0) }
        let held = keys
        for k in held where KeyRouter.modifiers[k] == nil { key(kind: .up, code: k, flags: 0, isRepeat: false) }
        for k in held where KeyRouter.modifiers[k] != nil { key(kind: .flags, code: k, flags: 0, isRepeat: false) }
        if let d = openDockSwipe, let e = CGEvent(withDataAllocator: nil, data: d as CFData) {
            HIDEvent.cancel(e)
            e.post(tap: .cgSessionEventTap)
        }
        openDockSwipe = nil
        closingExpose = false
        returnEdge = .none
    }
}
