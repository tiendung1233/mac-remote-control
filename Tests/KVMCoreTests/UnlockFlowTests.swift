import XCTest
@testable import KVMCore

final class UnlockFlowTests: XCTestCase {
    private var flow: UnlockFlow<Int>!, answer: ((UnlockFlow<Int>.Answer) -> Void)?, log: [String] = [], timers: [(Double, () -> Void)] = [], time = 100.0

    override func setUp() {
        flow = UnlockFlow()
        flow.now = { [unowned self] in time }
        flow.schedule = { [unowned self] s, f in timers.append((time + s, f)) }
        flow.ask = { [unowned self] in log.append("ask"); answer = $0 }
        flow.stopAsking = { [unowned self] in log.append("stop") }
        flow.request = { [unowned self] in log.append("request") }
        flow.sendPassword = { [unowned self] _ in log.append("password") }
        flow.cross = { [unowned self] in log.append("cross \($0)") }
        flow.tell = { [unowned self] _, over in log.append("tell \(over)") }
    }
    private func pass(_ s: Double) {
        time += s
        let due = timers.filter { $0.0 <= time }
        timers.removeAll { $0.0 <= time }
        due.forEach { $0.1() }
    }

    func testFingerThenUnlockThenOver() {
        XCTAssertTrue(flow.shouldAsk(possible: true))
        flow.begin(7)
        XCTAssertFalse(flow.shouldAsk(possible: true), "a second push while the prompt is up does nothing")
        flow.ready(key: Data()); flow.unlocked()
        XCTAssertEqual(log, ["ask"], "no password without a fingerprint, whatever the other side says")
        answer?(.approved); flow.ready(key: Data()); flow.ready(key: Data()); flow.unlocked()
        XCTAssertEqual(log, ["ask", "stop", "request", "password", "cross 7"].filter { $0 != "stop" })
        XCTAssertTrue(flow.shouldAsk(possible: true), "the next switch to a locked Mac asks again")
        pass(60)
        XCTAssertEqual(log.count, 4, "old timers do nothing")
    }
    func testDeclinedGoesOverWithoutPasswordAndStaysQuiet() {
        flow.begin(1); answer?(.declined)
        XCTAssertEqual(log, ["ask", "stop", "cross 1"])
        XCTAssertFalse(flow.shouldAsk(possible: true))
        pass(9); XCTAssertFalse(flow.shouldAsk(possible: true))
        pass(2); XCTAssertTrue(flow.shouldAsk(possible: true))
        XCTAssertFalse(flow.shouldAsk(possible: false))
        answer?(.approved)
        XCTAssertEqual(log.last, "cross 1", "a late answer counts for nothing")
    }
    func testNobodyAnswers() {
        flow.begin(1); pass(31)
        XCTAssertEqual(log, ["ask", "stop"], "prompt removed, mouse stays here")
        XCTAssertFalse(flow.busy)
    }
    func testDroppedOrAbortedStaysHere() {
        flow.begin(1); answer?(.dropped); XCTAssertEqual(log, ["ask", "stop"])
        flow.begin(1); answer?(.approved); flow.abort(); flow.unlocked()
        XCTAssertEqual(log, ["ask", "stop", "ask", "request"])
    }
    func testHotkeyDuringPromptMeansByHand() {
        flow.begin(1); flow.hotkey(2)
        XCTAssertEqual(log, ["ask", "stop", "cross 2"])
        time += 20
        flow.begin(3); answer?(.approved); flow.hotkey(4)
        XCTAssertEqual(log.last, "request", "password may be on its way: wait for the answer")
    }
    func testUnlockedByHandMeanwhile() {
        flow.begin(1); answer?(.approved); flow.alreadyOpen("x")
        XCTAssertEqual(log, ["ask", "request", "cross 1"])
    }
    func testFailureAfterFinger() {
        flow.begin(1); answer?(.approved); flow.ready(key: Data()); flow.failed("x"); flow.failed("x")
        XCTAssertEqual(log, ["ask", "request", "password", "cross 1", "tell true"])
        time += 20
        log = []; flow.begin(nil); answer?(.approved); pass(26)
        XCTAssertEqual(log, ["ask", "request", "tell false"], "from the menu: message only")
    }
}
