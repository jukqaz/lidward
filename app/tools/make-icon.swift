// Makes the app icon from AppIcon.svg, and compiles the accent colour. Needs
// Xcode for actool. In app/:
//   swiftc -parse-as-library Lidward/Support/Palette.swift tools/make-icon.swift -o /tmp/make-icon
//   /tmp/make-icon tools/AppIcon.svg Lidward/Resources
import SwiftUI

@main
enum MakeIcon {
    @MainActor static func main() throws {
        let (drawing, resources) = (CommandLine.arguments[1], CommandLine.arguments[2])
        guard let icon = NSImage(contentsOfFile: drawing) else { fatalError("no drawing") }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID())")
        func folder(_ path: String) throws -> URL {
            let url = work.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }

        let icons = try folder("AppIcon.iconset")
        for size in [16, 32, 128, 256] {
            for scale in [1, 2] {
                let png = try draw(icon, size * scale)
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

    /// With the shadow that macOS expects around an icon.
    private static func draw(_ icon: NSImage, _ pixels: Int) throws -> Data {
        guard
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?
                .retagging(with: .sRGB),
            let context = NSGraphicsContext(bitmapImageRep: bitmap)
        else { fatalError("no image at \(pixels)") }
        let side = CGFloat(pixels)
        NSGraphicsContext.current = context
        context.cgContext.setShadow(
            offset: CGSize(width: 0, height: -side * 10 / 1024), blur: side * 24 / 1024,
            color: CGColor(gray: 0, alpha: 0.3))
        // One shadow for all of it.
        context.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
        icon.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        context.cgContext.endTransparencyLayer()
        guard let png = bitmap.representation(using: .png, properties: [:]) else { fatalError("no PNG") }
        return png
    }
}
