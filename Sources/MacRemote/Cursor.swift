import AppKit

/// Freezes and hides the MacBook cursor while the other Mac is being driven.
/// macOS undoes both automatically if this process dies.
enum Cursor {
    private typealias ConnFn = @convention(c) () -> Int32
    private typealias PropFn = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
    private static var hidden = false

    /// Lets a background app hide the cursor (private; harmless if it is ever removed).
    static func prepare() {
        guard let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let c = dlsym(h, "CGSMainConnectionID"), let p = dlsym(h, "CGSSetConnectionProperty") else { return }
        let id = unsafeBitCast(c, to: ConnFn.self)()
        _ = unsafeBitCast(p, to: PropFn.self)(id, id, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }

    static func grab() {
        CGAssociateMouseAndMouseCursorPosition(0)
        if !hidden { CGDisplayHideCursor(CGMainDisplayID()); hidden = true }
    }

    static func release(to p: CGPoint?) {
        if let p { CGWarpMouseCursorPosition(p) }
        CGAssociateMouseAndMouseCursorPosition(1)
        if hidden { CGDisplayShowCursor(CGMainDisplayID()); hidden = false }
    }
}
