import XCTest
@testable import KVMCore

final class UnlockTests: XCTestCase {
    private let secret = Data("mật khẩu 7@".utf8)

    func testOpensOnceOnly() throws {
        var t = UnlockTicket(now: 0)
        let sealed = try UnlockCrypto.seal(secret, for: t.publicKey)
        XCTAssertNil(sealed.range(of: secret))
        XCTAssertEqual(t.open(sealed, now: 1), secret)
        XCTAssertNil(t.open(sealed, now: 1), "a ticket works once")
    }
    func testRefusesLateForeignOrDamaged() throws {
        var late = UnlockTicket(now: 0), other = UnlockTicket(now: 0), bad = UnlockTicket(now: 0)
        XCTAssertNil(late.open(try UnlockCrypto.seal(secret, for: late.publicKey), now: 31))
        XCTAssertNil(other.open(try UnlockCrypto.seal(secret, for: UnlockTicket(now: 0).publicKey), now: 1))
        var sealed = try UnlockCrypto.seal(secret, for: bad.publicKey)
        sealed[sealed.count - 1] ^= 1
        XCTAssertNil(bad.open(sealed, now: 1))
        XCTAssertNil(bad.open(Data(), now: 1))
        XCTAssertThrowsError(try UnlockCrypto.seal(secret, for: Data(count: 5)))
    }
    func testOnlyLetters() {
        for s in ["", "a\nb", "a\tb", "\u{1b}", "\u{7f}", "\u{F700}", String(repeating: "a", count: 257)] { XCTAssertFalse(UnlockCrypto.isTypable(Data(s.utf8)), s.debugDescription) }
        XCTAssertFalse(UnlockCrypto.isTypable(Data([0xff, 0xfe])))
        XCTAssertTrue(UnlockCrypto.isTypable(secret))
    }
    func testWipe() { var d = secret; d.wipe(); XCTAssertTrue(d.isEmpty) }
    func testMessages() throws {
        var d = FrameDecoder()
        let all: [Message] = [.unlockRequest, .unlockReady(key: Data(repeating: 7, count: 32)), .unlock(Data([1, 2])), .unlockResult(.stillLocked)]
        XCTAssertEqual(try d.feed(all.map(Wire.encode).reduce(Data(), +)), all)
    }
}
