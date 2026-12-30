import SwiftUI

enum Palette {
    static let on = Color(0xFFB13D)
    static let alert = Color(0xFFA294)

    static let quiet = white(0.78, contrast: 1)
    static let blocked = white(0.68, contrast: 0.85)
    static let button = white(0.10, contrast: 0.25)
    static let chosen = white(0.22, contrast: 0.45)
    static let edge = white(0, contrast: 0.7)
    static let outline = white(0.08, contrast: 0.7)

    private static func white(_ usual: CGFloat, contrast: CGFloat) -> Color {
        Color(
            nsColor: NSColor(name: nil) {
                let high = NSAppearance.Name.accessibilityHighContrastDarkAqua
                return NSColor(white: 1, alpha: $0.bestMatch(from: [.darkAqua, high]) == high ? contrast : usual)
            })
    }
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
