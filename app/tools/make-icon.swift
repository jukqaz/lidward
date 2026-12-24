// Draws the app icon with the menu bar's lighthouse, and compiles the accent
// colour. Needs Xcode for actool. In app/:
//   swiftc -parse-as-library -target arm64-apple-macos26.0 \
//     Lidward/{Models,Services,Stores,Support,Views}/*.swift tools/make-icon.swift -o /tmp/make-icon
//   /tmp/make-icon Lidward/Resources
import SwiftUI

@main
enum MakeIcon {
    /// macOS leaves a margin of 100 around a body of 824 points on 1024.
    private static let body: CGFloat = 164
    private static let canvas = body * 1024 / 824

    @MainActor static func main() throws {
        let resources = CommandLine.arguments[1]
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID())")
        func folder(_ path: String) throws -> URL {
            let url = work.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }

        let icons = try folder("AppIcon.iconset")
        for size in [16, 32, 128, 256] {
            for scale in [1, 2] {
                let renderer = ImageRenderer(content: icon(small: size * scale <= 64))
                renderer.scale = CGFloat(size * scale) / canvas
                guard let image = renderer.cgImage,
                    let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                else { fatalError("no image at \(size)") }
                precondition(image.width == size * scale && image.height == size * scale)
                let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
                try png.write(to: icons.appendingPathComponent(name))
            }
        }
        try run("iconutil", "-c", "icns", icons.path, "-o", "\(resources)/AppIcon.icns")

        guard let on = NSColor(Palette.on).usingColorSpace(.sRGB) else { fatalError("no colour") }
        let parts = [("red", on.redComponent), ("green", on.greenComponent), ("blue", on.blueComponent), ("alpha", 1)]
        let color: [String: Any] = [
            "idiom": "universal",
            "color": [
                "color-space": "srgb",
                "components": Dictionary(uniqueKeysWithValues: parts.map { ($0, String(format: "%.3f", $1)) }),
            ] as [String: Any],
        ]
        let info: [String: Any] = ["author": "xcode", "version": 1]
        let set = try folder("Assets.xcassets/AccentColor.colorset")
        try JSONSerialization.data(withJSONObject: ["colors": [color], "info": info])
            .write(to: set.appendingPathComponent("Contents.json"))
        try run(
            "actool", work.appendingPathComponent("Assets.xcassets").path, "--compile", resources, "--platform",
            "macosx", "--minimum-deployment-target", "26.0", "--accent-color", "AccentColor",
            "--output-partial-info-plist", work.appendingPathComponent("partial.plist").path)
    }

    private static func run(_ tool: String, _ arguments: String...) throws {
        let process = try Process.run(URL(fileURLWithPath: "/usr/bin/xcrun"), arguments: [tool] + arguments)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { exit(process.terminationStatus) }
    }

    /// The lamp shines into the night. Small sizes get a larger lighthouse with
    /// one stripe, or it turns into a speck.
    private static func icon(small: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: body * 186 / 824, style: .continuous)
        let tower = Lighthouse.tower
        let scale = body * (small ? 0.74 : 0.7) / tower.height
        let ground = body * 0.902
        let place = CGAffineTransform(translationX: body * 0.4 - tower.midX * scale, y: ground - tower.maxY * scale)
            .scaledBy(x: scale, y: scale)
        let lamp = Lighthouse.light.applying(place)
        let centre = UnitPoint(x: lamp.x / body, y: lamp.y / body)
        let warm = Color(0xFFCB6B)
        let stripes = small ? Lighthouse.striped([12.8], gap: 1.7) : Lighthouse.striped([11.1, 14.05], gap: 1.15)
        // Reaches under the roof and the gallery, so that no seam shows.
        let glass = Path(CGRect(x: 2.5, y: 3.7, width: 4, height: 3.6)).applying(place)
        return ZStack(alignment: .topLeading) {
            down(0x3A538F, 0x1D2B57, 0x101934)
            RadialGradient(
                colors: [warm.opacity(0.5), warm.opacity(0.12), .clear], center: centre, startRadius: body * 0.05,
                endRadius: body * 0.46)
            ForEach([-1.0, 0, 1], id: \.self) { side in
                ray(tilt: side * (small ? 19 : 17), half: small ? 5.5 : 4.6).applying(place)
                    .fill(
                        RadialGradient(
                            colors: [Color(0xFFF0CF), Color(0xFFDD98), warm.opacity(0.7), warm.opacity(0.1)],
                            center: centre, startRadius: body * 0.12, endRadius: body * 0.64))
            }
            Color(0x0B1228).offset(y: ground)
            Color.white.opacity(0.22).frame(height: body * 0.005).offset(y: ground)
            glass.fill(warm).blur(radius: body * 0.06).opacity(0.9)
            glass.fill(down(0xFFF3D6, 0xFFD27A))
            Lighthouse.roof.union(Lighthouse.gallery).union(stripes).applying(place)
                .fill(
                    LinearGradient(
                        colors: [.white, Color(0xD3DAE8)], startPoint: UnitPoint(x: 0.25, y: 0),
                        endPoint: UnitPoint(x: 0.55, y: 0)))
        }
        .frame(width: body, height: body)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    colors: [.white.opacity(0.4), .white.opacity(0.06)], startPoint: .top, endPoint: .bottom),
                lineWidth: 0.7)
        )
        .background { shape.fill(.black).shadow(color: .black.opacity(0.35), radius: 3, y: 2) }
        .frame(width: canvas, height: canvas)
    }

    private static func down(_ colors: UInt...) -> LinearGradient {
        LinearGradient(colors: colors.map { Color($0) }, startPoint: .top, endPoint: .bottom)
    }

    /// Light from the lamp that ends in an arc, in degrees.
    private static func ray(tilt: Double, half: Double) -> Path {
        Path { p in
            let (a, b) = (Angle.degrees(tilt - half), Angle.degrees(tilt + half))
            p.addArc(center: Lighthouse.light, radius: 40, startAngle: a, endAngle: b, clockwise: false)
            p.addArc(center: Lighthouse.light, radius: 3.4, startAngle: b, endAngle: a, clockwise: true)
            p.closeSubpath()
        }
    }
}
