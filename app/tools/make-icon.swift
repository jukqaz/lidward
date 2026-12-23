// Draws the app icon with the panel's own lighthouse. In app/:
//   swiftc -parse-as-library -target arm64-apple-macos26.0 \
//     Lidward/{Models,Services,Stores,Support,Views}/*.swift tools/make-icon.swift -o /tmp/make-icon
//   /tmp/make-icon Lidward/Resources/AppIcon.icns
import SwiftUI

@main
enum MakeIcon {
    /// macOS leaves a margin of 100 around a body of 824 points on 1024.
    private static let body: CGFloat = 164
    private static let canvas = body * 1024 / 824

    @MainActor static func main() throws {
        let set = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).iconset")
        try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
        for size in [16, 32, 128, 256] {
            for scale in [1, 2] {
                let renderer = ImageRenderer(content: icon(small: size * scale <= 32))
                renderer.scale = CGFloat(size * scale) / canvas
                guard let image = renderer.cgImage,
                    let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                else { fatalError("no image at \(size)") }
                precondition(image.width == size * scale && image.height == size * scale)
                let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
                try png.write(to: set.appendingPathComponent(name))
            }
        }
        let tool = try Process.run(
            URL(fileURLWithPath: "/usr/bin/iconutil"),
            arguments: ["-c", "icns", set.path, "-o", CommandLine.arguments[1]])
        tool.waitUntilExit()
        exit(tool.terminationStatus)
    }

    /// The lamp shines from night into dawn. Small sizes get a larger
    /// lighthouse, or it turns into a speck.
    private static func icon(small: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: body * 186 / 824, style: .continuous)
        let (scale, sea): (CGFloat, CGFloat) = (small ? 1.3 : 1.14, small ? 146 : 138)
        let top = sea - (Lighthouse.height + 5) * scale
        return ZStack(alignment: .top) {
            LinearGradient(0x070B2A, 0x1A2163, 0x5A3F8C, 0xDB6B6F, 0xFFBE73).frame(height: sea)
            LinearGradient(0x3B2F6B, 0x0C0F2E).frame(height: body - sea).offset(y: sea)
            Beams().scaleEffect(scale).offset(y: top + Lighthouse.lamp * scale - Beams.height / 2)
            Lighthouse().scaleEffect(scale, anchor: .top).offset(y: top)
        }
        .frame(width: body, height: body, alignment: .top)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.22), lineWidth: 0.7).mask(rim))
        .background { shape.fill(.black).shadow(color: .black.opacity(0.35), radius: 3, y: 2) }
        .frame(width: canvas, height: canvas)
    }

    /// Light on the upper edge.
    private static var rim: LinearGradient {
        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .center)
    }
}
