import SwiftUI

/// Lidward's own colours as plain numbers, so the design check can measure the
/// same values the panel draws. Text and controls use the system's.
enum Palette {
    struct Tone: Equatable {
        let red: Double
        let green: Double
        let blue: Double

        init(_ hex: UInt) {
            red = Double(hex >> 16 & 255) / 255
            green = Double(hex >> 8 & 255) / 255
            blue = Double(hex & 255) / 255
        }

        var color: Color { color(1) }
        func color(_ opacity: Double) -> Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: opacity) }
    }

    /// Sunlight, dark enough for white text.
    static func accent(_ scheme: ColorScheme) -> Tone { scheme == .dark ? Tone(0xB4560A) : Tone(0xB85400) }
    static let waiting = Tone(0x6E6E73)
    static func alert(_ scheme: ColorScheme) -> Tone { scheme == .dark ? Tone(0xD93A40) : Tone(0xD70015) }

    static func above(_ sky: MenuSnapshot.Sky, _ scheme: ColorScheme) -> [Tone] {
        switch (sky, scheme) {
        case (.day, .dark): [Tone(0x1E2F6E), Tone(0x5A4C96), Tone(0xD9736B), Tone(0xFFB765)]
        case (.day, _): [Tone(0x3E86F7), Tone(0x86B6FF), Tone(0xFFD2B0), Tone(0xFFE29A)]
        case (.night, .dark): [Tone(0x070A20), Tone(0x121A44), Tone(0x2B2F68)]
        case (.night, _): [Tone(0x2B3A7E), Tone(0x5566B0), Tone(0x8E93CF), Tone(0xC0B4DC)]
        case (.cloudy, .dark): [Tone(0x252B38), Tone(0x434A5A), Tone(0x7D6259), Tone(0xA9674F)]
        case (.cloudy, _): [Tone(0x7F8DA3), Tone(0xA9B2C0), Tone(0xE0BFA6), Tone(0xE9A889)]
        }
    }

    static func below(_ sky: MenuSnapshot.Sky, _ scheme: ColorScheme) -> [Tone] {
        switch (sky, scheme) {
        case (.day, .dark): [Tone(0xC8703F), Tone(0x5B3157), Tone(0x221C48), Tone(0x11122C)]
        case (.day, _): [Tone(0xFFCF8A), Tone(0xF7A98B), Tone(0x8FAEEA), Tone(0x5E8FEA)]
        case (.night, .dark): [Tone(0x23285C), Tone(0x12163A), Tone(0x090B1E)]
        case (.night, _): [Tone(0xA9A3D6), Tone(0x7079BE), Tone(0x4C5AA5)]
        case (.cloudy, .dark): [Tone(0x8A5646), Tone(0x3F3F4B), Tone(0x232833)]
        case (.cloudy, _): [Tone(0xDDA38A), Tone(0xA9A4AE), Tone(0x8793A8)]
        }
    }
}
