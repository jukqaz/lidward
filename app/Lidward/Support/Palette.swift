import SwiftUI

/// Lidward is always dark, so each colour has one value. Text and other
/// controls use the system's.
enum Palette {
    /// On, and the next step to take. Goes under black text. The accent colour
    /// of the app too, made from this by tools/make-icon.swift.
    static let on = Color(0xFFB13D)
    static let alert = Color(0xFFA294)

    // On the panel's glass. White text on them keeps 4.5:1.
    static let quiet = Color.white.opacity(0.78)
    static let blocked = Color.white.opacity(0.68)
    static let button = Color.white.opacity(0.10)
    /// Chosen, but not on.
    static let chosen = Color.white.opacity(0.185)
    static let edge = Color.white.opacity(0.35)

    /// The settings window and its groups.
    static let window = Color(0x1B1D27)
    static let group = Color(0x252836)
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
