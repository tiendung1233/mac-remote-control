import AppKit
import KVMCore

/// Little drawing of both screens: the MacBook (outlined) with the Mac mini (filled) on the chosen side.
enum EdgePicture {
    static func image(_ edge: Edge) -> NSImage {
        let size = NSSize(width: 44, height: 36)
        let i = NSImage(size: size, flipped: true) { _ in
            let book = NSSize(width: 18, height: 12), mini = NSSize(width: 18, height: 12), gap: CGFloat = 3
            let vertical = edge == .top || edge == .bottom
            let total = vertical ? book.height + gap + mini.height : book.width + gap + mini.width
            var a = NSRect(origin: .zero, size: book), b = NSRect(origin: .zero, size: mini)
            if vertical {
                a.origin.x = (size.width - a.width) / 2; b.origin.x = a.origin.x
                let y = (size.height - total) / 2
                b.origin.y = edge == .top ? y : y + a.height + gap
                a.origin.y = edge == .top ? y + b.height + gap : y
            } else {
                a.origin.y = (size.height - a.height) / 2; b.origin.y = a.origin.y
                let x = (size.width - total) / 2
                b.origin.x = edge == .left ? x : x + a.width + gap
                a.origin.x = edge == .left ? x + b.width + gap : x
            }
            NSColor.black.set()
            let outline = NSBezierPath(roundedRect: a.insetBy(dx: 0.75, dy: 0.75), xRadius: 2, yRadius: 2)
            outline.lineWidth = 1.5
            outline.stroke()
            if edge != .none { NSBezierPath(roundedRect: b, xRadius: 2, yRadius: 2).fill() }
            return true
        }
        i.isTemplate = true
        return i
    }
}
