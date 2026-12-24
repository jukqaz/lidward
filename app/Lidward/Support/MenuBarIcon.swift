import AppKit

/// The app icon in one colour, a lighthouse on a closed laptop: beams while the
/// Mac is kept awake, an empty lantern while it may sleep, two bars during a
/// pause, and a mark when something needs a look.
enum MenuBarIcon {
    enum Glyph: CaseIterable {
        case on, off, pause, alert
    }

    /// Next to the lighthouse, while no time counts down there.
    enum Badge: String {
        case unlimited = "infinity"
        case power = "powerplug.fill"
    }

    static let size = NSSize(width: 22, height: 18)
    private static let gap: CGFloat = 4
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 0, weight: .medium)
    private static var cache: [String: NSImage] = [:]

    static func image(_ g: Glyph, _ badge: Badge? = nil) -> NSImage {
        let key = "\(g) \(badge?.rawValue ?? "")"
        if let image = cache[key] { return image }
        let symbol = badge.flatMap {
            NSImage(systemSymbolName: $0.rawValue, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        }
        let width = size.width + (symbol.map { gap + $0.size.width } ?? 0)
        let image = NSImage(size: NSSize(width: width, height: size.height), flipped: true) { _ in
            draw(g)
            if let symbol {
                let (w, h) = (symbol.size.width, symbol.size.height)
                symbol.draw(
                    in: NSRect(x: width - w, y: (size.height - h) / 2, width: w, height: h), from: .zero,
                    operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            return true
        }
        image.isTemplate = true
        cache[key] = image
        return image
    }

    /// The icon and how long it stays on. Every change redraws the menu bar on
    /// each screen, so only what differs is set.
    static func show(_ state: MenuSnapshot, in button: NSButton) {
        let (badge, time): (Badge?, String) =
            switch state.stay {
            case .time(let text): (nil, text)
            case .unlimited: (.unlimited, "")
            case .power: (.power, "")
            case nil: (nil, "")
            }
        func set<V: Equatable>(_ path: ReferenceWritableKeyPath<NSButton, V>, _ value: V) {
            if button[keyPath: path] != value { button[keyPath: path] = value }
        }
        set(\.imagePosition, time.isEmpty ? .imageOnly : .imageLeading)
        set(\.image, image(state.glyph, badge))
        set(\.font, font)
        // A little room between the two.
        set(\.title, time.isEmpty ? "" : "\u{2009}" + time)
        let label = "Lidward, \(state.status.title), \(state.serviceStep?.note ?? state.status.summary)"
        if button.accessibilityLabel() != label { button.setAccessibilityLabel(label) }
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
        let x: CGFloat = g == .alert || g == .pause ? -2.8 : 0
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
        case .pause:
            bar(6.7, 4, 3, 2.5)
            bar(16, 4, 2, 9)
            bar(20, 4, 2, 9)
        case .alert:
            bar(6.7, 4, 3, 2.5)
            bar(17.6, 2.6, 2.4, 7.4)
            NSBezierPath(ovalIn: NSRect(x: 17.5, y: 11.6, width: 2.6, height: 2.6)).fill()
        }
    }
}
