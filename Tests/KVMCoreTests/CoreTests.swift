import CoreGraphics
import Network
import XCTest
@testable import KVMCore

final class WireTests: XCTestCase {
    let all: [Message] = [
        .enter(edge: .right, ratio: 0.25, feel: .firm), .leave, .clipboardSync(true), .select, .beaconState(.denied),
        .mouse(kind: .move, button: 2, dx: -3.5, dy: 7, clicks: 2, flags: 0x100108),
        .key(kind: .flags, code: 59, flags: 0x40001, isRepeat: true),
        .raw(Data([1, 2, 3])), .ping(.max), .pong(1), .clipboard(id: 9, last: true, data: Data([4, 5])), .edgeReturn(ratio: 1), .status(canInject: true),
    ]

    func testRoundTripByteByByte() throws {
        var d = FrameDecoder(), out: [Message] = []
        for b in all.map(Wire.encode).reduce(Data(), +) { out += try d.feed(Data([b])) }
        XCTAssertEqual(out, all)
    }
    func testRoundTripInOneChunk() throws {
        var d = FrameDecoder()
        XCTAssertEqual(try d.feed(all.map(Wire.encode).reduce(Data(), +)), all)
    }
    func testRejectsBadFrames() {
        for bad in [[0xff, 0xff, 0xff, 0xff], [0, 0, 0, 0], [0, 0, 0, 1, 99], [0, 0, 0, 2, 2, 0], [0, 0, 0, 2, 3, 0]] as [[UInt8]] {
            var d = FrameDecoder()
            XCTAssertThrowsError(try d.feed(Data(bad)))
        }
        var d = FrameDecoder()
        XCTAssertThrowsError(try d.feed(Wire.encode(.edgeReturn(ratio: .nan))))
    }
}

final class RouterTests: XCTestCase {
    let c = KeyRouter.ctrl | 0x1, o = KeyRouter.option | 0x20

    func testHotkeySwitchLeavesNoStuckModifiers() {
        var r = KeyRouter()
        XCTAssertEqual(r.key(.flags, code: 59, flags: c, isRepeat: false), .local)
        XCTAssertEqual(r.key(.flags, code: 58, flags: c | o, isRepeat: false), .local)
        XCTAssertEqual(r.key(.down, code: 46, flags: c | o, isRepeat: false), .toggle)
        r.setRemote(true)
        XCTAssertEqual(r.key(.down, code: 46, flags: c | o, isRepeat: true), .swallow)
        XCTAssertEqual(r.remoteFlags(c | o), 0, "held hotkey modifiers must not reach the mini")
        XCTAssertEqual(r.key(.up, code: 46, flags: c | o, isRepeat: false), .swallow)
        XCTAssertEqual(r.key(.flags, code: 58, flags: c, isRepeat: false), .local, "this Mac saw the press, so it gets the release")
        XCTAssertEqual(r.key(.flags, code: 59, flags: 0, isRepeat: false), .local)
        XCTAssertEqual(r.key(.down, code: 0, flags: 0, isRepeat: false), .remote(flags: 0))
        // and back
        XCTAssertEqual(r.key(.flags, code: 59, flags: c, isRepeat: false), .remote(flags: c))
        XCTAssertEqual(r.key(.flags, code: 58, flags: c | o, isRepeat: false), .remote(flags: c | o))
        XCTAssertEqual(r.key(.down, code: 46, flags: c | o, isRepeat: false), .toggle)
        r.setRemote(false)
        XCTAssertEqual(r.key(.up, code: 0, flags: c | o, isRepeat: false), .swallow)
        XCTAssertEqual(r.key(.flags, code: 58, flags: c, isRepeat: false), .swallow)
        XCTAssertEqual(r.key(.flags, code: 59, flags: 0, isRepeat: false), .swallow)
        XCTAssertEqual(r.key(.down, code: 0, flags: 0, isRepeat: false), .local)
    }
    func testPanicWorksInBothModes() {
        for remote in [false, true] {
            var r = KeyRouter(); r.setRemote(remote)
            XCTAssertEqual(r.key(.down, code: 53, flags: c | o | KeyRouter.command, isRepeat: false), .panic)
        }
    }
    func testPlainMAndOtherCombosAreNotHotkeys() {
        var r = KeyRouter()
        XCTAssertEqual(r.key(.down, code: 46, flags: 0, isRepeat: false), .local)
        XCTAssertEqual(r.key(.down, code: 46, flags: c | o | KeyRouter.shift, isRepeat: false), .local)
    }
    func testKeyHeldAcrossSwitchStopsRepeating() {
        var r = KeyRouter()
        XCTAssertEqual(r.key(.down, code: 0, flags: 0, isRepeat: false), .local)
        r.setRemote(true)
        XCTAssertEqual(r.key(.down, code: 0, flags: 0, isRepeat: true), .swallow)
        XCTAssertEqual(r.key(.up, code: 0, flags: 0, isRepeat: false), .local)
    }
    func testOtherSideModifierStillCounts() {
        var r = KeyRouter()
        _ = r.key(.flags, code: 59, flags: c, isRepeat: false)
        r.setRemote(true)
        XCTAssertEqual(r.remoteFlags(c | 0x2000), KeyRouter.ctrl | 0x2000)
    }
    func testButtonReleaseGoesWhereItWasPressed() {
        var r = KeyRouter()
        XCTAssertEqual(r.button(0, down: true, flags: 0), .local)
        r.setRemote(true)
        XCTAssertEqual(r.button(0, down: false, flags: 0), .local)
        XCTAssertEqual(r.button(0, down: true, flags: 0), .remote(flags: 0))
        XCTAssertTrue(r.anyButtonDown)
        r.setRemote(false)
        XCTAssertEqual(r.button(0, down: false, flags: 0), .swallow)
        XCTAssertFalse(r.anyButtonDown)
    }
}

final class LinkTests: XCTestCase {
    /// Runs a real TLS handshake on loopback; true if the client's message arrived.
    private func delivers(server: Data, client: Data) throws -> Bool {
        let q = DispatchQueue(label: "t"), up = expectation(description: "listening"), done = expectation(description: "result")
        done.assertForOverFulfill = false
        let p = secureParameters(secret: server)
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let l = try NWListener(using: p)
        var links: [Link] = [], got = false
        l.stateUpdateHandler = { if case .ready = $0 { up.fulfill() } }
        l.newConnectionHandler = { c in
            let s = Link(c, queue: q)
            s.onMessage = { got = $0 == .ping(7); done.fulfill() }
            s.onClose = { _ in done.fulfill() }
            links.append(s); s.start()
        }
        l.start(queue: q)
        wait(for: [up], timeout: 5)
        let c = Link(NWConnection(host: "127.0.0.1", port: l.port!, using: secureParameters(secret: client)), queue: q)
        c.onReady = { c.send(.ping(7)) }
        c.start()
        wait(for: [done], timeout: 10)
        l.cancel()
        return q.sync { got }
    }
    func testSameKeyConnects() throws { XCTAssertTrue(try delivers(server: Data(repeating: 1, count: 32), client: Data(repeating: 1, count: 32))) }
    func testWrongKeyIsRejected() throws { XCTAssertFalse(try delivers(server: Data(repeating: 1, count: 32), client: Data(repeating: 2, count: 32))) }
}
