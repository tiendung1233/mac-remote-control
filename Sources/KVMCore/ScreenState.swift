import CoreGraphics
import Foundation

/// What the Mac mini's screen is doing.
public enum ScreenState: UInt8, Sendable {
    case on = 0, locked, saver, off, sleeping
    /// Nothing can be seen there and moving the mouse has no visible effect.
    public var isDark: Bool { self == .off || self == .sleeping }

    /// Whether arriving in this state must hand mouse and keyboard back. Waking up into the lock screen does not:
    /// that is exactly when someone wants to type the password.
    public func endsControl(after old: ScreenState) -> Bool {
        guard self != old else { return false }
        return isDark || self == .saver || (self == .locked && old == .on)
    }

    public static func current(saver: Bool, sleeping: Bool) -> ScreenState {
        if sleeping { return .sleeping }
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return .off }
        if saver { return .saver }
        return sessionLocked ? .locked : .on
    }

    /// Whether this Mac is locked, whatever its screen shows.
    public static var sessionLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
    }
}
