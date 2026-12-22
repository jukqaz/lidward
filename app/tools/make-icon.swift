// Draws the Lidward app icon and writes AppIcon.icns.
//   swift app/tools/make-icon.swift <out-dir>
// For the app, pack the iconset with tools/pack-icon.py: same pixels, about
// half the size of iconutil's file.
// Concept: a laptop awake through the night. A night-sky squircle, a silver
// laptop, and a warm sun glowing on its screen. Follows the macOS icon grid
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
    ctx.setFillColor(rgb(0x141B3A).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Night gradient.
    ctx.saveGState()
    ctx.addPath(bodyPath)
    ctx.clip()
    let night = CGGradient(
        colorsSpace: cs, colors: [rgb(0x34488C).cgColor, rgb(0x1A2350).cgColor, rgb(0x0B1029).cgColor] as CFArray,
        locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(night, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // A few stars.
    let stars: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
        (230, 820, 7, 0.9), (330, 760, 4, 0.6), (760, 835, 5, 0.75), (835, 730, 3.5, 0.55),
        (190, 650, 3.5, 0.5), (650, 880, 3, 0.5), (575, 830, 2.5, 0.45),
    ]
    for (x, y, r, a) in stars {
        ctx.setFillColor(rgb(0xFFFFFF, a).cgColor)
        ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    }

    // Warm glow behind the laptop, as if the screen lights the night.
    let glow = CGGradient(
        colorsSpace: cs, colors: [rgb(0xFFC857, 0.20).cgColor, rgb(0xFFC857, 0).cgColor] as CFArray,
        locations: [0, 1])!
    ctx.drawRadialGradient(
        glow, startCenter: CGPoint(x: 512, y: 500), startRadius: 0,
        endCenter: CGPoint(x: 512, y: 500), endRadius: 330, options: [])

    // Top sheen.
    let sheen = CGGradient(
        colorsSpace: cs, colors: [rgb(0xFFFFFF, 0.10).cgColor, rgb(0xFFFFFF, 0).cgColor] as CFArray,
        locations: [0, 1])!
    ctx.drawLinearGradient(sheen, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 640), options: [])
    ctx.restoreGState()

    // Laptop lid.
    let lid = CGRect(x: 232, y: 334, width: 560, height: 372)
    let lidPath = CGPath(roundedRect: lid, cornerWidth: 34, cornerHeight: 34, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: rgb(0x000000, 0.35).cgColor)
    ctx.addPath(lidPath)
    ctx.setFillColor(rgb(0xD9DDE6).cgColor)
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(lidPath)
    ctx.clip()
    let silver = CGGradient(
        colorsSpace: cs, colors: [rgb(0xF4F6FA).cgColor, rgb(0xB9C0CE).cgColor] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(silver, start: CGPoint(x: 512, y: lid.maxY), end: CGPoint(x: 512, y: lid.minY), options: [])
    ctx.restoreGState()

    // Display.
    let display = lid.insetBy(dx: 24, dy: 24)
    let displayPath = CGPath(roundedRect: display, cornerWidth: 14, cornerHeight: 14, transform: nil)
    ctx.saveGState()
    ctx.addPath(displayPath)
    ctx.clip()
    let screen = CGGradient(
        colorsSpace: cs, colors: [rgb(0x1B2550).cgColor, rgb(0x0A0F25).cgColor] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(
        screen, start: CGPoint(x: 512, y: display.maxY), end: CGPoint(x: 512, y: display.minY), options: [])
    let sunCenter = CGPoint(x: display.midX, y: display.midY)
    let screenGlow = CGGradient(
        colorsSpace: cs, colors: [rgb(0xFFB340, 0.55).cgColor, rgb(0xFFB340, 0).cgColor] as CFArray,
        locations: [0, 1])!
    ctx.drawRadialGradient(
        screenGlow, startCenter: sunCenter, startRadius: 0, endCenter: sunCenter, endRadius: 230, options: [])
    ctx.restoreGState()

    // Sun.
    ctx.saveGState()
    ctx.setLineCap(.round)
    ctx.setLineWidth(20)
    ctx.setStrokeColor(rgb(0xFFC857).cgColor)
    for k in 0..<8 {
        let a = CGFloat(k) * .pi / 4
        ctx.move(to: CGPoint(x: sunCenter.x + 92 * cos(a), y: sunCenter.y + 92 * sin(a)))
        ctx.addLine(to: CGPoint(x: sunCenter.x + 126 * cos(a), y: sunCenter.y + 126 * sin(a)))
    }
    ctx.strokePath()
    let core = CGRect(x: sunCenter.x - 64, y: sunCenter.y - 64, width: 128, height: 128)
    ctx.addEllipse(in: core)
    ctx.clip()
    let sun = CGGradient(
        colorsSpace: cs, colors: [rgb(0xFFE8A3).cgColor, rgb(0xFFB02E).cgColor] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(
        sun, start: CGPoint(x: core.midX, y: core.maxY), end: CGPoint(x: core.midX, y: core.minY), options: [])
    ctx.restoreGState()

    // Base.
    let base = CGRect(x: 172, y: 282, width: 680, height: 46)
    let basePath = CGPath(roundedRect: base, cornerWidth: 23, cornerHeight: 23, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 20, color: rgb(0x000000, 0.4).cgColor)
    ctx.addPath(basePath)
    ctx.setFillColor(rgb(0xC9CED9).cgColor)
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(basePath)
    ctx.clip()
    let baseGrad = CGGradient(
        colorsSpace: cs, colors: [rgb(0xF1F3F8).cgColor, rgb(0xA9B0BE).cgColor] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(
        baseGrad, start: CGPoint(x: 512, y: base.maxY), end: CGPoint(x: 512, y: base.minY), options: [])
    ctx.setFillColor(rgb(0x8E95A5, 0.8).cgColor)
    ctx.fill(CGRect(x: 452, y: base.maxY - 12, width: 120, height: 12))
    ctx.restoreGState()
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
