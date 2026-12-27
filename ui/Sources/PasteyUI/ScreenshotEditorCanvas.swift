import AppKit
import SwiftUI

struct EditorCanvasRepresentable: NSViewRepresentable {
    @ObservedObject var model: EditorModel

    func makeNSView(context: Context) -> EditorCanvasNSView {
        let view = EditorCanvasNSView(model: model)
        model.canvas = view
        return view
    }

    func updateNSView(_ nsView: EditorCanvasNSView, context: Context) {
        nsView.model = model
        model.canvas = nsView
        nsView.toolChanged()
    }
}

/// Flipped AppKit canvas: draws the screenshot and annotations and handles
/// mouse drawing / inline text editing. SwiftUI owns the toolbar around it.
final class EditorCanvasNSView: NSView, NSTextFieldDelegate {
    var model: EditorModel
    private var dragStart: CGPoint?
    private var dragCurrent: CGPoint?
    private var dragPoints: [CGPoint] = []
    private var activeTool: EditorTool?
    private var activeColorIndex = 0
    private var activeWidthIndex = 1
    private var textField: NSTextField?
    private var textAnchor: CGPoint = .zero
    private var committingText = false

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        model.commitTextHandler = { [weak self] in self?.commitTextEditing() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func toolChanged() {
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: model.tool == .text ? .iBeam : .crosshair)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.interpolationQuality = .high
        // Base image, stretched to the display size computed by the model.
        let base = NSImage(cgImage: model.baseImage, size: NSSize(width: model.baseImage.width, height: model.baseImage.height))
        base.draw(
            in: bounds,
            from: .zero,
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: [.interpolation: NSImageInterpolation.high.rawValue]
        )
        for annotation in model.annotations {
            draw(annotation: annotation)
        }
        if let start = dragStart, let current = dragCurrent, let tool = activeTool {
            drawPreview(
                tool: tool,
                start: start,
                current: current,
                points: dragPoints,
                color: EditorPalette.colors[min(activeColorIndex, EditorPalette.colors.count - 1)],
                lineWidth: EditorPalette.lineWidths[min(activeWidthIndex, EditorPalette.lineWidths.count - 1)]
            )
        }
    }

    // MARK: Coordinate helpers

    private func vp(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x * model.displayScale, y: p.y * model.displayScale)
    }

    private func vr(_ rect: CGRect) -> CGRect {
        CGRect(
            x: rect.minX * model.displayScale,
            y: rect.minY * model.displayScale,
            width: rect.width * model.displayScale,
            height: rect.height * model.displayScale
        )
    }

    private func imagePoint(fromView p: CGPoint) -> CGPoint {
        let s = model.displayScale
        return CGPoint(
            x: min(max(p.x / s, 0), model.pixelSize.width),
            y: min(max(p.y / s, 0), model.pixelSize.height)
        )
    }

    // MARK: Drawing helpers

    private func strokeArrow(from start: CGPoint, to end: CGPoint, color: NSColor, lineWidth: CGFloat) {
        let path = NSBezierPath()
        path.move(to: start)
        path.line(to: end)
        path.lineWidth = lineWidth
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        color.setStroke()
        path.stroke()

        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = sqrt(dx * dx + dy * dy)
        guard length > 1 else { return }
        let angle = atan2(dy, dx)
        let head = max(12.0, lineWidth * 3.4)
        let spread: CGFloat = 0.48
        let headPath = NSBezierPath()
        for sign in [CGFloat(1), CGFloat(-1)] {
            let a = angle + .pi + sign * spread
            headPath.move(to: end)
            headPath.line(to: CGPoint(x: end.x + cos(a) * head, y: end.y + sin(a) * head))
        }
        headPath.lineWidth = lineWidth
        headPath.lineCapStyle = .round
        headPath.lineJoinStyle = .round
        headPath.stroke()
    }

    private func draw(annotation: EditorAnnotation) {
        let color = annotation.color
        let lineWidth = annotation.lineWidthPx * model.displayScale
        color.setStroke()
        color.setFill()
        switch annotation.kind {
        case .rectangle(let rect):
            let r = vr(rect).insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
            let path = NSBezierPath(rect: r)
            path.lineWidth = lineWidth
            path.lineJoinStyle = .round
            path.stroke()
        case .ellipse(let rect):
            let r = vr(rect).insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
            let path = NSBezierPath(ovalIn: r)
            path.lineWidth = lineWidth
            path.stroke()
        case .arrow(let start, let end):
            strokeArrow(from: vp(start), to: vp(end), color: color, lineWidth: lineWidth)
        case .brush(let points):
            guard let first = points.first else { return }
            let path = NSBezierPath()
            path.move(to: vp(first))
            for p in points.dropFirst() { path.line(to: vp(p)) }
            path.lineWidth = lineWidth
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.stroke()
        case .mosaic(let rect):
            guard let patch = model.mosaicPatch(for: annotation.id) else { return }
            let target = vr(rect)
            let patchImage = NSImage(cgImage: patch, size: NSSize(width: patch.width, height: patch.height))
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: target).addClip()
            patchImage.draw(
                in: target,
                from: .zero,
                operation: .sourceOver,
                fraction: 1,
                respectFlipped: true,
                hints: [.interpolation: NSImageInterpolation.none.rawValue]
            )
            NSGraphicsContext.restoreGraphicsState()
            // Subtle dashed outline hints that the region is pixelated.
            let outline = NSBezierPath(rect: target)
            outline.lineWidth = 1
            outline.setLineDash([5, 4], count: 2, phase: 0)
            NSColor.white.withAlphaComponent(0.45).setStroke()
            outline.stroke()
        case .text(let text, let anchor):
            let font = NSFont.systemFont(ofSize: annotation.fontSizePx * model.displayScale, weight: .semibold)
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.6)
            shadow.shadowBlurRadius = max(2, annotation.fontSizePx * model.displayScale * 0.06)
            shadow.shadowOffset = CGSize(width: 0, height: 1)
            let attributed = NSAttributedString(
                string: text,
                attributes: [.font: font, .foregroundColor: color, .shadow: shadow]
            )
            attributed.draw(at: vp(anchor))
        }
    }

    private func drawPreview(tool: EditorTool, start: CGPoint, current: CGPoint, points: [CGPoint], color: NSColor, lineWidth: CGFloat) {
        switch tool {
        case .rectangle:
            let rect = vr(CGRect(x: min(start.x, current.x), y: min(start.y, current.y), width: abs(current.x - start.x), height: abs(current.y - start.y)))
            let path = NSBezierPath(rect: rect)
            path.lineWidth = lineWidth
            color.setStroke()
            path.stroke()
        case .ellipse:
            let rect = vr(CGRect(x: min(start.x, current.x), y: min(start.y, current.y), width: abs(current.x - start.x), height: abs(current.y - start.y)))
            let path = NSBezierPath(ovalIn: rect)
            path.lineWidth = lineWidth
            color.setStroke()
            path.stroke()
        case .arrow:
            if activeWidthIndex >= 0 {
                strokeArrow(from: vp(start), to: vp(current), color: color, lineWidth: lineWidth)
            }
        case .brush:
            guard let first = points.first else { return }
            let path = NSBezierPath()
            path.move(to: vp(first))
            for p in points.dropFirst() { path.line(to: vp(p)) }
            path.lineWidth = lineWidth
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            color.setStroke()
            path.stroke()
        case .mosaic:
            let rect = vr(CGRect(x: min(start.x, current.x), y: min(start.y, current.y), width: abs(current.x - start.x), height: abs(current.y - start.y)))
            NSColor.black.withAlphaComponent(0.18).setFill()
            NSBezierPath(rect: rect).fill()
            let path = NSBezierPath(rect: rect)
            path.lineWidth = 1.5
            path.setLineDash([5, 4], count: 2, phase: 0)
            NSColor.white.withAlphaComponent(0.85).setStroke()
            path.stroke()
        case .text:
            break
        }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if textField != nil { commitTextEditing() }
        let point = imagePoint(fromView: convert(event.locationInWindow, from: nil))
        if model.tool == .text {
            beginTextEditing(at: point)
            return
        }
        dragStart = point
        dragCurrent = point
        dragPoints = [point]
        activeTool = model.tool
        activeColorIndex = model.colorIndex
        activeWidthIndex = model.lineWidthIndex
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragStart != nil else { return }
        let point = imagePoint(fromView: convert(event.locationInWindow, from: nil))
        dragCurrent = point
        if activeTool == .brush {
            if let last = dragPoints.last {
                let dx = point.x - last.x
                let dy = point.y - last.y
                if dx * dx + dy * dy >= 1.5 { dragPoints.append(point) }
            } else {
                dragPoints.append(point)
            }
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = dragStart, let current = dragCurrent, let tool = activeTool else {
            clearDrag()
            return
        }
        let points = dragPoints
        clearDrag()
        let boundsRect = CGRect(origin: .zero, size: model.pixelSize)
        switch tool {
        case .rectangle, .ellipse, .mosaic:
            let rect = CGRect(
                x: min(start.x, current.x),
                y: min(start.y, current.y),
                width: abs(current.x - start.x),
                height: abs(current.y - start.y)
            ).intersection(boundsRect)
            guard rect.width >= 4, rect.height >= 4 else { return }
            switch tool {
            case .rectangle: model.add(kind: .rectangle(rect))
            case .ellipse: model.add(kind: .ellipse(rect))
            default: model.add(kind: .mosaic(rect))
            }
        case .arrow:
            let dx = current.x - start.x
            let dy = current.y - start.y
            guard dx * dx + dy * dy >= 25 else { return }
            model.add(kind: .arrow(start, current))
        case .brush:
            guard points.count >= 2 else { return }
            var length: CGFloat = 0
            for i in 1..<points.count {
                length += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
            }
            guard length >= 3 else { return }
            model.add(kind: .brush(points))
        case .text:
            break
        }
        needsDisplay = true
    }

    private func clearDrag() {
        dragStart = nil
        dragCurrent = nil
        dragPoints = []
        activeTool = nil
    }

    // MARK: Inline text editing

    private func beginTextEditing(at anchor: CGPoint) {
        commitTextEditing()
        let fontPt = model.textFontPt
        let x = anchor.x * model.displayScale
        let y = anchor.y * model.displayScale
        let width = max(140, min(380, bounds.width - x - 4))
        let field = NSTextField(frame: NSRect(x: x, y: y - 2, width: width, height: fontPt * 1.5))
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: fontPt, weight: .semibold)
        field.textColor = model.color
        field.placeholderAttributedString = NSAttributedString(
            string: tr(model.lang, "Type text…", "输入文字…"),
            attributes: [
                .font: NSFont.systemFont(ofSize: fontPt, weight: .semibold),
                .foregroundColor: NSColor.white.withAlphaComponent(0.4),
            ]
        )
        field.delegate = self
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        addSubview(field)
        textField = field
        textAnchor = anchor
        model.setEditing(true)
        window?.makeFirstResponder(field)
    }

    func commitTextEditing() {
        guard let field = textField, !committingText else { return }
        committingText = true
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let anchor = textAnchor
        textField = nil
        model.setEditing(false)
        window?.makeFirstResponder(self)
        field.removeFromSuperview()
        if !text.isEmpty {
            model.add(kind: .text(text, anchor))
        }
        committingText = false
        needsDisplay = true
    }

    /// Test helper: run the same begin/commit path as clicking with the text tool.
    @discardableResult
    func testCommitText(_ text: String, at imagePoint: CGPoint) -> Bool {
        beginTextEditing(at: imagePoint)
        guard let field = textField else { return false }
        field.stringValue = text
        commitTextEditing()
        return true
    }

    func cancelTextEditing() {
        guard let field = textField, !committingText else { return }
        committingText = true
        textField = nil
        model.setEditing(false)
        window?.makeFirstResponder(self)
        field.removeFromSuperview()
        committingText = false
        needsDisplay = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitTextEditing()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelTextEditing()
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if !committingText { commitTextEditing() }
    }
}
