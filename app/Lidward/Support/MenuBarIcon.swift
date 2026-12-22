import AppKit

/// A closed laptop seen from the front, with light above it while it stays on.
enum MenuBarIcon {
    enum Glyph: String, CaseIterable {
        case on, off, alert
    }

    static let size = NSSize(width: 20, height: 17)

    static func glyph(for s: DaemonStatus) -> Glyph {
        if !s.running || s.issue != nil || s.externalHold || s.needsServiceUpdate || s.protecting { return .alert }
        return s.holding ? .on : .off
    }

    private static var cache: [Glyph: NSImage] = [:]

    static func image(_ g: Glyph) -> NSImage {
        if let i = cache[g] { return i }
        let i = NSImage(size: size, flipped: true) { _ in
            draw(g)
            return true
        }
        i.isTemplate = true
        cache[g] = i
        return i
    }

    private static func draw(_ g: Glyph) {
        NSColor.black.setStroke()
        NSColor.black.setFill()
        func bar(_ rect: NSRect) {
            let radius = min(rect.width, rect.height) / 2
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        }
        bar(NSRect(x: 1, y: 11.6, width: 18, height: 3.4))
        switch g {
        case .on:
            let rays = NSBezierPath()
            rays.lineWidth = 1.5
            rays.lineCapStyle = .round
            for degrees in [-64.0, -32, 0, 32, 64] {
                let a = degrees * .pi / 180
                rays.move(to: NSPoint(x: 10 + 4.6 * sin(a), y: 11 - 4.6 * cos(a)))
                rays.line(to: NSPoint(x: 10 + 8.2 * sin(a), y: 11 - 8.2 * cos(a)))
            }
            rays.stroke()
        case .off: break
        case .alert:
            bar(NSRect(x: 9.1, y: 2, width: 1.8, height: 4.8))
            bar(NSRect(x: 9, y: 7.9, width: 2, height: 2))
        }
    }
}
