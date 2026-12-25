import AppKit
import KVMCore

/// Types a password into the lock screen. Every key goes straight to loginwindow, the program that draws the lock
/// screen, so it cannot end up in any other app. Works on its own queue; talks back through callbacks.
final class Unlocker {
    private let queue = DispatchQueue(label: "macremote.unlock", qos: .userInitiated)
    private let source = CGEventSource(stateID: .hidSystemState)
    /// Set only for test runs: everything except pressing Return.
    private let rehearsal = ProcessInfo.processInfo.environment["MACREMOTE_REHEARSE_UNLOCK"] != nil
    private static let path = "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow"

    init() { source?.localEventsSuppressionInterval = 0 }

    static var locked: Bool { ScreenState.sessionLocked }

    /// Where the running program really is, as the kernel knows it; the program itself cannot change this.
    private static func realPath(_ pid: pid_t) -> String? {
        var b = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &b, UInt32(b.count)) > 0 ? String(cString: b) : nil
    }

    private struct Field { let element: AXUIElement, pid: pid_t }

    private func get(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    private func search(_ e: AXUIElement, depth: Int = 0) -> AXUIElement? {
        if get(e, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole { return e }
        guard depth < 14 else { return nil }
        for c in get(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] { if let f = search(c, depth: depth + 1) { return f } }
        return nil
    }
    private func field() -> Field? {
        // Checked by location, not by name: that folder cannot be changed even by an administrator.
        guard Self.locked, let app = NSWorkspace.shared.runningApplications.first(where: { Self.realPath($0.processIdentifier) == Self.path }) else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 1)
        guard let f = search(root), get(f, kAXFocusedAttribute) as? Bool == true else { return nil }
        return Field(element: f, pid: app.processIdentifier)
    }
    /// How many letters the field holds; it shows dots, never the letters themselves.
    private func letters(_ f: Field) -> Int? { (get(f.element, kAXValueAttribute) as? String)?.unicodeScalars.count }

    /// Waits for the lock screen to be ready for a password: nil when it is, otherwise the reason.
    func prepare(_ done: @escaping (UnlockResult?) -> Void) {
        queue.async { [self] in
            guard Injector.canInject else { return done(.notAllowed) }
            for _ in 0..<32 {
                guard Self.locked else { return done(.notLocked) }
                if CGDisplayIsAsleep(CGMainDisplayID()) == 0, let f = field(), let n = letters(f) { return done(n == 0 ? nil : .fieldInUse) }
                usleep(250_000)
            }
            done(.noField)
        }
    }

    private func press(_ code: UInt16, _ letter: Unicode.Scalar? = nil, to f: Field) -> Bool {
        guard Self.locked else { return false }
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return false }
            e.flags = []
            if let letter { let u = Array(String(letter).utf16); e.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u) }
            e.postToPid(f.pid)
            usleep(8000)
        }
        return true
    }
    /// Deletes at least as many letters as were typed: a slow lock screen may not show all of them yet.
    private func clear(_ f: Field, typed: Int) { for _ in 0..<max(typed, letters(f) ?? 0) { guard press(51, to: f) else { return } } }

    /// One attempt. Return is pressed only if exactly the right number of letters arrived in an empty field.
    func type(_ password: Data, _ done: @escaping (UnlockResult) -> Void) {
        queue.async { [self] in
            var password = password
            defer { password.wipe() }
            guard Self.locked else { return done(.notLocked) }
            guard let f = field(), let before = letters(f) else { return done(.noField) }
            guard before == 0 else { return done(.fieldInUse) }
            guard let text = String(data: password, encoding: .utf8) else { return done(.typingFailed) }
            let count = text.unicodeScalars.count
            for s in text.unicodeScalars { guard press(0, s, to: f) else { clear(f, typed: count); return done(Self.locked ? .typingFailed : .notLocked) } }
            var arrived = false
            for _ in 0..<10 where !arrived { usleep(100_000); arrived = letters(f) == count }
            guard arrived, !rehearsal else { clear(f, typed: count); return done(arrived ? .rehearsed : .typingFailed) }
            guard press(36, to: f) else { return done(Self.locked ? .typingFailed : .unlocked) }
            for _ in 0..<32 { usleep(250_000); if !Self.locked { return done(.unlocked) } }
            clear(f, typed: count)
            done(.stillLocked)
        }
    }
}
