import SwiftUI

/// A closed laptop on the horizon with the lighthouse on it. Decoration only:
/// the words below say the same.
struct SkyView: View {
    let sky: MenuSnapshot.Sky
    @Environment(\.colorScheme) private var scheme
    static let horizon: CGFloat = 128

    var body: some View {
        VStack(spacing: 0) {
            gradient(Palette.above(sky, scheme)).frame(height: Self.horizon)
                .overlay(alignment: .top) { ZStack(alignment: .top) { lights } }
                .clipped()
            gradient(Palette.below(sky, scheme))
                .overlay(alignment: .top) { if sky != .night { reflection } }
                .clipped()
        }
        .overlay(alignment: .top) { lighthouse.offset(x: 84, y: Self.horizon - 52) }
        .overlay(alignment: .top) { laptop.offset(y: Self.horizon - 9) }
        .accessibilityHidden(true)
    }

    private func gradient(_ tones: [Palette.Tone]) -> LinearGradient {
        LinearGradient(colors: tones.map(\.color), startPoint: .top, endPoint: .bottom)
    }

    @ViewBuilder private var lights: some View {
        switch sky {
        case .day, .cloudy: sun
        case .night: night
        }
    }

    @ViewBuilder private var sun: some View {
        let dull = sky == .cloudy
        let halo = [
            Palette.Tone(0xFFF4D6).color(dull ? 0.35 : 0.9), Palette.Tone(0xFFE2B0).color(dull ? 0.12 : 0.35),
            Palette.Tone(0xFFE2B0).color(0),
        ]
        Circle().fill(RadialGradient(colors: halo, center: .center, startRadius: 34, endRadius: 150))
            .frame(width: 300, height: 300).blendMode(.screen).offset(y: Self.horizon - 170)
        Circle().fill(
            gradient(
                dull
                    ? [Palette.Tone(0xFFC9A0), Palette.Tone(0xF08A62)]
                    : [Palette.Tone(0xFFFDF3), Palette.Tone(0xFFD97F)])
        )
        .frame(width: 104, height: 104).offset(y: Self.horizon - 70)
        if dull {
            // Clear of the lighthouse, which still has to be readable.
            cloud(84, 0.92, -14, 46)
            cloud(46, 0.6, -112, 32)
        } else {
            cloud(34, 0.6, -108, 50)
            cloud(22, 0.45, 84, 52)
        }
    }

    private func cloud(_ size: CGFloat, _ opacity: Double, _ x: CGFloat, _ y: CGFloat) -> some View {
        Image(systemName: "cloud.fill").font(.system(size: size)).foregroundStyle(.white.opacity(opacity))
            .offset(x: x, y: y)
    }

    private static let stars: [(x: CGFloat, y: CGFloat, size: CGFloat)] = [
        (-138, 24, 2.2), (-112, 62, 1.4), (-96, 18, 1.3), (-82, 88, 2), (-61, 41, 1.5), (-34, 20, 2.4), (-22, 74, 1.3),
        (6, 44, 1.6), (14, 98, 1.4), (30, 16, 1.4), (112, 90, 1.5), (124, 66, 2.0), (140, 78, 1.4), (-128, 102, 1.4),
        (-48, 104, 1.5), (92, 14, 1.2),
    ]

    @ViewBuilder private var night: some View {
        ForEach(Self.stars, id: \.x) { star in
            Circle().fill(.white.opacity(star.size > 1.9 ? 0.95 : 0.6)).frame(width: star.size, height: star.size)
                .offset(x: star.x, y: star.y)
        }
        Circle().fill(
            RadialGradient(
                colors: [Palette.Tone(0xD5DCFF).color(0.32), .clear], center: .center, startRadius: 12, endRadius: 80)
        )
        .frame(width: 160, height: 160).offset(x: 48, y: -26)
        Image(systemName: "moon.fill").font(.system(size: 46))
            .foregroundStyle(gradient([Palette.Tone(0xFFFFFF), Palette.Tone(0xCBD3F7)])).offset(x: 48, y: 30)
    }

    private var reflection: some View {
        VStack(spacing: 7) {
            ForEach(0..<3, id: \.self) { i in
                Capsule().fill(Palette.Tone(0xFFF3D0).color(max(0, (sky == .day ? 0.55 : 0.25) - Double(i) * 0.045)))
                    .frame(width: 120 - CGFloat(i * 9) + (i % 2 == 0 ? 0 : 22), height: 3)
            }
        }
        .padding(.top, 14)
    }

    /// The same drawing as the menu bar icon.
    private var lighthouse: some View {
        let lit = sky == .day
        return Image(nsImage: MenuBarIcon.image(lit ? .on : .off, scale: 2.45)).renderingMode(.template)
            .foregroundStyle(.white.opacity(lit ? 1 : 0.62))
            .shadow(color: lit ? Palette.Tone(0xFFB84D).color(0.9) : .clear, radius: 7)
    }

    private var laptop: some View {
        let lit = sky == .day
        return VStack(spacing: 0) {
            UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6)
                .fill(gradient([Palette.Tone(0xF6F7FB), Palette.Tone(0xBCC1CE)])).frame(width: 208, height: 7)
            Rectangle().fill(Palette.Tone(lit ? 0xFFF1C4 : 0x3C4162).color).frame(width: 202, height: 1.6)
            UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8)
                .fill(gradient([Palette.Tone(0xCDD1DC), Palette.Tone(0x868CA0)])).frame(width: 208, height: 8)
                .overlay(alignment: .top) {
                    UnevenRoundedRectangle(bottomLeadingRadius: 3, bottomTrailingRadius: 3)
                        .fill(Palette.Tone(0x6C7186).color).frame(width: 32, height: 3)
                }
        }
        .brightness(lit ? 0 : sky == .night ? -0.2 : -0.06)
        .shadow(color: lit ? Palette.Tone(0xFFC76A).color(0.7) : .black.opacity(0.3), radius: 10, y: 3)
    }
}
