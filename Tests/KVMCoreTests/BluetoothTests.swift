import CoreGraphics
import XCTest
@testable import KVMCore

final class SecureChannelTests: XCTestCase {
    let key = Data(repeating: 7, count: 32)

    private func pair(_ k1: Data, _ k2: Data) throws -> (SecureChannel, SecureChannel) {
        var c = SecureChannel(role: .controller, secret: k1), a = SecureChannel(role: .agent, secret: k2)
        let r1 = try a.feed(c.hello()).reply
        XCTAssertFalse(a.ready, "the agent must not trust anyone before the proof")
        let r2 = try c.feed(r1).reply
        _ = try a.feed(r2)
        return (c, a)
    }
    func testBothDirectionsByteByByte() throws {
        var (c, a) = try pair(key, key)
        XCTAssertTrue(c.ready && a.ready)
        var got: [Data] = []
        for b in try c.seal(Data("một".utf8)) + c.seal(Data("hai".utf8)) { got += try a.feed(Data([b])).plain }
        XCTAssertEqual(got, [Data("một".utf8), Data("hai".utf8)])
        XCTAssertEqual(try c.feed(a.seal(Data([1]))).plain, [Data([1])])
    }
    func testWrongKeyIsRejectedByTheController() { XCTAssertThrowsError(try pair(key, Data(repeating: 8, count: 32))) }
    func testAgentRejectsAControllerThatIgnoresTheMismatch() throws {
        var a = SecureChannel(role: .agent, secret: key)
        let stranger = SecureChannel(role: .controller, secret: Data(count: 32))
        _ = try a.feed(stranger.hello())
        XCTAssertThrowsError(try a.feed(Data(count: 32)))
        XCTAssertFalse(a.ready)
        XCTAssertThrowsError(try a.seal(Data([1])))
    }
    func testReplayTamperReorderAndReflectionFail() throws {
        for attack in 0..<4 {
            var (c, a) = try pair(key, key)
            let r1 = try c.seal(Data("one".utf8)), r2 = try c.seal(Data("two".utf8))
            switch attack {
            case 0: _ = try a.feed(r1); XCTAssertThrowsError(try a.feed(r1), "replay")
            case 1: var bad = r1; bad[5] ^= 1; XCTAssertThrowsError(try a.feed(bad), "tamper")
            case 2: XCTAssertThrowsError(try a.feed(r2), "reorder")
            default: XCTAssertThrowsError(try c.feed(r1), "reflection")
            }
        }
    }
    func testRecordedSessionIsUselessLater() throws {
        var c = SecureChannel(role: .controller, secret: key), a = SecureChannel(role: .agent, secret: key)
        let hello = c.hello(), proof = try c.feed(a.feed(hello).reply).reply
        let record = try c.seal(Data("rm".utf8))
        _ = try a.feed(proof + record)
        var later = SecureChannel(role: .agent, secret: key)
        _ = try later.feed(hello)
        XCTAssertThrowsError(try later.feed(proof + record))
    }
    func testRejectsNonsense() {
        var a = SecureChannel(role: .agent, secret: key)
        XCTAssertThrowsError(try a.feed(Data(repeating: 9, count: 33)))
        var b = SecureChannel(role: .agent, secret: key)
        XCTAssertThrowsError(try b.feed(Data([1]) + Data(count: 32)), "low-order point")
    }
}

final class OutboxTests: XCTestCase {
    private func move(_ x: Double, flags: UInt64 = 0) -> Message { .mouse(kind: .move, button: 0, dx: x, dy: 1, clicks: 0, flags: flags) }
    private func scroll(_ y: Int32, phase: Int64 = 2) -> Message {
        let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: y, wheel2: 0, wheel3: 0)!
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        e.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        return .raw(e.data! as Data)
    }
    private func drain(_ o: inout Outbox) throws -> [Message] { var d = FrameDecoder(); return try d.feed(o.next(limit: .max).data) }

    func testMovesMergeButNeverAcrossAClickOrKey() throws {
        var o = Outbox()
        let click = Message.mouse(kind: .down, button: 0, dx: 0, dy: 0, clicks: 1, flags: 0)
        let up = Message.key(kind: .up, code: 1, flags: 0, isRepeat: false)
        for m in [move(1), move(2), click, move(3), up, up, move(4), move(5, flags: 1)] { o.add(m) }
        XCTAssertEqual(try drain(&o), [.mouse(kind: .move, button: 0, dx: 3, dy: 2, clicks: 0, flags: 0), click, move(3), up, up, move(4), move(5, flags: 1)])
    }
    func testScrollKeepsTotalDistanceAndPhases() throws {
        var o = Outbox()
        for m in [scroll(1, phase: 1), scroll(5), scroll(6), scroll(7), scroll(2, phase: 4)] { o.add(m) }
        let out = try drain(&o)
        XCTAssertEqual(out.count, 3)
        let y = out.compactMap { m -> Double? in
            guard case let .raw(d) = m else { return nil }
            return CGEvent(withDataAllocator: nil, data: d as CFData)!.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
        }
        XCTAssertEqual(y, [1, 18, 2])
    }
    func testTouchNoiseIsDroppedAndCallbacksKept() {
        var o = Outbox(), called = 0
        let e = CGEvent(source: nil)!
        e.setIntegerValueField(CGEventField(rawValue: 55)!, value: 29)
        o.add(.raw(e.data! as Data))
        XCTAssertTrue(o.isEmpty)
        o.add(.ping(1)); o.add(.clipboard(id: 1, last: true, data: Data(count: 500))) { _ in called += 1 }
        XCTAssertEqual(o.next(limit: 10).done.count, 0)
        o.next(limit: 10).done.forEach { $0(true) }
        XCTAssertEqual(called, 1); XCTAssertTrue(o.isEmpty)
    }

    func testChannelNumberTravelsInIdentifier() {
        let base = Beacon.uuid(secret: Data(repeating: 1, count: 32)), other = Beacon.uuid(secret: Data(repeating: 2, count: 32))
        for n: UInt16 in [0x80, 0xc0, 0x1234] {
            XCTAssertEqual(Beacon.channelNumber(Beacon.channelUUID(base, number: n), of: base), n)
            XCTAssertNil(Beacon.channelNumber(Beacon.channelUUID(base, number: n), of: other))
        }
    }

    func testPackerRoundTripAndSize() throws {
        var a = RawPacker(), b = RawPacker(), sizes: [Int] = []
        for i in 0..<200 {
            let e = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(i % 9), wheel2: 1, wheel3: 0))
            e.timestamp = UInt64(i) * 8_333_333
            let d = i % 7 == 0 ? Data((0..<(20 + i)).map { UInt8($0 & 0xff) }) : try XCTUnwrap(e.data as Data?)
            let p = try XCTUnwrap(a.pack(d))
            if i % 7 != 0 { sizes.append(p.count) }
            XCTAssertEqual(b.unpack(p), d)
        }
        print("packed scroll:", sizes.sorted()[sizes.count / 2], "bytes")
        var c = RawPacker()
        for junk in [Data(), Data([0, 5]), Data([0, 0, 1]), Data([0xff, 0xff, 1, 2, 3]), Data(repeating: 0xff, count: 50)] { XCTAssertNil(c.unpack(junk)) }
    }
}
