import SwiftUI

/// The app icon's scene: the lamp is lit while the Mac is kept awake.
/// Decoration only: the words below say the same.
struct SkyView: View {
    let sky: MenuSnapshot.Sky
    /// The app icon stands still and leaves out the small waves.
    var icon = false
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var lit = false

    static let horizon: CGFloat = 132
    /// Where the tower starts, so that the laptop floats on the horizon.
    private static let top = horizon - Lighthouse.height - 5
    private static let moon: CGFloat = -98

    var body: some View {
        VStack(spacing: 0) {
            above.frame(height: Self.horizon)
                .overlay(alignment: .top) { ZStack(alignment: .top) { weather } }.clipped()
            below.overlay(alignment: .top) { if !icon { glints } }
        }
        .overlay(alignment: .top) {
            if sky == .day {
                let spread = lit || still || icon
                Beams().scaleEffect(x: spread ? 1 : 0.1).opacity(spread ? 1 : 0)
                    .offset(y: Self.top + Lighthouse.lamp - Beams.height / 2)
                    .onAppear { withAnimation(.easeOut(duration: 0.7)) { lit = true } }
            }
        }
        .overlay(alignment: .top) {
            Lighthouse(lit: sky == .day)
                .saturation(sky == .day ? 1 : 0.6)
                .colorMultiply(Color(sky == .day ? 0xFFFFFF : sky == .night ? 0x8E97CC : 0xC4C9D6))
                .offset(y: Self.top)
        }
        .accessibilityHidden(true)
    }

    private var above: LinearGradient {
        switch sky {
        case .day: LinearGradient(0x18215C, 0x4B4796, 0xD9706C, 0xFFBE6B)
        case .night: LinearGradient(0x060920, 0x101843, 0x2C3474)
        case .cloudy: LinearGradient(0x232A38, 0x434B5D, 0x857A86)
        }
    }

    private var below: LinearGradient {
        switch sky {
        case .day: LinearGradient(0xB9655A, 0x5A3A6E, 0x262558, 0x14163C)
        case .night: LinearGradient(0x1E2560, 0x11163E, 0x080A1F)
        case .cloudy: LinearGradient(0x5B5C6E, 0x3A4152, 0x232936)
        }
    }

    @ViewBuilder private var weather: some View {
        switch sky {
        case .day:
            Glow(color: Color(0xFFEBC0).opacity(0.85), radius: 130).offset(y: Self.horizon - 130)
            Circle().fill(LinearGradient(0xFFFCEF, 0xFFD36E)).frame(width: 100, height: 100)
                .offset(y: Self.horizon - 52)
        case .night:
            ForEach(Self.stars, id: \.x) { star in
                Circle().fill(.white.opacity(star.size > 1.9 ? 0.95 : 0.6))
                    .frame(width: star.size, height: star.size).offset(x: star.x, y: star.y)
            }
            Glow(color: Color(0xD5DCFF).opacity(0.4), radius: 84).offset(x: Self.moon, y: 48 - 84)
            Image(systemName: "moon.fill").font(.system(size: 38)).foregroundStyle(LinearGradient(0xFFFFFF, 0xCBD3F7))
                .offset(x: Self.moon, y: 28)
        case .cloudy:
            ForEach(Self.clouds, id: \.x) { cloud in
                Ellipse().fill(.white.opacity(0.3)).frame(width: cloud.size, height: 34).blur(radius: 12)
                    .offset(x: cloud.x, y: cloud.y)
            }
        }
    }

    private typealias Spot = (x: CGFloat, y: CGFloat, size: CGFloat)
    private static let stars: [Spot] = [
        (-150, 22, 1.4), (-138, 78, 1.6), (-122, 100, 1.2), (-60, 20, 2.2), (-52, 70, 1.3), (-40, 44, 1.5),
        (-28, 98, 1.3), (-14, 16, 1.4), (22, 26, 2.0), (36, 62, 1.3), (48, 92, 1.5), (62, 34, 1.4), (84, 70, 2.1),
        (98, 20, 1.3), (112, 98, 1.3), (126, 58, 1.5), (150, 82, 1.9), (160, 62, 1.2),
    ]
    private static let clouds: [Spot] = [(-104, 10, 230), (84, 34, 210), (-70, 62, 250), (96, 90, 260)]

    /// Light on the water, under the sun or the moon.
    private var glints: some View {
        let night = sky == .night
        return ZStack(alignment: .top) {
            ForEach(Self.waves, id: \.y) { wave in
                Capsule().fill(Color(night ? 0xDCE3FF : 0xFFF4D4).opacity(sky == .day ? 0.65 : 0.3))
                    .frame(width: wave.size, height: 1.6).offset(x: wave.x, y: wave.y)
            }
        }
        .scaleEffect(x: night ? 0.45 : 1).offset(x: night ? Self.moon : 0)
    }

    private static let waves: [Spot] = [
        (-62, 7, 34), (66, 8, 30), (0, 12, 84), (-44, 15, 22), (46, 16, 30), (-10, 19, 52), (28, 22, 24), (4, 25, 34),
    ]
}
