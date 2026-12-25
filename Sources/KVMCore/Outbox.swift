import CoreGraphics
import Foundation

/// Messages waiting for the slow Bluetooth path. While it is busy, movements that say the same thing are merged, so the
/// cursor catches up instead of lagging behind. Keys, clicks and the start and end of gestures are never merged or lost.
public struct Outbox {
    public struct Item { public var message: Message; public var done: ((Bool) -> Void)? }
    public private(set) var items: [Item] = []
    public init() {}
    public var isEmpty: Bool { items.isEmpty }

    /// Raw finger positions: by far the biggest stream, and nothing we drive needs them.
    public static func isTouchNoise(_ e: CGEvent) -> Bool {
        e.type.rawValue == 29 && e.getIntegerValueField(HIDEvent.hidType) == 0
    }

    public mutating func add(_ m: Message, done: ((Bool) -> Void)? = nil) {
        if case let .raw(d) = m, let e = CGEvent(withDataAllocator: nil, data: d as CFData), Self.isTouchNoise(e) { done?(true); return }
        if done == nil, let tail = items.last, tail.done == nil, let merged = Self.merge(tail.message, m) {
            items[items.count - 1].message = merged
            return
        }
        items.append(Item(message: m, done: done))
    }

    /// Takes messages until there are `limit` bytes (at least one message). `prepare` gives the form to send.
    public mutating func next(limit: Int, prepare: (Message) -> Message? = { $0 }) -> (data: Data, done: [(Bool) -> Void]) {
        var data = Data(), done: [(Bool) -> Void] = [], n = 0
        while n < items.count, n == 0 || data.count < limit {
            if let m = prepare(items[n].message) { data += Wire.encode(m) }
            if let f = items[n].done { done.append(f) }
            n += 1
        }
        items.removeFirst(n)
        return (data, done)
    }

    static func merge(_ a: Message, _ b: Message) -> Message? {
        switch (a, b) {
        case let (.mouse(.move, b1, x1, y1, c1, f1), .mouse(.move, b2, x2, y2, c2, f2)) where b1 == b2 && c1 == c2 && f1 == f2:
            return .mouse(kind: .move, button: b1, dx: x1 + x2, dy: y1 + y2, clicks: c1, flags: f1)
        case let (.raw(d1), .raw(d2)):
            guard let e1 = CGEvent(withDataAllocator: nil, data: d1 as CFData), let e2 = CGEvent(withDataAllocator: nil, data: d2 as CFData),
                  e1.type == e2.type, e1.flags == e2.flags else { return nil }
            if HIDEvent.isDockSwipe(e1), HIDEvent.isDockSwipe(e2) { // progress is absolute: the newer one says it all
                let moving = [e1, e2].allSatisfy { $0.getIntegerValueField(HIDEvent.phase) == 2 }
                return moving && e1.getIntegerValueField(HIDEvent.motion) == e2.getIntegerValueField(HIDEvent.motion) ? b : nil
            }
            if e1.type == .scrollWheel { return mergeScroll(e1, e2).map { .raw($0) } }
            return nil
        default: return nil
        }
    }

    private static func mergeScroll(_ a: CGEvent, _ b: CGEvent) -> Data? {
        func same(_ f: CGEventField, _ ok: (Int64) -> Bool) -> Bool {
            let x = a.getIntegerValueField(f); return x == b.getIntegerValueField(f) && ok(x)
        }
        // Only the middle of one movement: finger (2, 0) or momentum (0, 2).
        guard same(.scrollWheelEventScrollPhase, { $0 == 2 || $0 == 0 }), same(.scrollWheelEventMomentumPhase, { $0 == 2 || $0 == 0 }),
              a.getIntegerValueField(.scrollWheelEventScrollPhase) + a.getIntegerValueField(.scrollWheelEventMomentumPhase) == 2,
              same(.scrollWheelEventIsContinuous, { $0 == 1 }) else { return nil }
        let whole: [CGEventField] = [.scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2]
        let point: [CGEventField] = [.scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2]
        let fixed: [CGEventField] = [.scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2]
        // Read first: setting one of these makes CoreGraphics recompute the others.
        let w = whole.map { a.getIntegerValueField($0) + b.getIntegerValueField($0) }
        let f = fixed.map { a.getDoubleValueField($0) + b.getDoubleValueField($0) }
        let p = point.map { a.getDoubleValueField($0) + b.getDoubleValueField($0) }
        for i in 0..<2 { b.setIntegerValueField(whole[i], value: w[i]) }
        for i in 0..<2 { b.setDoubleValueField(fixed[i], value: f[i]) }
        for i in 0..<2 { b.setDoubleValueField(point[i], value: p[i]) }
        return b.data as Data?
    }
}
