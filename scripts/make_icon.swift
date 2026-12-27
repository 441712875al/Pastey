// Generates the Pastey iconset without external assets.
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "assets/AppIcon.iconset")
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
}

func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
}

func gradient(_ path: NSBezierPath, _ colors: [NSColor], angle: CGFloat = 90) {
    NSGradient(colors: colors)?.draw(in: path, angle: angle)
}

func stroke(_ path: NSBezierPath, _ tint: NSColor, width: CGFloat) {
    tint.setStroke()
    path.lineWidth = width
    path.stroke()
}

func shadow(_ tint: NSColor, blur: CGFloat, y: CGFloat) {
    let shadow = NSShadow()
    shadow.shadowColor = tint
    shadow.shadowBlurRadius = blur
    shadow.shadowOffset = NSSize(width: 0, height: y)
    shadow.set()
}

func render(_ px: Int) throws -> Data {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    let graphics = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = graphics
    let scale = CGFloat(px) / 1024
    graphics.cgContext.scaleBy(x: scale, y: scale)

    let tile = rounded(58, 62, 908, 908, 228)
    NSGraphicsContext.saveGraphicsState()
    shadow(color(0.10, 0.12, 0.35, 0.45), blur: 27, y: -21)
    color(0.21, 0.24, 0.62).setFill()
    tile.fill()
    NSGraphicsContext.restoreGraphicsState()

    gradient(tile, [color(0.14, 0.12, 0.42), color(0.26, 0.35, 0.76), color(0.53, 0.76, 0.96)], angle: 115)
    NSGradient(starting: color(0.65, 1, 0.97, 0.54), ending: color(0.57, 0.89, 1, 0))?
        .draw(in: tile, relativeCenterPosition: NSPoint(x: -0.66, y: 0.73))
    stroke(rounded(64, 68, 896, 896, 222), color(0.90, 0.95, 1, 0.34), width: 9)

    let rear = rounded(385, 308, 344, 442, 77)
    gradient(rear, [color(0.36, 0.39, 0.81, 0.78), color(0.76, 0.96, 1, 0.71)], angle: 108)
    stroke(rear, color(0.88, 0.99, 1, 0.57), width: 10)

    let front = rounded(274, 257, 367, 448, 79)
    NSGraphicsContext.saveGraphicsState()
    shadow(color(0.11, 0.13, 0.43, 0.38), blur: 34, y: -16)
    color(0.68, 0.77, 0.98).setFill()
    front.fill()
    NSGraphicsContext.restoreGraphicsState()
    gradient(front, [color(0.64, 0.73, 0.98), color(0.88, 0.95, 1), color(0.99, 1, 1)], angle: 110)
    stroke(front, color(0.93, 1, 1, 0.85), width: 9)

    // Two lines on the front card and a focus mark on the exposed card.
    color(0.25, 0.37, 0.73, 0.86).setFill()
    rounded(353, 509, 208, 32, 16).fill()
    color(0.28, 0.40, 0.75, 0.64).setFill()
    rounded(353, 429, 143, 32, 16).fill()
    color(0.90, 1, 0.99).setFill()
    rounded(664, 652, 25, 54, 12.5).fill()
    rounded(635, 681, 54, 25, 12.5).fill()

    guard let data = bitmap.representation(using: .png, properties: [:]) else {
        throw CocoaError(.fileWriteUnknown)
    }
    return data
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        let name = "icon_\(size)x\(size)\(suffix).png"
        try render(size * scale).write(to: output.appendingPathComponent(name))
    }
}
