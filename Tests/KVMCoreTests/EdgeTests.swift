import XCTest
@testable import KVMCore

final class EdgeTests: XCTestCase {
    let book = CGRect(x: 0, y: 0, width: 1710, height: 1112)

    /// Feeds one movement every 8 ms; returns when it switched.
    private func run(_ p: inout EdgePush, from t0: Double, steps: Int, out: Double, along: Double = 0) -> Double? {
        for i in 0..<steps where p.push(out, along: along, now: t0 + Double(i) * 0.008) { return Double(i) * 0.008 }
        return nil
    }
    func testDeliberatePushSwitches() {
        var p = EdgePush()
        let t = run(&p, from: 10, steps: 60, out: 6)
        XCTAssertNotNil(t); XCTAssertGreaterThanOrEqual(t ?? 0, 0.11); XCTAssertLessThan(t ?? 1, 0.15)
    }
    func testFlickToMenuBarDoesNot() {
        var p = EdgePush()
        XCTAssertNil(run(&p, from: 10, steps: 13, out: 40), "fast but only 0.1 s")
    }
    func testSmallNudgesAndPausesDoNot() {
        var p = EdgePush()
        for i in 0..<20 { XCTAssertFalse(p.push(90, along: 0, now: 10 + Double(i) * 0.3)) }
        XCTAssertNil(run(&p, from: 100, steps: 95, out: 1), "drifting 95 points in 0.8 s")
    }
    func testSlidingAlongTheMenuBarDoesNot() {
        var p = EdgePush()
        XCTAssertNil(run(&p, from: 10, steps: 500, out: 3, along: 8))
    }
    func testNoBounceRightAfterASwitch() {
        var p = EdgePush()
        p.block(now: 10)
        XCTAssertNil(run(&p, from: 10, steps: 36, out: 20))
        XCTAssertNotNil(run(&p, from: 11.5, steps: 60, out: 6))
    }
    func testLayoutOuterEdgesOnly() {
        let above = CGRect(x: 0, y: -1080, width: 1920, height: 1080)
        let two = ScreenLayout([book, above])
        XCTAssertNil(two.push(at: CGPoint(x: 800, y: 0), dx: 0, dy: -5, edge: .top), "a display continues above")
        XCTAssertEqual(two.push(at: CGPoint(x: 960, y: -1080), dx: 1, dy: -5, edge: .top), .init(outward: 5, along: 1, ratio: 0.5))
        let one = ScreenLayout([book])
        XCTAssertEqual(one.push(at: CGPoint(x: 855, y: 0), dx: 0, dy: -5, edge: .top)?.ratio, 0.5)
        XCTAssertNil(one.push(at: CGPoint(x: 855, y: 40), dx: 0, dy: -5, edge: .top))
        XCTAssertNil(one.push(at: CGPoint(x: 5, y: 0), dx: 0, dy: -5, edge: .top), "Apple menu / hot corner")
        for y in [1111.0, 1111.99, 1112.0] { XCTAssertNotNil(one.push(at: CGPoint(x: 855, y: y), dx: 0, dy: 5, edge: .bottom)) }
        XCTAssertNotNil(one.push(at: CGPoint(x: 0, y: 500), dx: -5, dy: 0, edge: .left))
        XCTAssertNotNil(one.push(at: CGPoint(x: 1709.9, y: 500), dx: 5, dy: 0, edge: .right))
    }
    func testArrivalIsInsideAndAwayFromCorners() {
        let l = ScreenLayout([CGRect(x: 0, y: 0, width: 2560, height: 1080), CGRect(x: 2560, y: 200, width: 1000, height: 1200)])
        for e in [Edge.top, .bottom, .left, .right] { for r in [0, 0.5, 1.0] {
            let p = l.arrival(edge: e, ratio: r)!
            XCTAssertTrue(l.screens.contains { $0.insetBy(dx: 29, dy: 29).contains(p) }, "\(e) \(r) \(p)")
        } }
        XCTAssertEqual(l.arrival(edge: .bottom, ratio: 0.5), CGPoint(x: 3060, y: 1340))
        XCTAssertNil(l.arrival(edge: .none, ratio: 0))
    }
}

final class ProximityTests: XCTestCase {
    /// Feeds 3 readings a second, returns the states seen.
    private func feed(_ f: inout ProximityFilter, _ t: inout Double, seconds: Double, level: Int?, noise: [Int] = [0]) -> [ProximityFilter.State] {
        var seen: [ProximityFilter.State] = []
        for i in 0..<Int(seconds * 3) {
            t += 1.0 / 3
            if let level { f.add(rssi: level + noise[i % noise.count], now: t) }
            let s = f.update(now: t)
            if seen.last != s { seen.append(s) }
        }
        return seen
    }
    func testNearFarWithHysteresis() {
        var t = 100.0, f = ProximityFilter(reference: -60, now: t)
        XCTAssertEqual(feed(&f, &t, seconds: 5, level: -55).last, .near)
        XCTAssertEqual(feed(&f, &t, seconds: 30, level: -66), [.near], "between the thresholds nothing changes")
        XCTAssertEqual(feed(&f, &t, seconds: 10, level: -75).last, .far)
        XCTAssertEqual(feed(&f, &t, seconds: 30, level: -66), [.far])
        XCTAssertEqual(feed(&f, &t, seconds: 10, level: -60).last, .near)
    }
    func testNoiseAtTheCalibratedSpotDoesNotFlap() {
        var t = 0.0, f = ProximityFilter(reference: -60, now: t)
        _ = feed(&f, &t, seconds: 6, level: -60)
        XCTAssertEqual(feed(&f, &t, seconds: 120, level: -60, noise: [0, -6, 4, -20, 3, -5, 6, -8, 1]), [.near])
    }
    func testSilenceMeansFarAndGarbageIsIgnored() {
        var t = 0.0, f = ProximityFilter(reference: -60, now: t)
        XCTAssertEqual(feed(&f, &t, seconds: 5, level: 127), [.unknown])
        XCTAssertEqual(feed(&f, &t, seconds: 5, level: -50).last, .near)
        XCTAssertEqual(feed(&f, &t, seconds: 9, level: nil), [.near], "a short gap is fine")
        XCTAssertEqual(feed(&f, &t, seconds: 5, level: nil).last, .far)
    }
    func testMetres() {
        var t = 0.0, f = ProximityFilter(reference: -60, now: t)
        _ = feed(&f, &t, seconds: 3, level: -60)
        XCTAssertEqual(f.metres!, 2, accuracy: 0.01)
    }
    func testBeaconIdDependsOnTheKeyOnly() {
        let a = Data(repeating: 1, count: 32), b = Data(repeating: 2, count: 32)
        XCTAssertEqual(Beacon.uuid(secret: a), Beacon.uuid(secret: a))
        XCTAssertNotEqual(Beacon.uuid(secret: a), Beacon.uuid(secret: b))
    }
}
