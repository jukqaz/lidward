import SwiftUI

enum Palette {
    static let on = Color(0xFFB13D)
    static let alert = Color(0xFFA294)

    static let quiet = Color.white.opacity(0.78)
    static let blocked = Color.white.opacity(0.68)
    static let button = Color.white.opacity(0.10)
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
