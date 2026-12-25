import CoreGraphics
import XCTest
@testable import KVMCore

final class ScreenStateTests: XCTestCase {
    /// macOS lists no active display while the screen is off; the edge home must still be found.
    func testLayoutSurvivesDisplayOff() {
        let screen = CGRect(x: 0, y: 0, width: 2560, height: 1080)
        XCTAssertEqual(ScreenLayout.pick(active: [screen], online: [screen], last: []), [screen])
        XCTAssertEqual(ScreenLayout.pick(active: [], online: [screen], last: []), [screen])
        XCTAssertEqual(ScreenLayout.pick(active: [], online: [], last: [screen]), [screen], "monitor vanished completely")
        let l = ScreenLayout(ScreenLayout.pick(active: [], online: [screen], last: []))
        XCTAssertNotNil(l.push(at: CGPoint(x: 1200, y: 1079), dx: 0, dy: 20, edge: .bottom))
    }

    func testWhatHandsControlBack() {
        for s in [ScreenState.off, .sleeping, .saver, .locked] { XCTAssertTrue(s.endsControl(after: .on), "\(s)") }
        XCTAssertFalse(ScreenState.locked.endsControl(after: .off), "woken into the lock screen: the password has to be typed")
        XCTAssertFalse(ScreenState.locked.endsControl(after: .saver))
        XCTAssertFalse(ScreenState.on.endsControl(after: .locked))
        XCTAssertFalse(ScreenState.off.endsControl(after: .off))
        XCTAssertTrue(ScreenState.off.endsControl(after: .locked))
    }

    func testMagicPacket() {
        let p = [UInt8](WakeOnLan.packet(for: [1, 2, 3, 4, 5, 6]))
        XCTAssertEqual(p.count, 102)
        XCTAssertEqual(Array(p[0..<6]), [UInt8](repeating: 255, count: 6))
        for i in 0..<16 { XCTAssertEqual(Array(p[6 + i * 6..<12 + i * 6]), [1, 2, 3, 4, 5, 6]) }
    }

    func testRoutesOnlyOnSameNetwork() {
        let mask: UInt32 = 0xffffff00
        let mini = LanPort(mac: [1, 2, 3, 4, 5, 6], ip: 0xc0a8010a, mask: mask)
        let home = LanPort(mac: [9, 9, 9, 9, 9, 9], ip: 0xc0a801b0, mask: mask), away = LanPort(mac: [8, 8, 8, 8, 8, 8], ip: 0x0a000005, mask: mask)
        XCTAssertEqual(home.broadcast, 0xc0a801ff)
        XCTAssertEqual(WakeOnLan.routes(from: [away, home], to: [mini]).map(\.mac), [mini.mac])
        XCTAssertTrue(WakeOnLan.routes(from: [away], to: [mini]).isEmpty)
        XCTAssertEqual(LanPort.decode(LanPort.encode([mini, home])), [mini, home])
        XCTAssertNil(LanPort.decode(Data(count: 13)))
        XCTAssertNil(LanPort.decode(Data(count: 14 * 9)))
    }

    func testMessages() throws {
        var d = FrameDecoder()
        let all: [Message] = [.screen(.off), .locked(true), .locked(false), .handBack, .display(on: true), .display(on: false), .lan(LanPort.encode([LanPort(mac: [1, 2, 3, 4, 5, 6], ip: 1, mask: 2)]))]
        XCTAssertEqual(try d.feed(all.map(Wire.encode).reduce(Data(), +)), all)
    }
}
