import AppKit

enum MenuBarIcon {
    enum Glyph: String, CaseIterable {
        case sun, moon, alert
    }

    static func glyph(for s: DaemonStatus) -> Glyph {
        if !s.running || s.issue != nil || s.externalHold || s.needsServiceUpdate
            || ["thermal", "battery-low"].contains(s.phase)
        {
            return .alert
        }
        return s.holding ? .sun : .moon
    }

    private static var cache: [Glyph: NSImage] = [:]

    static func image(_ g: Glyph) -> NSImage {
        if let i = cache[g] { return i }
        let i = NSImage(size: NSSize(width: 20, height: 16), flipped: false) { _ in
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

        // Screen and base. The ink spans y 1.25...14.75, centred on the
        // 16 pt canvas, so the glyph sits on the menu bar's centre line
        // like the system icons next to it.
        let screen = NSBezierPath(
            roundedRect: NSRect(x: 3.2, y: 4.25, width: 13.6, height: 9.8), xRadius: 1.9, yRadius: 1.9)
        screen.lineWidth = 1.4
        screen.stroke()
        NSBezierPath(roundedRect: NSRect(x: 0.6, y: 1.25, width: 18.8, height: 1.8), xRadius: 0.9, yRadius: 0.9).fill()

        let c = NSPoint(x: 10, y: 9.15)
        switch g {
        case .sun:
            NSBezierPath(ovalIn: NSRect(x: c.x - 1.6, y: c.y - 1.6, width: 3.2, height: 3.2)).fill()
            let rays = NSBezierPath()
            rays.lineWidth = 1.0
            rays.lineCapStyle = .round
            for k in 0..<8 {
                let a = Double(k) * .pi / 4
                rays.move(to: NSPoint(x: c.x + 2.5 * cos(a), y: c.y + 2.5 * sin(a)))
                rays.line(to: NSPoint(x: c.x + 3.3 * cos(a), y: c.y + 3.3 * sin(a)))
            }
            rays.stroke()
        case .moon:
            NSBezierPath(ovalIn: NSRect(x: c.x - 2.6, y: c.y - 2.6, width: 5.2, height: 5.2)).fill()
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            NSBezierPath(ovalIn: NSRect(x: c.x - 1.3, y: c.y - 1.5, width: 4.6, height: 4.6)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
        case .alert:
            NSBezierPath(
                roundedRect: NSRect(x: c.x - 0.75, y: c.y - 0.4, width: 1.5, height: 3.6), xRadius: 0.75, yRadius: 0.75
            ).fill()
            NSBezierPath(ovalIn: NSRect(x: c.x - 0.85, y: c.y - 3.0, width: 1.7, height: 1.7)).fill()
        }
    }
}
