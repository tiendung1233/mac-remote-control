import CoreGraphics
import Foundation

/// Where the outer edges of a Mac's displays are. Global coordinates, y grows downwards.
public struct ScreenLayout {
    public let screens: [CGRect]
    public init(_ screens: [CGRect]) { self.screens = screens }

    public static func current() -> ScreenLayout {
        func list(_ get: (UInt32, UnsafeMutablePointer<CGDirectDisplayID>?, UnsafeMutablePointer<UInt32>?) -> CGError) -> [CGRect] {
            var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
            _ = get(16, &ids, &n)
            return ids.prefix(Int(n)).map(CGDisplayBounds)
        }
        let active = list(CGGetActiveDisplayList)
        return cache.withLock {
            last = pick(active: active, online: active.isEmpty ? list(CGGetOnlineDisplayList) : [], last: last)
            return ScreenLayout(last)
        }
    }
    private static let cache = NSLock()
    nonisolated(unsafe) private static var last: [CGRect] = []

    /// While the screen is off macOS lists no active display at all. The edges must keep working then,
    /// or the mouse could never be pushed home.
    static func pick(active: [CGRect], online: [CGRect], last: [CGRect]) -> [CGRect] {
        !active.isEmpty ? active : !online.isEmpty ? online : last
    }

    /// Corners hold the Apple menu and hot corners (e.g. "put display to sleep"), so they never switch.
    static let corner: CGFloat = 30
    /// Arrive this far inside, clear of the menu bar and of an auto-hidden Dock.
    static let inset: CGFloat = 60

    public struct Push: Equatable { public var outward, along, ratio: Double }

    /// Movement against `edge` at `p`; nil when `p` is not on that edge, or another display continues there.
    public func push(at p: CGPoint, dx: Double, dy: Double, edge: Edge) -> Push? {
        guard let s = screens.first(where: { $0.insetBy(dx: -0.5, dy: -0.5).contains(p) && $0.contains(CGPoint(x: min(p.x, $0.maxX - 1), y: min(p.y, $0.maxY - 1))) })
        else { return nil }
        let horizontal = edge == .top || edge == .bottom
        let pos = horizontal ? p.x - s.minX : p.y - s.minY, length = horizontal ? s.width : s.height
        guard pos >= Self.corner, pos <= length - Self.corner else { return nil }
        let outward: Double, beyond: CGPoint
        switch edge {
        case .top where p.y <= s.minY + 2: outward = -dy; beyond = CGPoint(x: p.x, y: s.minY - 3)
        case .bottom where p.y >= s.maxY - 3: outward = dy; beyond = CGPoint(x: p.x, y: s.maxY + 3)
        case .left where p.x <= s.minX + 2: outward = -dx; beyond = CGPoint(x: s.minX - 3, y: p.y)
        case .right where p.x >= s.maxX - 3: outward = dx; beyond = CGPoint(x: s.maxX + 3, y: p.y)
        default: return nil
        }
        guard !screens.contains(where: { $0.contains(beyond) }) else { return nil }
        return Push(outward: outward, along: horizontal ? dx : dy, ratio: pos / length)
    }

    /// Where the cursor appears when it comes in through `edge`: on the display that reaches furthest that way.
    public func arrival(edge: Edge, ratio: Double) -> CGPoint? {
        let r = min(max(ratio, 0.03), 0.97)
        func x(_ s: CGRect) -> CGFloat { s.minX + r * s.width }
        func y(_ s: CGRect) -> CGFloat { s.minY + r * s.height }
        switch edge {
        case .top: return screens.min { $0.minY < $1.minY }.map { CGPoint(x: x($0), y: $0.minY + Self.inset) }
        case .bottom: return screens.max { $0.maxY < $1.maxY }.map { CGPoint(x: x($0), y: $0.maxY - Self.inset) }
        case .left: return screens.min { $0.minX < $1.minX }.map { CGPoint(x: $0.minX + Self.inset, y: y($0)) }
        case .right: return screens.max { $0.maxX < $1.maxX }.map { CGPoint(x: $0.maxX - Self.inset, y: y($0)) }
        case .none: return nil
        }
    }
}

/// How firmly the edge must be pushed.
public enum EdgeFeel: UInt8, CaseIterable, Sendable {
    case quick = 0, normal, firm
    public var duration: Double { [0.08, 0.12, 0.25][Int(rawValue)] }
    public var distance: Double { [60, 100, 160][Int(rawValue)] }
}

/// Tells a deliberate push through an edge from a quick flick to the menu bar or Dock:
/// it must go on for a moment, cover some distance, and head outward rather than along the edge.
public struct EdgePush {
    public static let pause = 0.25, cooldown = 0.3
    public var feel = EdgeFeel.normal
    private var pushed = 0.0, started = 0.0, last = 0.0, blockedUntil = 0.0
    public init() {}

    public mutating func reset() { pushed = 0 }
    /// Call after every switch so the same movement cannot bounce straight back.
    public mutating func block(now: Double) { pushed = 0; blockedUntil = now + Self.cooldown }

    public mutating func push(_ outward: Double, along: Double, now: Double) -> Bool {
        if now - last > Self.pause || outward < 0 { pushed = 0 }
        last = now
        guard now >= blockedUntil else { return false }
        if pushed == 0 { started = now }
        pushed = max(0, pushed + outward - abs(along))
        guard pushed >= feel.distance, now - started >= feel.duration else { return false }
        pushed = 0
        return true
    }
}
