import SwiftUI

/// One mark for every state: the lighthouse, and what goes in the place of its
/// light. Solid while the Mac is kept awake, only lines while it may sleep.
enum MenuBarIcon {
    enum Glyph: CaseIterable {
        case on, off, pause, alert
        /// On for as long as power is connected.
        case onPower
        /// Needs a look, and still keeps the Mac awake.
        case alertOn
    }

    /// The same for every state, so that the icons next to it stay.
    static let size = NSSize(width: Lighthouse.grid, height: Lighthouse.grid)
    /// Where the time left starts, instead of the light.
    private static let timeStart: CGFloat = 12
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
    private static var cache: [Glyph: NSImage] = [:]

    static func image(_ g: Glyph) -> NSImage {
        if let image = cache[g] { return image }
        let image = template(width: size.width) {
            fill(paths(g))
            guard g == .onPower,
                let plug = NSImage(systemSymbolName: "powerplug.portrait.fill", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
            else { return }
            let (w, h) = (plug.size.width, plug.size.height)
            plug.draw(
                in: NSRect(x: 14 - w / 2, y: (size.height - h) / 2, width: w, height: h), from: .zero,
                operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        cache[g] = image
        return image
    }

    /// The time left in the place of the light, its seconds fainter, as in the
    /// panel.
    static func image(time: String) -> NSImage {
        let text = NSMutableAttributedString(string: time, attributes: [.font: font])
        if !time.hasPrefix("0:") {
            text.addAttribute(
                .foregroundColor, value: NSColor.black.withAlphaComponent(0.6),
                range: NSRange(location: time.utf16.count - 3, length: 3))
        }
        let bounds = text.size()
        return template(width: (timeStart + bounds.width).rounded(.up)) {
            fill([Lighthouse.lit])
            text.draw(at: NSPoint(x: timeStart, y: (size.height - bounds.height) / 2))
        }
    }

    private static func template(width: CGFloat, _ draw: @escaping () -> Void) -> NSImage {
        let image = NSImage(size: NSSize(width: width, height: size.height), flipped: true) { _ in
            draw()
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func fill(_ paths: [Path]) {
        NSColor.black.set()
        for path in paths { NSBezierPath(cgPath: path.cgPath).fill() }
    }

    /// Every change redraws the menu bar on each screen, so only what differs
    /// is set.
    static func show(_ state: MenuSnapshot, in button: NSButton) {
        let look = state.menuTime ?? "\(state.glyph)"
        if button.image == nil || button.identifier?.rawValue != look {
            button.image = state.menuTime.map(image(time:)) ?? image(state.glyph)
            button.identifier = .init(look)
        }
        let label = "Lidward, " + state.spoken
        if button.accessibilityLabel() != label { button.setAccessibilityLabel(label) }
    }

    private static func paths(_ g: Glyph) -> [Path] {
        switch g {
        case .on: [Lighthouse.lit] + Lighthouse.rays
        case .onPower: [Lighthouse.lit]
        // Nothing is beside it, so it stands in the middle.
        case .off: [Lighthouse.unlit.applying(.init(translationX: Lighthouse.grid / 2 - Lighthouse.tower.midX, y: 0))]
        case .pause: [Lighthouse.unlit, bar(10.75, 5, 2, 8), bar(14.75, 5, 2, 8)]
        case .alert: [Lighthouse.unlit] + mark
        case .alertOn: [Lighthouse.lit] + mark
        }
    }

    private static let mark = [bar(12, 3.5, 2.25, 7), bar(12, 12, 2.25, 2.25)]

    private static func bar(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> Path {
        Path(roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerRadius: width / 2)
    }
}
