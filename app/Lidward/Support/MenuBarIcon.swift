import AppKit

/// A lighthouse, for the “ward” in Lidward: beams while the Mac is kept awake,
/// an empty lantern while it may sleep, and a mark when something needs a look.
enum MenuBarIcon {
    enum Glyph: String, CaseIterable {
        case on, off, alert
    }

    static let size = NSSize(width: 22, height: 18)
    private static var cache: [String: NSImage] = [:]

    static func image(_ g: Glyph, scale: CGFloat = 1) -> NSImage {
        let key = "\(g.rawValue)@\(scale)"
        if let image = cache[key] { return image }
        let image = NSImage(size: NSSize(width: size.width * scale, height: size.height * scale), flipped: true) { _ in
            let t = NSAffineTransform()
            t.scale(by: scale)
            t.concat()
            draw(g)
            return true
        }
        image.isTemplate = true
        cache[key] = image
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
        let x: CGFloat = g == .alert ? -3 : 0
        shape([(9.2 + x, 2.6), (11 + x, 0.9), (12.8 + x, 2.6)])
        bar(7.7 + x, 6.1, 6.6, 1.4)
        // A gap in the tower keeps it a lighthouse at a glance.
        shape([(9.1 + x, 8.5), (12.9 + x, 8.5), (13.3 + x, 10.7), (8.7 + x, 10.7)], round: 0.5)
        shape([(8.4 + x, 12.2), (13.6 + x, 12.2), (14.2 + x, 15.8), (7.8 + x, 15.8)], round: 0.5)
        bar(5.7 + x, 16.2, 10.6, 1.6)
        switch g {
        case .on:
            bar(9.7, 3.4, 2.6, 2.4)
            shape([(7.6, 4.2), (1.4, 1.9), (1.4, 6.9), (7.6, 4.9)])
            shape([(14.4, 4.2), (20.6, 1.9), (20.6, 6.9), (14.4, 4.9)])
        case .off:
            bar(9.2, 3, 0.9, 3.4)
            bar(11.9, 3, 0.9, 3.4)
        case .alert:
            bar(6.7, 3.4, 2.6, 2.4)
            bar(16.4, 4, 2.2, 6.8)
            NSBezierPath(ovalIn: NSRect(x: 16.3, y: 12.4, width: 2.4, height: 2.4)).fill()
        }
    }
}
