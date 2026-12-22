// Draws the Lidward app icon and writes AppIcon.icns.
//   swift app/tools/make-icon.swift <out-dir>
// For the app, pack the iconset with tools/pack-icon.py: same pixels, about
// half the size of iconutil's file.
// Concept: light leaking from a closed MacBook that is still at work. The
// panel draws the same laptop (Views/Stage.swift). Follows the macOS icon grid
// (1024 canvas, 824 body, 100 margin) so macOS shows it without a frame.

import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func drawIcon(_ ctx: CGContext) {
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bodyPath = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!

    // Body with drop shadow.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0x000000, 0.35).cgColor)
    ctx.addPath(bodyPath)
    ctx.setFillColor(rgb(0x111113).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(bodyPath)
    ctx.clip()
    let night = CGGradient(
        colorsSpace: cs, colors: [rgb(0x1D1D21).cgColor, rgb(0x0C0C0E).cgColor] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(night, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // Warm glow, wider than tall, centred on the gap between lid and base.
    let gap = CGPoint(x: 512, y: 512)
    let glow = CGGradient(
        colorsSpace: cs,
        colors: [0.72, 0.40, 0.14, 0.04, 0].map { rgb(0xFFCC73, $0).cgColor } as CFArray,
        locations: [0, 0.25, 0.55, 0.82, 1])!
    ctx.translateBy(x: gap.x, y: gap.y)
    ctx.scaleBy(x: 1, y: 0.62)
    ctx.drawRadialGradient(
        glow, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 440, options: [])
    ctx.restoreGState()

    // Closed laptop: lid, light, base.
    func part(_ rect: CGRect, top: CGFloat, bottom: CGFloat, _ colors: [UInt32]) {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addArc(
            tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.midX, y: rect.maxY),
            radius: top)
        path.addArc(
            tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.maxX, y: rect.midY),
            radius: top)
        path.addArc(
            tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.midX, y: rect.minY),
            radius: bottom)
        path.addArc(
            tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.minX, y: rect.midY),
            radius: bottom)
        path.closeSubpath()
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        let metal = CGGradient(colorsSpace: cs, colors: colors.map { rgb($0).cgColor } as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(
            metal, start: CGPoint(x: 512, y: rect.maxY), end: CGPoint(x: 512, y: rect.minY), options: [])
        ctx.restoreGState()
    }
    part(CGRect(x: 198, y: 521, width: 628, height: 44), top: 34, bottom: 2, [0x9A9AA0, 0x68686E])
    part(CGRect(x: 208, y: 503, width: 608, height: 18), top: 0, bottom: 0, [0xFFF7E6, 0xFFE9BF])
    part(CGRect(x: 198, y: 434, width: 628, height: 69), top: 2, bottom: 50, [0x62626A, 0x3E3E44])
    ctx.setFillColor(rgb(0x2C2C30).cgColor)
    ctx.addPath(
        CGPath(
            roundedRect: CGRect(x: 462, y: 487, width: 100, height: 16), cornerWidth: 8, cornerHeight: 8, transform: nil
        ))
    ctx.fillPath()
}

func png(size: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    let g = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = g
    let ctx = g.cgContext
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    drawIcon(ctx)
    g.flushGraphics()
    return rep.representation(using: .png, properties: [:])!
}

let fm = FileManager.default
let iconset = URL(fileURLWithPath: out).appendingPathComponent("AppIcon.iconset")
try? fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for (name, px) in [
    ("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
    ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024),
] {
    try! png(size: px).write(to: iconset.appendingPathComponent("icon_\(name).png"))
}
try! png(size: 1024).write(to: URL(fileURLWithPath: out).appendingPathComponent("AppIcon-1024.png"))
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", URL(fileURLWithPath: out).appendingPathComponent("AppIcon.icns").path]
try! p.run()
p.waitUntilExit()
print(p.terminationStatus == 0 ? "wrote \(out)/AppIcon.icns" : "iconutil failed")
