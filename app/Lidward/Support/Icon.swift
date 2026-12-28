import SwiftUI

/// Shapes as the path data of an SVG, which macOS draws sharp at any size: what
/// is filled, where a shape in a shape is a hole, and lines with round ends.
struct Drawing {
    var fill = ""
    var line = ""
    var weight = 1.5
    /// Of the lines.
    var opacity = 1.0

    /// The part of the grid from there, in the colour of the text around it.
    func image(x: CGFloat = 0, y: CGFloat = 0, width: CGFloat = 20, height: CGFloat = 20) -> NSImage {
        let svg = """
            <svg xmlns="http://www.w3.org/2000/svg" width="\(width)" height="\(height)" \
            viewBox="\(x) \(y) \(width) \(height)">\
            <path fill="none" stroke="black" stroke-width="\(weight)" stroke-opacity="\(opacity)" \
            stroke-linecap="round" stroke-linejoin="round" d="\(line)"/>\
            <path fill-rule="evenodd" d="\(fill)"/></svg>
            """
        let image = NSImage(data: Data(svg.utf8)) ?? NSImage()
        image.size = NSSize(width: width, height: height)
        image.isTemplate = true
        return image
    }

    /// A rectangle with round corners, or a circle.
    static func box(_ x: Double, _ y: Double, _ width: Double, _ height: Double, _ r: Double) -> String {
        let (w, h) = (width - 2 * r, height - 2 * r)
        return "M\(x + r) \(y)h\(w)a\(r) \(r) 0 0 1 \(r) \(r)v\(h)a\(r) \(r) 0 0 1 \(-r) \(r)h\(-w)"
            + "a\(r) \(r) 0 0 1 \(-r) \(-r)v\(-h)a\(r) \(r) 0 0 1 \(r) \(-r)z"
    }
}

/// Every symbol in the windows, in one style: lines of 1.5 on a grid of 20.
/// None of them is Apple's.
enum Icon: Hashable {
    // The Mac.
    case open, closed, temperature
    case battery(Int)
    /// The battery with external power connected.
    case powered
    // Times, next to semibold text.
    case unlimited, power
    // Settings.
    case gear, pause, gauge, apps, tool, log
    // The log.
    case paused, trouble, slept, woke, update, display

    private static var cache: [Icon: NSImage] = [:]

    var image: NSImage {
        if let image = Self.cache[self] { return image }
        // The thermometer is narrow, and the text next to it starts as close.
        let image = self == .temperature ? drawing.image(x: 5, width: 10) : drawing.image()
        Self.cache[self] = image
        return image
    }

    /// As wide as it is drawn, so that text next to it can't squeeze it.
    func view(_ height: CGFloat) -> some View {
        Image(nsImage: image).resizable().frame(width: height * image.size.width / image.size.height, height: height)
    }

    var drawing: Drawing {
        let box = Drawing.box
        let disc = box(2.75, 2.75, 14.5, 14.5, 7.25)
        let deck =
            "M1 13.4a.4.4 0 0 1 .4-.4h5.74a.3.3 0 0 1 .25.14l.47.72a.3.3 0 0 0 .25.14h3.78a.3.3 0 0 0 .25-.14l.47-.72"
            + "a.3.3 0 0 1 .25-.14h5.74a.4.4 0 0 1 .4.4v.2a1.9 1.9 0 0 1-1.9 1.9H2.9A1.9 1.9 0 0 1 1 13.6z"
        return switch self {
        case .open: Drawing(fill: deck, line: box(3.25, 2.75, 13.5, 8, 1.75))
        // Faint where the screen was.
        case .closed:
            Drawing(
                fill: deck
                    + "M1 11.4a1.9 1.9 0 0 1 1.9-1.9h14.2a1.9 1.9 0 0 1 1.9 1.9.35.35 0 0 1-.35.35H1.35A.35.35 0 0 1 1 11.4z",
                line: "M3.25 7.25V4.5A1.75 1.75 0 0 1 5 2.75h10a1.75 1.75 0 0 1 1.75 1.75v2.75", opacity: 0.4)
        case .temperature:
            Drawing(
                fill:
                    "M7 4.25a3 3 0 0 1 6 0v6.13a4.4 4.4 0 1 1-6 0zM8.5 4.25v4.5a1.5 1.5 0 0 0 3 0v-4.5a1.5 1.5 0 0 0-3 0z"
            )
        case .battery(let level):
            Drawing(
                fill: box(3.75, 7.25, max(2.2, 10.5 * Double(min(level, 100)) / 100), 5.5, 1.1),
                line: box(1.75, 5.25, 14.5, 9.5, 2.75) + "M18.75 8.9v2.2")
        case .powered:
            Drawing(
                fill: "M10.03 5.74a.45.45 0 0 0-.8-.34L5.62 10.1a.5.5 0 0 0 .39.8h2.26a.2.2 0 0 1 .19.23l-.49 3.13"
                    + "a.45.45 0 0 0 .8.34l3.61-4.7a.5.5 0 0 0-.39-.8H9.73a.2.2 0 0 1-.19-.23z",
                line: "M6.81 5.25H4.5A2.75 2.75 0 0 0 1.75 8v4a2.75 2.75 0 0 0 2.75 2.75h1.37"
                    + "M12.13 5.25h1.37A2.75 2.75 0 0 1 16.25 8v4a2.75 2.75 0 0 1-2.75 2.75h-2.31M18.75 8.9v2.2")
        case .unlimited:
            Drawing(
                line: "M10 10C8.1 7.5 6.8 6.2 5.1 6.2a3.8 3.8 0 0 0 0 7.6C6.8 13.8 8.1 12.5 10 10s3.2-3.8 4.9-3.8"
                    + "a3.8 3.8 0 0 1 0 7.6C13.2 13.8 11.9 12.5 10 10z", weight: 1.9)
        case .power:
            Drawing(
                line: "M17.5 7h-3.83M17.5 13h-3.83M13.67 3.4v13.2M13.67 4.9h-2.3a5.1 5.1 0 0 0 0 10.2h2.3M6.27 10H2.5",
                weight: 1.9)
        case .gear:
            Drawing(
                line:
                    "M7.8 4.93a.8.8 0 0 0 .39-.66l.04-.91a.9.9 0 0 1 .9-.86h1.74a.9.9 0 0 1 .9.86l.04.91a.8.8 0 0 0 .39.66"
                    + "l1.09.62a.8.8 0 0 0 .77.02l.81-.42a.9.9 0 0 1 1.19.35l.87 1.5a.9.9 0 0 1-.3 1.21l-.76.49a.8.8 0 0 0-.37.67"
                    + "v1.26a.8.8 0 0 0 .37.67l.76.49a.9.9 0 0 1 .3 1.21l-.87 1.5a.9.9 0 0 1-1.19.35l-.81-.42a.8.8 0 0 0-.77.02"
                    + "l-1.09.62a.8.8 0 0 0-.39.66l-.04.91a.9.9 0 0 1-.9.86H9.13a.9.9 0 0 1-.9-.86l-.04-.91a.8.8 0 0 0-.39-.66"
                    + "l-1.09-.62a.8.8 0 0 0-.77-.02l-.81.42a.9.9 0 0 1-1.19-.35l-.87-1.5a.9.9 0 0 1 .3-1.21l.76-.49a.8.8 0 0 0 .37-.67"
                    + "V9.37a.8.8 0 0 0-.37-.67l-.76-.49A.9.9 0 0 1 3.07 7l.87-1.5a.9.9 0 0 1 1.19-.35l.81.42a.8.8 0 0 0 .77-.02z"
                    + box(7.75, 7.75, 4.5, 4.5, 2.25))
        case .pause: Drawing(line: disc + "M8 7.5v5M12 7.5v5")
        case .gauge:
            Drawing(
                fill: "M9 9.45l3.73-2.41a.65.65 0 0 1 .93.84l-2.01 3.96A1.85 1.85 0 1 1 9 9.45z",
                line: "M5.34 16.55a7.25 7.25 0 1 1 9.32 0")
        case .apps:
            Drawing(
                fill: box(11.5, 2.5, 6, 6, 2),
                line: box(2.75, 2.75, 5.5, 5.5, 1.75) + box(2.75, 11.75, 5.5, 5.5, 1.75)
                    + box(11.75, 11.75, 5.5, 5.5, 1.75))
        case .tool: Drawing(line: box(1.75, 3.75, 16.5, 12.5, 2.75) + "M5.5 7.5 8 10l-2.5 2.5M10.5 12.5H14")
        case .log: Drawing(line: box(3.75, 1.75, 12.5, 16.5, 2.75) + "M7.25 6.5h5.5M7.25 10h5.5M7.25 13.5h3")
        case .paused: Drawing(fill: box(2, 2, 16, 16, 8) + box(7, 6.5, 2, 7, 1) + box(11, 6.5, 2, 7, 1))
        case .trouble:
            Drawing(
                fill: "M7.92 3.68a2.4 2.4 0 0 1 4.16 0l5.93 10.22a2.4 2.4 0 0 1-2.08 3.6H4.07a2.4 2.4 0 0 1-2.08-3.6z"
                    + box(9, 6.25, 2, 5.5, 1) + box(8.85, 13.05, 2.3, 2.3, 1.15))
        case .slept: Drawing(line: "M16.93 10.82a7.25 7.25 0 1 1-7.75-7.75 5.5 5.5 0 0 0 7.75 7.75z")
        case .woke:
            Drawing(
                fill: box(6.5, 6.5, 7, 7, 3.5),
                line: "M15.75 10h1.5M14.07 14.07l1.06 1.06M10 15.75v1.5M5.93 14.07l-1.06 1.06M4.25 10h-1.5"
                    + "M5.93 5.93 4.87 4.87M10 4.25v-1.5M14.07 5.93l1.06-1.06")
        case .display:
            Drawing(
                fill: "M7.6 14.5h4.8l.6 2.1a.7.7 0 0 1-.67.9H7.67a.7.7 0 0 1-.67-.9z",
                line: box(1.75, 2.75, 16.5, 11, 2))
        case .update: Drawing(line: disc + "M10 6.25v7.25M7 10.5l3 3 3-3")
        }
    }
}
