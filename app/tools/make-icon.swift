// Draws the Lidward app icon and writes AppIcon.icns.
//   swift app/tools/make-icon.swift <out-dir>
// For the app, pack the iconset with tools/pack-icon.py: same pixels, about
// half the size of iconutil's file.
// Concept: a lighthouse on a closed MacBook at dusk, its lamp still lit. The
// panel (Views/SkyView.swift) and the menu bar icon draw the same lighthouse.
// Follows the macOS icon grid (1024 canvas, 824 body, 100 margin) so macOS
// shows it without a frame.

import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

let colors = CGColorSpace(name: CGColorSpace.sRGB)!

func gradient(_ stops: [(CGFloat, NSColor)]) -> CGGradient {
    CGGradient(colorsSpace: colors, colors: stops.map(\.1.cgColor) as CFArray, locations: stops.map(\.0))!
}

/// Fills a path with a gradient along a line.
func fill(_ ctx: CGContext, _ path: CGPath, _ stops: [(CGFloat, NSColor)], from a: CGPoint, to b: CGPoint) {
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    ctx.drawLinearGradient(
        gradient(stops), start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

func polygon(_ points: [(CGFloat, CGFloat)]) -> CGPath {
    let path = CGMutablePath()
    path.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
    path.closeSubpath()
    return path
}

func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

/// Small sizes get a larger lighthouse, or it turns into a speck.
func drawIcon(_ ctx: CGContext, small: Bool) {
    let bodyPath = rounded(CGRect(x: 100, y: 100, width: 824, height: 824), 186)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0x000000, 0.35).cgColor)
    ctx.addPath(bodyPath)
    ctx.setFillColor(rgb(0x1B2560).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(bodyPath)
    ctx.clip()
    if small {
        ctx.translateBy(x: 512, y: horizon)
        ctx.scaleBy(x: 1.2, y: 1.2)
        ctx.translateBy(x: -512, y: -horizon - 40)
    }
    drawSky(ctx)
    drawLaptop(ctx)
    drawLighthouse(ctx)
    ctx.restoreGState()
}

let horizon: CGFloat = 322
let lamp = CGPoint(x: 512, y: 700)

func drawSky(_ ctx: CGContext) {
    let sky = CGRect(x: 100, y: horizon, width: 824, height: 924 - horizon)
    fill(
        ctx, CGPath(rect: sky, transform: nil),
        [(0, rgb(0x141C55)), (0.42, rgb(0x4B4796)), (0.74, rgb(0xE0736A)), (1, rgb(0xFFC36B))],
        from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: horizon))
    let sea = CGRect(x: 100, y: 100, width: 824, height: horizon - 100)
    fill(
        ctx, CGPath(rect: sea, transform: nil), [(0, rgb(0xC46A48)), (0.4, rgb(0x54305E)), (1, rgb(0x171843))],
        from: CGPoint(x: 512, y: horizon), to: CGPoint(x: 512, y: 100))

    // The sun, half set behind the tower.
    ctx.saveGState()
    ctx.clip(to: sky)
    ctx.drawRadialGradient(
        gradient([(0, rgb(0xFFE9B8, 0.85)), (1, rgb(0xFFC36B, 0))]), startCenter: CGPoint(x: 512, y: horizon),
        startRadius: 120, endCenter: CGPoint(x: 512, y: horizon), endRadius: 390, options: [])
    let sun = CGPath(ellipseIn: CGRect(x: 512 - 190, y: horizon - 190, width: 380, height: 380), transform: nil)
    fill(
        ctx, sun, [(0, rgb(0xFFF6DC)), (1, rgb(0xFFCB6E))], from: CGPoint(x: 512, y: horizon + 190),
        to: CGPoint(x: 512, y: horizon))
    ctx.restoreGState()

    // Beams, fading towards the edges.
    for side: CGFloat in [-1, 1] {
        let beam = polygon([
            (lamp.x + side * 40, lamp.y + 16), (lamp.x + side * 440, lamp.y + 118),
            (lamp.x + side * 440, lamp.y - 118), (lamp.x + side * 40, lamp.y - 16),
        ])
        fill(
            ctx, beam, [(0, rgb(0xFFF3C8, 1)), (0.5, rgb(0xFFE7A6, 0.72)), (1, rgb(0xFFE7A6, 0.3))],
            from: CGPoint(x: lamp.x + side * 40, y: lamp.y), to: CGPoint(x: lamp.x + side * 412, y: lamp.y))
    }
}

func drawLaptop(_ ctx: CGContext) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: rgb(0x0B0C2A, 0.55).cgColor)
    ctx.addPath(rounded(CGRect(x: 206, y: 244, width: 612, height: 84), 30))
    ctx.setFillColor(rgb(0x8A90A6).cgColor)
    ctx.fillPath()
    ctx.restoreGState()
    let top = CGPoint(x: 512, y: 328)
    let bottom = CGPoint(x: 512, y: 244)
    fill(
        ctx, rounded(CGRect(x: 206, y: 244, width: 612, height: 84), 30), [(0, rgb(0xD8DCE8)), (1, rgb(0x7B8199))],
        from: top, to: bottom)
    // Lid above the gap, light in the gap, base with its notch below.
    let notch = rounded(CGRect(x: 456, y: 266, width: 112, height: 26), 12)
    fill(ctx, notch, [(0, rgb(0x666C84)), (1, rgb(0x666C84))], from: top, to: bottom)
    let gap = CGPath(rect: CGRect(x: 206, y: 284, width: 612, height: 9), transform: nil)
    fill(ctx, gap, [(0, rgb(0xFFE9A8)), (1, rgb(0xFFD27A))], from: top, to: bottom)
}

func drawLighthouse(_ ctx: CGContext) {
    let left = CGPoint(x: 400, y: 0)
    let right = CGPoint(x: 624, y: 0)
    let white = [(CGFloat(0), rgb(0xFFFFFF)), (0.55, rgb(0xF1F2FA)), (1, rgb(0xB9BED6))]
    let red = [(CGFloat(0), rgb(0xF2604E)), (0.55, rgb(0xDB4438)), (1, rgb(0x9E2B31))]
    let dark = [(CGFloat(0), rgb(0x3B4170)), (1, rgb(0x1E2350))]

    // Tower: x half-width shrinks from 100 at the foot to 66 at the gallery.
    let foot: CGFloat = 328
    let head: CGFloat = 636
    func half(_ y: CGFloat) -> CGFloat { 100 - (y - foot) / (head - foot) * 34 }
    func band(_ a: CGFloat, _ b: CGFloat) -> CGPath {
        polygon([(512 - half(a), a), (512 - half(b), b), (512 + half(b), b), (512 + half(a), a)])
    }
    fill(ctx, band(foot, head), white, from: left, to: right)
    fill(ctx, band(400, 478), red, from: left, to: right)
    fill(ctx, band(552, 610), red, from: left, to: right)

    // Lantern, gallery and roof.
    ctx.drawRadialGradient(
        gradient([(0, rgb(0xFFF0B8, 0.95)), (1, rgb(0xFFD56E, 0))]), startCenter: lamp, startRadius: 10,
        endCenter: lamp, endRadius: 150, options: [])
    fill(
        ctx, rounded(CGRect(x: 464, y: 650, width: 96, height: 100), 10), [(0, rgb(0xFFFBE6)), (1, rgb(0xFFDD7D))],
        from: CGPoint(x: 512, y: 750), to: CGPoint(x: 512, y: 650))
    fill(
        ctx, rounded(CGRect(x: 418, y: 630, width: 188, height: 30), 15), dark, from: CGPoint(x: 512, y: 660),
        to: CGPoint(x: 512, y: 630))
    let roof = polygon([(446, 744), (512, 826), (578, 744)])
    ctx.saveGState()
    ctx.setLineJoin(.round)
    ctx.setLineWidth(16)
    ctx.setStrokeColor(rgb(0x2A3060).cgColor)
    ctx.addPath(roof)
    ctx.strokePath()
    ctx.restoreGState()
    fill(ctx, roof, dark, from: CGPoint(x: 512, y: 826), to: CGPoint(x: 512, y: 744))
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
    drawIcon(ctx, small: size <= 32)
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
