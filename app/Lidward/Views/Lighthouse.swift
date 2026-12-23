import SwiftUI

/// The lighthouse on a closed laptop, shared by the panel and the app icon.
struct Lighthouse: View {
    var lit = true

    static let height: CGFloat = 94
    /// The lamp's centre, from the top.
    static let lamp = height * 126 / 498
    private static let laptop = CGSize(width: 126, height: 13)

    var body: some View {
        VStack(spacing: -1) {
            tower.frame(width: Self.height * 224 / 498, height: Self.height)
            RoundedRectangle(cornerRadius: 5.5).fill(LinearGradient(0xEEF0F7, 0x7F859C))
                .overlay { Rectangle().fill(Color(lit ? 0xFFE08A : 0x3C4162)).frame(height: 1.5) }
                .overlay(alignment: .bottom) {
                    Capsule().fill(Color(0x666C84)).frame(width: 24, height: 2.5).padding(.bottom, 2.5)
                }
                .frame(width: Self.laptop.width, height: Self.laptop.height)
                .shadow(color: Color(0x0B0C2A).opacity(0.45), radius: 7, y: 4)
        }
    }

    /// Drawn on a grid of 224 by 498.
    private var tower: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 224, y: size.height / 498)
            func fill(_ path: Path, _ tones: [UInt], from a: CGPoint, to b: CGPoint) {
                context.fill(
                    path, with: .linearGradient(Gradient(colors: tones.map { Color($0) }), startPoint: a, endPoint: b))
            }
            /// A slice of the wall, which narrows towards the gallery.
            func wall(_ top: CGFloat, _ bottom: CGFloat, _ tones: [UInt]) {
                func half(_ y: CGFloat) -> CGFloat { 66 + (y - 190) / 308 * 34 }
                let corners = [(-half(top), top), (half(top), top), (half(bottom), bottom), (-half(bottom), bottom)]
                fill(
                    Path { $0.addLines(corners.map { CGPoint(x: 112 + $0.0, y: $0.1) }) }, tones,
                    from: CGPoint(x: 20, y: 0), to: CGPoint(x: 204, y: 0))
            }
            func block(_ rect: CGRect, _ radius: CGFloat, _ tones: [UInt]) {
                fill(
                    Path(roundedRect: rect, cornerRadius: radius), tones, from: rect.origin,
                    to: CGPoint(x: rect.minX, y: rect.maxY))
            }
            let red: [UInt] = [0xF4705C, 0xE04A3C, 0xA32F35]
            wall(190, 498, [0xFFFFFF, 0xF4F4FA, 0xBCC2DA])
            wall(216, 274, red)
            wall(348, 426, red)
            block(CGRect(x: 64, y: 76, width: 96, height: 100), 10, lit ? [0xFFFDEB, 0xFFD968] : [0x3C4373, 0x2F3563])
            block(CGRect(x: 18, y: 166, width: 188, height: 30), 15, [0xFFFFFF, 0xA9AFCB])
            let roof = Path {
                $0.addLines([CGPoint(x: 46, y: 82), CGPoint(x: 112, y: 8), CGPoint(x: 178, y: 82)])
                $0.closeSubpath()
            }
            let rounded = roof.union(roof.strokedPath(StrokeStyle(lineWidth: 16, lineJoin: .round)))
            fill(rounded, red, from: CGPoint(x: 20, y: 0), to: CGPoint(x: 204, y: 0))
        }
    }
}

/// Light from the lamp to both sides, wider and fainter with distance.
struct Beams: View {
    static let height: CGFloat = 68

    var body: some View {
        HStack(spacing: 10) {
            beam.scaleEffect(x: -1)
            beam
        }
        .frame(height: Self.height)
        .background { Glow(color: Color(0xFFE08A), radius: 34) }
    }

    private var beam: some View {
        let light = Color(0xFFEBA8)
        return Beam().fill(
            LinearGradient(
                colors: [light, light.opacity(0.7), light.opacity(0.3)], startPoint: .leading,
                endPoint: .trailing))
    }

    private struct Beam: Shape {
        func path(in rect: CGRect) -> Path {
            Path {
                $0.addLines([
                    CGPoint(x: rect.minX, y: rect.midY - 3), CGPoint(x: rect.maxX, y: rect.minY),
                    CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.midY + 3),
                ])
            }
        }
    }
}

/// Soft light around a point.
struct Glow: View {
    let color: Color
    let radius: CGFloat

    var body: some View {
        Circle().fill(
            RadialGradient(
                colors: [color, color.opacity(0.35), color.opacity(0)], center: .center, startRadius: 6,
                endRadius: radius)
        )
        .frame(width: radius * 2, height: radius * 2)
    }
}

struct Crescent: Shape {
    func path(in rect: CGRect) -> Path {
        Path(ellipseIn: rect).subtracting(
            Path(ellipseIn: rect.offsetBy(dx: rect.width * 0.36, dy: -rect.height * 0.2).insetBy(dx: 2, dy: 2)))
    }
}
