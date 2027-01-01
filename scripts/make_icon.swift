// 基于高分辨率源图按 Apple macOS App Icon 网格规范（原生 Continuous 圆角与柔和投影）生成全套 iconset。
import AppKit
import CoreGraphics
import SwiftUI

let args = Array(CommandLine.arguments.dropFirst())
let output = URL(fileURLWithPath: args.first ?? "assets/AppIcon.iconset")
let sourcePath = args.count > 1 ? args[1] : "assets/AppIconSource.png"
let previewPath = args.count > 2 ? args[2] : nil

try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

guard let sourceImage = NSImage(contentsOfFile: sourcePath),
      let sourceCG = sourceImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
else {
    fputs("Failed to load source icon artwork at \(sourcePath)\n", stderr)
    exit(1)
}

/// 使用 SwiftUI 原生 `.continuous` 曲线生成与 Apple 系统应用 100% 一致的 Squircle 路径。
func macOSSquirclePath(in rect: CGRect, radius: CGFloat) -> CGPath {
    RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath
}

func render(_ px: Int) throws -> Data {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    bitmap.size = NSSize(width: px, height: px)

    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    let graphics = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = graphics
    let ctx = graphics.cgContext
    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)
    ctx.setAllowsAntialiasing(true)

    let scale = CGFloat(px) / 1024.0
    ctx.scaleBy(x: scale, y: scale)

    // macOS 官方图标安全网格：1024 画布内本体 824x824，四周留白 100px。
    let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = macOSSquirclePath(in: tileRect, radius: 185.4)

    // 1. 底部柔和系统级接触阴影。
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -18),
        blur: 32,
        color: CGColor(srgbRed: 0.05, green: 0.08, blue: 0.14, alpha: 0.28)
    )
    ctx.addPath(squircle)
    ctx.setFillColor(CGColor(srgbRed: 0.96, green: 0.97, blue: 0.98, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. 在连续圆角蒙版内绘制高清源图（轻微放大裁去极边缘留白，使主体比例饱满居中）。
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    let zoomInset: CGFloat = -28
    ctx.draw(sourceCG, in: tileRect.insetBy(dx: zoomInset, dy: zoomInset))
    ctx.restoreGState()

    // 3. 克制的 1.5px 内外微边，确保浅色图标在纯白桌面或浅色窗口下轮廓依然清晰。
    ctx.saveGState()
    let innerBorder = macOSSquirclePath(in: tileRect.insetBy(dx: 1.5, dy: 1.5), radius: 184)
    ctx.addPath(innerBorder)
    ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.65))
    ctx.setLineWidth(3)
    ctx.strokePath()

    ctx.addPath(squircle)
    ctx.setStrokeColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.11))
    ctx.setLineWidth(2)
    ctx.strokePath()
    ctx.restoreGState()

    guard let data = bitmap.representation(using: .png, properties: [:]) else {
        throw CocoaError(.fileWriteUnknown)
    }
    return data
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        let name = "icon_\(size)x\(size)\(suffix).png"
        let png = try render(size * scale)
        try png.write(to: output.appendingPathComponent(name))
        if let previewPath, size == 256 && scale == 2 {
            try png.write(to: URL(fileURLWithPath: previewPath))
        }
    }
}
