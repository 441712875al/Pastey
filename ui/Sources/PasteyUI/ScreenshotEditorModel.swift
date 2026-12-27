import AppKit
import CoreImage
import CoreText
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum EditorTool: String, CaseIterable, Identifiable {
    case rectangle, ellipse, arrow, brush, mosaic, text

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .arrow: return "arrow.up.right"
        case .brush: return "pencil.tip"
        case .mosaic: return "square.grid.3x3.fill"
        case .text: return "character.cursor.ibeam"
        }
    }

    func title(_ lang: UiLang) -> String {
        switch self {
        case .rectangle: return tr(lang, "Rectangle", "矩形")
        case .ellipse: return tr(lang, "Ellipse", "椭圆")
        case .arrow: return tr(lang, "Arrow", "箭头")
        case .brush: return tr(lang, "Brush", "画笔")
        case .mosaic: return tr(lang, "Mosaic", "马赛克")
        case .text: return tr(lang, "Text", "文字")
        }
    }
}

enum EditorPalette {
    /// Red is selected by default (same as WeChat's screenshot tool).
    static let colors: [NSColor] = [
        NSColor(srgbRed: 1.00, green: 0.23, blue: 0.19, alpha: 1), // red
        NSColor(srgbRed: 1.00, green: 0.58, blue: 0.00, alpha: 1), // orange
        NSColor(srgbRed: 1.00, green: 0.80, blue: 0.00, alpha: 1), // yellow
        NSColor(srgbRed: 0.20, green: 0.78, blue: 0.35, alpha: 1), // green
        NSColor(srgbRed: 0.04, green: 0.52, blue: 1.00, alpha: 1), // blue
        NSColor(srgbRed: 0.64, green: 0.36, blue: 0.96, alpha: 1), // purple
        NSColor(srgbRed: 1.00, green: 1.00, blue: 1.00, alpha: 1), // white
        NSColor(srgbRed: 0.10, green: 0.10, blue: 0.11, alpha: 1), // black
    ]

    static let lineWidths: [CGFloat] = [2, 4, 7]
}

/// One committed annotation. Geometry is stored in image pixel coordinates
/// with a top-left origin so export is independent of the editor's display scale.
struct EditorAnnotation: Identifiable {
    enum Kind {
        case rectangle(CGRect)
        case ellipse(CGRect)
        case arrow(CGPoint, CGPoint)
        case brush([CGPoint])
        case mosaic(CGRect)
        case text(String, CGPoint)
    }

    let id = UUID()
    var kind: Kind
    var color: NSColor
    /// Stroke width in image pixels.
    var lineWidthPx: CGFloat
    /// Font size in image pixels (text annotations only).
    var fontSizePx: CGFloat
}

final class EditorModel: ObservableObject {
    let baseImage: CGImage
    let pixelSize: CGSize
    let displayScale: CGFloat
    let displaySize: CGSize
    let baseURL: URL?
    let lang: UiLang

    @Published var annotations: [EditorAnnotation] = []
    @Published var tool: EditorTool = .rectangle
    @Published var colorIndex: Int = 0
    @Published var lineWidthIndex: Int = 1
    @Published var isEditingText: Bool = false

    private var mosaicCache: [UUID: CGImage] = [:]
    private var ciContext = CIContext(options: [.useSoftwareRenderer: false])
    /// Set by the canvas so toolbar actions can commit an in-progress text field.
    var commitTextHandler: (() -> Void)?
    /// Weak reference to the canvas for cursor updates when the tool changes.
    weak var canvas: EditorCanvasNSView?

    init(baseImage: CGImage, maxDisplaySize: CGSize, baseURL: URL?, lang: UiLang) {
        self.baseImage = baseImage
        self.pixelSize = CGSize(width: baseImage.width, height: baseImage.height)
        self.baseURL = baseURL
        self.lang = lang
        let maxW = max(120, maxDisplaySize.width)
        let maxH = max(120, maxDisplaySize.height)
        let scale = min(1.0, maxW / CGFloat(baseImage.width), maxH / CGFloat(baseImage.height))
        self.displayScale = max(scale, 0.01)
        self.displaySize = CGSize(
            width: CGFloat(baseImage.width) * self.displayScale,
            height: CGFloat(baseImage.height) * self.displayScale
        )
    }

    func t(_ en: String, _ zh: String) -> String { tr(lang, en, zh) }

    var color: NSColor { EditorPalette.colors[min(colorIndex, EditorPalette.colors.count - 1)] }
    var lineWidthPt: CGFloat { EditorPalette.lineWidths[min(lineWidthIndex, EditorPalette.lineWidths.count - 1)] }
    var lineWidthPx: CGFloat { lineWidthPt / displayScale }
    var textFontPt: CGFloat {
        switch lineWidthIndex {
        case 0: return 16
        case 2: return 26
        default: return 20
        }
    }
    var textFontPx: CGFloat { textFontPt / displayScale }
    var canUndo: Bool { !annotations.isEmpty }

    // MARK: Editing state

    func commitEditingText() {
        commitTextHandler?()
    }

    func selectTool(_ newTool: EditorTool) {
        guard newTool != tool else { return }
        commitEditingText()
        tool = newTool
        canvas?.toolChanged()
    }

    func selectColor(_ index: Int) {
        commitEditingText()
        colorIndex = min(max(index, 0), EditorPalette.colors.count - 1)
    }

    func selectLineWidth(_ index: Int) {
        commitEditingText()
        lineWidthIndex = min(max(index, 0), EditorPalette.lineWidths.count - 1)
    }

    func setEditing(_ editing: Bool) {
        if isEditingText != editing { isEditingText = editing }
    }

    func add(kind: EditorAnnotation.Kind) {
        let annotation = EditorAnnotation(
            kind: kind,
            color: color,
            lineWidthPx: lineWidthPx,
            fontSizePx: textFontPx
        )
        if case .mosaic(let rect) = kind {
            mosaicCache[annotation.id] = makeMosaicPatch(for: rect)
        }
        annotations.append(annotation)
    }

    func undo() {
        commitEditingText()
        guard let last = annotations.popLast() else { return }
        mosaicCache.removeValue(forKey: last.id)
        canvas?.needsDisplay = true
    }

    func clearAll() {
        commitEditingText()
        annotations.removeAll()
        mosaicCache.removeAll()
        canvas?.needsDisplay = true
    }

    func mosaicPatch(for id: UUID) -> CGImage? { mosaicCache[id] }

    // MARK: Rendering

    private func makeMosaicPatch(for topLeftRect: CGRect) -> CGImage? {
        let rect = topLeftRect.intersection(CGRect(origin: .zero, size: pixelSize)).integral
        guard rect.width >= 4, rect.height >= 4 else { return nil }
        // Mosaic blocks look consistent on screen regardless of image scale.
        let blockPx = max(8.0, 12.0 / displayScale)
        let h = pixelSize.height
        let ciRect = CGRect(x: rect.minX, y: h - rect.maxY, width: rect.width, height: rect.height)
        let ciBase = CIImage(cgImage: baseImage)
        guard let filter = CIFilter(name: "CIPixellate") else { return nil }
        filter.setValue(ciBase.cropped(to: ciRect), forKey: kCIInputImageKey)
        filter.setValue(blockPx, forKey: kCIInputScaleKey)
        filter.setValue(CIVector(x: ciRect.midX, y: ciRect.midY), forKey: kCIInputCenterKey)
        guard let output = filter.outputImage?.cropped(to: ciRect) else { return nil }
        return ciContext.createCGImage(output, from: ciRect)
    }

    /// Render the screenshot with all annotations at full image resolution.
    func renderFinalImage() -> CGImage? {
        commitEditingText()
        let w = baseImage.width
        let h = baseImage.height
        guard w > 0, h > 0, let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        let full = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.draw(baseImage, in: full)

        let height = CGFloat(h)
        func flip(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
        }
        func flip(_ point: CGPoint) -> CGPoint {
            CGPoint(x: point.x, y: height - point.y)
        }
        func strokeColor(_ color: NSColor) -> CGColor {
            color.usingColorSpace(.sRGB)?.cgColor ?? color.cgColor
        }

        ctx.saveGState()
        ctx.clip(to: full)
        for annotation in annotations {
            let cg = strokeColor(annotation.color)
            let lineWidth = annotation.lineWidthPx
            ctx.setStrokeColor(cg)
            ctx.setFillColor(cg)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            switch annotation.kind {
            case .rectangle(let rect):
                let r = flip(rect)
                ctx.stroke(r.insetBy(dx: lineWidth / 2, dy: lineWidth / 2))
            case .ellipse(let rect):
                let r = flip(rect)
                ctx.strokeEllipse(in: r.insetBy(dx: lineWidth / 2, dy: lineWidth / 2))
            case .arrow(let start, let end):
                let s = flip(start)
                let e = flip(end)
                ctx.move(to: s)
                ctx.addLine(to: e)
                ctx.strokePath()
                let dx = e.x - s.x
                let dy = e.y - s.y
                let length = sqrt(dx * dx + dy * dy)
                if length > 1 {
                    let angle = atan2(dy, dx)
                    let head = max(12.0, lineWidth * 3.4)
                    let spread: CGFloat = 0.48
                    for sign in [CGFloat(1), CGFloat(-1)] {
                        let a = angle + .pi + sign * spread
                        ctx.move(to: e)
                        ctx.addLine(to: CGPoint(x: e.x + cos(a) * head, y: e.y + sin(a) * head))
                    }
                    ctx.strokePath()
                }
            case .brush(let points):
                guard let first = points.first else { break }
                ctx.move(to: flip(first))
                for p in points.dropFirst() {
                    ctx.addLine(to: flip(p))
                }
                ctx.strokePath()
            case .mosaic(let rect):
                if let patch = mosaicCache[annotation.id] {
                    let r = flip(rect)
                    ctx.saveGState()
                    ctx.clip(to: r)
                    ctx.draw(patch, in: r)
                    ctx.restoreGState()
                }
            case .text(let text, let topLeft):
                let font = CTFontCreateWithName("PingFangSC-Semibold" as CFString, annotation.fontSizePx, nil)
                let fallbackFont = NSFont.systemFont(ofSize: annotation.fontSizePx, weight: .semibold)
                let actualFont = (font as CTFont?) ?? fallbackFont as CTFont
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: actualFont,
                    .foregroundColor: annotation.color,
                ]
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
                var ascent: CGFloat = 0
                var descent: CGFloat = 0
                var leading: CGFloat = 0
                CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
                let origin = CGPoint(x: topLeft.x, y: height - topLeft.y - ascent)
                ctx.saveGState()
                ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: max(2, annotation.fontSizePx * 0.06), color: CGColor(gray: 0, alpha: 0.55))
                ctx.textMatrix = .identity
                ctx.textPosition = origin
                CTLineDraw(line, ctx)
                ctx.restoreGState()
            }
        }
        ctx.restoreGState()
        return ctx.makeImage()
    }

    func renderFinalPNG() -> Data? {
        guard let image = renderFinalImage() else { return nil }
        return Self.pngData(from: image)
    }

    static func pngData(from image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    static func tiffData(from image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.tiff.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    static func loadCGImage(from url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    static func loadCGImage(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}
