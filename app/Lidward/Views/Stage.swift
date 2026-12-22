import SwiftUI

/// Light leaking from a closed laptop: awake. A dark, open laptop: it may sleep.
struct Stage: View {
    let light: MenuSnapshot.Light
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack {
            Palette.stage.color
            glow(light == .stopped ? Palette.hot : Palette.glow).opacity(light == .off ? 0 : 1)
            laptop.offset(y: light == .off ? 6 : 4)
        }
        .frame(height: 118)
        .clipped()
        .animation(still ? nil : .easeInOut(duration: 0.35), value: light)
    }

    private func glow(_ tone: Palette.Tone) -> some View {
        let stops = [(0.62, 0.0), (0.34, 0.25), (0.12, 0.55), (0.03, 0.82), (0, 1)]
        return EllipticalGradient(
            stops: stops.map { Gradient.Stop(color: tone.color.opacity($0.0), location: $0.1) },
            center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5
        )
        .frame(width: 300, height: 118)
    }

    private var laptop: some View {
        let open = light == .off
        return VStack(spacing: 0) {
            if open {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(white: 0.16))
                    .strokeBorder(Color(white: 0.42), lineWidth: 2.5)
                    .frame(width: 96, height: 60)
            } else {
                UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4)
                    .fill(Color(white: 0.46))
                    .frame(width: 152, height: 5)
                Rectangle()
                    .fill((light == .stopped ? Palette.hot : Palette.core).color)
                    .frame(width: 148, height: 2)
            }
            UnevenRoundedRectangle(bottomLeadingRadius: 6, bottomTrailingRadius: 6)
                .fill(Color(white: 0.33))
                .frame(width: open ? 126 : 152, height: open ? 6 : 8)
                .overlay(alignment: .top) { Capsule().fill(Color(white: 0.22)).frame(width: 24, height: 2) }
        }
    }
}
