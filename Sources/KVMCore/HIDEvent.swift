import CoreGraphics
import Foundation

/// Private SkyLight/IOKit calls, resolved at runtime so a missing symbol disables the feature
/// instead of crashing. macOS 27 ignores synthetic dock swipes unless an IOHIDEvent is attached;
/// a serialized CGEvent carries it, we only need to refresh its timestamp for this machine's clock.
public enum HIDEvent {
    private typealias CopyFn = @convention(c) (CGEvent) -> UnsafeMutableRawPointer?
    private typealias SetFn = @convention(c) (CGEvent, UnsafeMutableRawPointer) -> Void
    private typealias TimeFn = @convention(c) (UnsafeMutableRawPointer, UInt64) -> Void
    private typealias PhaseFn = @convention(c) (UnsafeMutableRawPointer, UInt16) -> Void
    private typealias GetFloatFn = @convention(c) (UnsafeMutableRawPointer, UInt32) -> Double

    private typealias ChildFn = @convention(c) (UnsafeMutableRawPointer, UInt32) -> UnsafeMutableRawPointer?
    private typealias SetFloatFn = @convention(c) (UnsafeMutableRawPointer, UInt32, Double) -> Void

    private static func sym<T>(_ lib: String, _ name: String, _: T.Type) -> T? {
        guard let h = dlopen(lib, RTLD_LAZY), let p = dlsym(h, name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }
    private static let sky = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
    private static let iokit = "/System/Library/Frameworks/IOKit.framework/IOKit"
    private static let copy = sym(sky, "SLEventCopyIOHIDEvent", CopyFn.self)
    private static let set = sym(sky, "SLEventSetIOHIDEvent", SetFn.self)
    private static let setTime = sym(iokit, "IOHIDEventSetTimeStamp", TimeFn.self)
    private static let setPhase = sym(iokit, "IOHIDEventSetPhase", PhaseFn.self)
    private static let getFloat = sym(iokit, "IOHIDEventGetFloatValue", GetFloatFn.self)

    private static let child = sym(iokit, "IOHIDEventGetEvent", ChildFn.self)
    private static let setFloat = sym(iokit, "IOHIDEventSetFloatValue", SetFloatFn.self)

    public static var available: Bool { copy != nil && set != nil && setTime != nil }

    private static func withHID<R>(_ e: CGEvent, _ body: (UnsafeMutableRawPointer) -> R) -> R? {
        guard let p = copy?(e) else { return nil }
        defer { Unmanaged<AnyObject>.fromOpaque(p).release() }
        return body(p)
    }

    public static func retime(_ e: CGEvent) {
        let now = mach_absolute_time()
        e.timestamp = now
        _ = withHID(e) { h in setTime?(h, now); set?(e, h) }
    }

    public static let hidType = CGEventField(rawValue: 110)!
    public static let motion = CGEventField(rawValue: 123)!
    public static let phase = CGEventField(rawValue: 132)!
    static let phase2 = CGEventField(rawValue: 134)!
    public static let dockSwipe: Int64 = 23

    public static func isDockSwipe(_ e: CGEvent) -> Bool {
        e.type.rawValue == 30 && e.getIntegerValueField(hidType) == dockSwipe
    }

    /// Progress as Dock reads it. Horizontal: negative = next Space. Vertical: positive = Mission Control.
    public static func dockProgress(_ e: CGEvent) -> Double? {
        withHID(e) { h in getFloat?(h, UInt32(23) << 16 | 2) } ?? nil
    }

    /// Speed at which the fingers left the trackpad (sideways swipes).
    static let velocityFields = [CGEventField(rawValue: 129)!, CGEventField(rawValue: 130)!]
    static let fastVelocity = 60.0

    /// macOS 27 takes about 0.96 s after the fingers lift until the next Space is active. The animation depends on the
    /// lift-off speed, so report a faster one: about 0.08 s. Below 0.2 the fingers had stopped; Dock then decides
    /// by distance whether to switch at all, which must stay its decision.
    public static func speedUpSpaceSwitch(_ e: CGEvent) {
        guard isDockSwipe(e), e.getIntegerValueField(motion) == 1, e.getIntegerValueField(phase) == 4 else { return }
        _ = withHID(e) { h in
            guard let v = child?(h, 9), let speed = getFloat?(v, 9 << 16), abs(speed) > 0.2, abs(speed) < fastVelocity else { return }
            setFloat?(v, 9 << 16, speed < 0 ? -fastVelocity : fastVelocity)
            setFloat?(v, 9 << 16 | 1, speed < 0 ? -fastVelocity : fastVelocity)
            for f in velocityFields {
                let old = e.getDoubleValueField(f)
                if old != 0 { e.setDoubleValueField(f, value: old < 0 ? -fastVelocity : fastVelocity) }
            }
            set?(e, h)
        }
    }

    /// Turns a dock swipe event into the "cancelled" event that ends it.
    public static func cancel(_ e: CGEvent) {
        e.setIntegerValueField(phase, value: 8)
        e.setIntegerValueField(phase2, value: 8)
        _ = withHID(e) { h in setPhase?(h, 8); set?(e, h) }
        retime(e)
    }
}

/// Event types that travel as whole serialized events.
public enum RawEvents {
    public static let scroll: UInt32 = 22, systemDefined: UInt32 = 14
    /// 18 rotate, 19/20 begin/end gesture, 29 gesture+touches, 30 magnify/dock swipe, 31 swipe, 32 smart zoom, 34 pressure
    public static let gestures: [UInt32] = [18, 19, 20, 29, 30, 31, 32, 34]
    public static let allowed = Set([scroll, systemDefined] + gestures)
}
