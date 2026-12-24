import AppKit

/// The mark of Lidward: a Mac with its eyes open while it is kept awake. One
/// drawing covers every state, solid while on and only lines while it may sleep.
enum MenuBarIcon {
    enum Glyph: CaseIterable {
        case on, off, pause, alert
        /// On for as long as power is connected.
        case onPower
        /// Needs a look, and still keeps the Mac awake.
        case alertOn
    }

    /// The same for every state, so that the icons next to it stay.
    static let size = NSSize(width: 18, height: 18)
    /// Where the time left starts, next to the mark.
    private static let timeStart: CGFloat = 20
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
    private static let images = Dictionary(
        uniqueKeysWithValues: Glyph.allCases.map { ($0, drawing($0).image(width: size.width, height: size.height)) })

    static func image(_ g: Glyph) -> NSImage { images[g] ?? NSImage() }

    /// With the time left, its seconds fainter, as in the panel.
    static func image(_ g: Glyph, time: String) -> NSImage {
        let text = NSMutableAttributedString(string: time, attributes: [.font: font])
        if !time.hasPrefix("0:") {
            text.addAttribute(
                .foregroundColor, value: NSColor.black.withAlphaComponent(0.6),
                range: NSRange(location: time.utf16.count - 3, length: 3))
        }
        let bounds = text.size()
        let width = (timeStart + bounds.width).rounded(.up)
        let image = NSImage(size: NSSize(width: width, height: size.height), flipped: false) { _ in
            image(g).draw(in: NSRect(origin: .zero, size: size))
            text.draw(at: NSPoint(x: timeStart, y: (size.height - bounds.height) / 2))
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Every change redraws the menu bar on each screen, so only what differs
    /// is set.
    static func show(_ state: MenuSnapshot, in button: NSButton) {
        let look = "\(state.glyph) \(state.menuTime ?? "")"
        if button.image == nil || button.identifier?.rawValue != look {
            button.image = state.menuTime.map { image(state.glyph, time: $0) } ?? image(state.glyph)
            button.identifier = .init(look)
        }
        let label = "Lidward, " + state.spoken
        if button.accessibilityLabel() != label { button.setAccessibilityLabel(label) }
    }

    /// On a grid of 18, whose lines fall on whole pixels at 2x.
    static func drawing(_ g: Glyph) -> Drawing {
        let box = Drawing.box
        let lid = "M4.25 2h9.5A2.25 2.25 0 0 1 16 4.25v7.25a1 1 0 0 1-1 1H3a1 1 0 0 1-1-1v-7.25A2.25 2.25 0 0 1 4.25 2z"
        let glass = "M4.25 3.5h9.5a.75.75 0 0 1 .75.75v6.75H3.5v-6.75a.75.75 0 0 1 .75-.75z"
        let deck =
            "M1.4 14h5.2l.4.5h4l.4-.5h5.2a.4.4 0 0 1 .4.4v.1a1.5 1.5 0 0 1-1.5 1.5h-13A1.5 1.5 0 0 1 1 14.5v-.1"
            + "a.4.4 0 0 1 .4-.4z"
        let (solid, empty) = (deck + lid, deck + lid + glass)
        return switch g {
        case .on: Drawing(fill: solid + box(4, 5, 3, 5, 1.5) + box(11, 5, 3, 5, 1.5))
        case .off:
            Drawing(fill: empty, line: "M5.3 7.05c.6.95 1.8.95 2.4 0M10.3 7.05c.6.95 1.8.95 2.4 0", weight: 1.3)
        case .pause: Drawing(fill: empty + box(6, 5, 2, 5, 0.7) + box(10, 5, 2, 5, 0.7))
        case .alert: Drawing(fill: empty + box(8, 4.65, 2, 3.1, 0.9) + box(8, 9, 2, 1.5, 0.75))
        // A plug.
        case .onPower:
            Drawing(
                fill: solid
                    + "M4.95 6.5h.66A3.1 3.1 0 0 1 8.6 4.25H10a.5.5 0 0 1 .5.5V5H13a.75.75 0 0 1 0 1.5h-2.5V8H13"
                    + "a.75.75 0 0 1 0 1.5h-2.5v.25a.5.5 0 0 1-.5.5H8.6A3.1 3.1 0 0 1 5.61 8h-.66a.75.75 0 0 1 0-1.5z")
        case .alertOn: Drawing(fill: solid + box(8, 4.25, 2, 3.65, 0.9) + box(8, 9.15, 2, 1.75, 0.875))
        }
    }
}
