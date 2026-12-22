import SwiftUI

/// Lidward is always dark, so each colour has one value. Text and other
/// controls use the system's.
enum Palette {
    /// On, and the next step to take. Goes under black text.
    static let sun = Color(0xFFC94A)
    /// A choice that is off, paused or behind a timer. Goes under black text.
    static let plain = Color(0xD9DEF5)
    static let alert = Color(0xFF7A66)
}

extension Color {
    init(_ hex: UInt) {
        self.init(
            .sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255,
            blue: Double(hex & 255) / 255)
    }
}

extension NSAppearance {
    static let lidward = NSAppearance(named: .darkAqua)
}

extension LinearGradient {
    /// From top to bottom.
    init(_ hexes: UInt...) { self.init(colors: hexes.map { Color($0) }, startPoint: .top, endPoint: .bottom) }
}
