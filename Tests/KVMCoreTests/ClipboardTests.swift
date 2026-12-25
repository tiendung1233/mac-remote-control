import AppKit
import XCTest
@testable import KVMCore

final class ClipboardTests: XCTestCase {
    // Private pasteboards: the real clipboard is never touched.
    private let a = NSPasteboard.withUniqueName(), b = NSPasteboard.withUniqueName()
    private var left: ClipboardSync!, right: ClipboardSync!, chunks = 0

    override func setUp() {
        left = ClipboardSync(pasteboard: a, queue: .main); right = ClipboardSync(pasteboard: b, queue: .main)
        wire(left, to: right); wire(right, to: left)
        for s in [left!, right!] { s.setEnabled(true); s.setConnected(true) }
        settle()
    }
    override func tearDown() { a.releaseGlobally(); b.releaseGlobally() }

    private func wire(_ x: ClipboardSync, to y: ClipboardSync) {
        x.send = { [unowned self, unowned y] m, done in
            guard case let .clipboard(id, last, d) = m else { return XCTFail("unexpected message") }
            chunks += 1
            y.receive(id: id, last: last, data: d)
            done(true)
        }
    }
    private func settle() {
        for _ in 0..<3 { left.poll(); right.poll(); RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15)) }
    }
    private func copy(_ s: String, to p: NSPasteboard) { p.clearContents(); p.setString(s, forType: .string) }

    func testBothDirectionsWithoutEcho() {
        copy("Tiếng Việt 👋", to: a); settle()
        XCTAssertEqual(b.string(forType: .string), "Tiếng Việt 👋")
        copy("ngược lại", to: b); settle()
        XCTAssertEqual(a.string(forType: .string), "ngược lại")
        XCTAssertEqual(chunks, 2, "a received copy must not bounce back")
    }
    func testClipboardManagerRewriteIsNotANewCopy() {
        copy("one", to: a); settle()
        copy("one", to: b) // a manager on the other Mac rewrites it...
        copy("two", to: a) // ...just before the next copy arrives
        left.poll(); settle()
        XCTAssertEqual(a.string(forType: .string), "two")
        XCTAssertEqual(b.string(forType: .string), "two")
        XCTAssertEqual(chunks, 2)
    }
    func testBigImageArrivesIntact() {
        var png = Data(count: 1_000_000)
        png.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        a.clearContents(); a.setData(png, forType: .png); settle()
        XCTAssertEqual(b.data(forType: .png), png)
        XCTAssertGreaterThan(chunks, 30)
    }
    func testTiffIsSentAsPng() {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        a.clearContents(); a.setData(rep.tiffRepresentation!, forType: .tiff); settle()
        XCTAssertEqual(b.data(forType: .png).flatMap(NSBitmapImageRep.init(data:))?.pixelsWide, 4)
    }
    func testSecretsAndFilesStayHere() {
        copy("before", to: b); settle()
        copy("hunter2", to: a); a.setString("", forType: .init("org.nspasteboard.ConcealedType")); settle()
        a.clearContents(); a.setString("file:///tmp/x", forType: .fileURL); a.setString("x", forType: .string); settle()
        XCTAssertEqual(b.string(forType: .string), "before")
    }
    func testSwitchedOffSendsAndAcceptsNothing() {
        left.setEnabled(false)
        copy("a", to: a); settle(); XCTAssertNil(b.string(forType: .string))
        copy("b", to: b); settle(); XCTAssertEqual(a.string(forType: .string), "a")
        left.setEnabled(true); settle()
        XCTAssertEqual(b.string(forType: .string), "b", "copies made while off stay private")
    }
    func testCopyWhileOfflineGoesOutAfterReconnect() {
        left.setConnected(false)
        copy("later", to: a); settle(); XCTAssertNil(b.string(forType: .string))
        left.setConnected(true); settle()
        XCTAssertEqual(b.string(forType: .string), "later")
    }
    func testAssemblerDropsOversizedAndStaleTransfers() {
        var x = ClipboardAssembler()
        XCTAssertNil(x.add(id: 1, last: false, data: Data([1])))
        XCTAssertEqual(x.add(id: 2, last: true, data: Data([2])), Data([2]))
        XCTAssertNil(x.add(id: 3, last: true, data: Data(count: Wire.maxClipboard + 1)))
    }
    func testGarbageIsNotWritten() {
        copy("keep", to: a)
        XCTAssertNil(ClipboardContent.write(Data([1, 2, 3]), to: a))
        XCTAssertEqual(a.string(forType: .string), "keep")
    }
}
