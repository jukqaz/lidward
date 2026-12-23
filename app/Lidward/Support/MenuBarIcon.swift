import AppKit

/// The app icon in one colour, a lighthouse on a closed laptop: beams while the
/// Mac is kept awake, an empty lantern while it may sleep, and a mark when
/// something needs a look.
enum MenuBarIcon {
    enum Glyph: CaseIterable {
        case on, off, alert
    }

    static let size = NSSize(width: 22, height: 18)
    private static var cache: [Glyph: NSImage] = [:]

    static func image(_ g: Glyph) -> NSImage {
        if let image = cache[g] { return image }
        let image = NSImage(size: size, flipped: true) { _ in
            draw(g)
            return true
        }
        image.isTemplate = true
        cache[g] = image
        return image
    }

    private static func shape(_ points: [(CGFloat, CGFloat)], round: CGFloat = 0.8) {
        guard let first = points.first else { return }
        let p = NSBezierPath()
        p.move(to: NSPoint(x: first.0, y: first.1))
        for q in points.dropFirst() { p.line(to: NSPoint(x: q.0, y: q.1)) }
        p.close()
        p.lineWidth = round
        p.lineJoinStyle = .round
        p.fill()
        p.stroke()
    }

    private static func bar(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
        let r = min(w, h) / 2
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r).fill()
    }

    private static func draw(_ g: Glyph) {
        NSColor.black.set()
        let x: CGFloat = g == .alert ? -2.8 : 0
        shape([(8.7 + x, 3.2), (11 + x, 1), (13.3 + x, 3.2)])
        bar(7.2 + x, 6.9, 7.6, 1.4)
        // A gap in the tower keeps it a lighthouse at a glance.
        shape([(9 + x, 8), (13 + x, 8), (13.3 + x, 10.6), (8.7 + x, 10.6)], round: 0.5)
        shape([(8.5 + x, 12.2), (13.5 + x, 12.2), (13.9 + x, 14.9), (8.1 + x, 14.9)], round: 0.5)
        bar(3 + x, 16.1, 16, 1.7)
        switch g {
        case .on:
            bar(9.5, 4, 3, 2.5)
            shape([(7.6, 4.9), (1, 2.4), (1, 8), (7.6, 5.6)])
            shape([(14.4, 4.9), (21, 2.4), (21, 8), (14.4, 5.6)])
        case .off:
            bar(9, 3.6, 0.9, 3.6)
            bar(12.1, 3.6, 0.9, 3.6)
        case .alert:
            bar(6.7, 4, 3, 2.5)
            bar(17.6, 2.6, 2.4, 7.4)
            NSBezierPath(ovalIn: NSRect(x: 17.5, y: 11.6, width: 2.6, height: 2.6)).fill()
        }
    }
}
