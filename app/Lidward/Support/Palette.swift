import SwiftUI

/// The panel's colours as plain numbers, so the design check can measure the
/// same values the panel draws.
struct Palette {
    struct Tone: Equatable {
        let red: Double
        let green: Double
        let blue: Double
        var alpha = 1.0

        static func white(_ level: Double, _ alpha: Double = 1) -> Tone {
            Tone(red: level, green: level, blue: level, alpha: alpha)
        }

        func over(_ base: Tone) -> Tone {
            func mix(_ top: Double, _ bottom: Double) -> Double { top * alpha + bottom * (1 - alpha) }
            return Tone(red: mix(red, base.red), green: mix(green, base.green), blue: mix(blue, base.blue))
        }

        var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha) }
    }

    let background: Tone
    let fill: Tone
    let line: Tone
    let text: Tone
    let secondary: Tone
    /// Switched-off conditions.
    let dim: Tone
    let amber: Tone
    /// Text on an amber tile.
    let onAmber: Tone
    let warning: Tone

    static let dark = Palette(
        background: Tone(red: 0.125, green: 0.125, blue: 0.135), fill: .white(1, 0.07), line: .white(1, 0.11),
        text: .white(1, 0.94), secondary: .white(1, 0.64), dim: .white(1, 0.58),
        amber: Tone(red: 1, green: 0.76, blue: 0.36), onAmber: Tone(red: 0.16, green: 0.10, blue: 0),
        warning: Tone(red: 1, green: 0.45, blue: 0.35))
    static let light = Palette(
        background: .white(0.98), fill: .white(0, 0.05), line: .white(0, 0.10),
        text: .white(0, 0.88), secondary: .white(0, 0.62), dim: .white(0, 0.60),
        amber: Tone(red: 0.62, green: 0.35, blue: 0), onAmber: .white(1),
        warning: Tone(red: 0.78, green: 0.18, blue: 0.10))

    static func of(_ scheme: ColorScheme) -> Palette { scheme == .dark ? dark : light }

    // The stage stays dark in both appearances, like a room at night.
    static let stage = Tone(red: 0.065, green: 0.065, blue: 0.075)
    static let glow = Tone(red: 1, green: 0.80, blue: 0.45)
    static let core = Tone(red: 1, green: 0.95, blue: 0.84)
    static let hot = Tone(red: 1, green: 0.42, blue: 0.32)
}
