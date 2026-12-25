import XCTest
@testable import KVMCore

final class PathTests: XCTestCase {
    private func pick(_ net: Bool, _ bt: Bool, from: LinkPath, ready n: Bool = true, fresh: Bool = true, steady: Bool = true,
                      btReady b: Bool = true, waited: Bool = false, held: Bool = false) -> LinkPath {
        var c = PathChooser(); c.useNetwork = net; c.useBluetooth = bt
        return c.choose(now: from, networkReady: n, networkFresh: n && fresh, networkSteady: steady, bluetoothReady: b, waited: waited, held: held)
    }
    private let all: [LinkPath] = [.none, .network, .bluetooth]

    func testNetworkOnlyNeverUsesBluetooth() {
        for p in all {
            XCTAssertEqual(pick(true, false, from: p), .network)
            XCTAssertEqual(pick(true, false, from: p, ready: false, waited: true), .none)
        }
        XCTAssertEqual(pick(true, false, from: .network, fresh: false), .network, "nothing to switch to; the link times out by itself")
    }
    func testBluetoothOnlyNeverUsesNetwork() {
        for p in all {
            XCTAssertEqual(pick(false, true, from: p), .bluetooth)
            XCTAssertEqual(pick(false, true, from: p, held: true), .bluetooth)
            XCTAssertEqual(pick(false, true, from: p, btReady: false, waited: true), .none)
        }
    }
    func testBothOff() { for p in all { XCTAssertEqual(pick(false, false, from: p, waited: true), .none) } }
    func testBothOnPrefersNetwork() {
        XCTAssertEqual(pick(true, true, from: .none), .network)
        XCTAssertEqual(pick(true, true, from: .none, ready: false), .none, "give the network a moment first")
        XCTAssertEqual(pick(true, true, from: .none, ready: false, waited: true), .bluetooth)
        XCTAssertEqual(pick(true, true, from: .network, fresh: false), .bluetooth)
        XCTAssertEqual(pick(true, true, from: .network, ready: false), .bluetooth)
        XCTAssertEqual(pick(true, true, from: .bluetooth), .network)
        XCTAssertEqual(pick(true, true, from: .bluetooth, steady: false), .bluetooth)
        XCTAssertEqual(pick(true, true, from: .bluetooth, held: true), .bluetooth)
        XCTAssertEqual(pick(true, true, from: .bluetooth, btReady: false), .network)
    }
}
