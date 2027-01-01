import AppKit
import UniformTypeIdentifiers

/// 管理置顶桌面贴图悬浮窗：无边框、不抢夺焦点、跨桌面空间保持在状态栏层级上方。
final class PinWindowManager: NSObject, NSWindowDelegate {
    static let shared = PinWindowManager()

    private var panels: [PinnedImagePanel] = []

    var pinCount: Int { panels.count }
    var topPanel: NSPanel? { panels.last }
    var topPanelLevel: Int? { panels.last?.level.rawValue }
    var topPanelIsVisible: Bool { panels.last?.isVisible ?? false }

    @discardableResult
    func pin(cgImage: CGImage, near point: NSPoint? = nil, lang: UiLang = .en) -> PinnedImagePanel {
        let pixelSize = CGSize(width: cgImage.width, height: cgImage.height)
        let anchor = point ?? NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor) }) ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)

        let maxW = max(120, vf.width * 0.62)
        let maxH = max(120, vf.height * 0.72)
        let fit = min(1.0, maxW / pixelSize.width, maxH / pixelSize.height)
        let baseSize = CGSize(
            width: max(48, pixelSize.width * fit),
            height: max(48, pixelSize.height * fit)
        )
        let png = EditorModel.pngData(from: cgImage)

        let panel = PinnedImagePanel(
            contentRect: NSRect(origin: .zero, size: baseSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow

        let view = PinnedImageView(frame: NSRect(origin: .zero, size: baseSize), cgImage: cgImage, pngData: png, baseSize: baseSize, lang: lang)
        panel.contentView = view
        panel.delegate = self

        var x = anchor.x - baseSize.width / 2
        var y = anchor.y - baseSize.height / 2
        if vf.width <= baseSize.width + 16 {
            x = vf.midX - baseSize.width / 2
        } else {
            x = min(max(x, vf.minX + 8), vf.maxX - baseSize.width - 8)
        }
        if vf.height <= baseSize.height + 16 {
            y = vf.midY - baseSize.height / 2
        } else {
            y = min(max(y, vf.minY + 8), vf.maxY - baseSize.height - 8)
        }
        panel.setFrameOrigin(NSPoint(x: x, y: y))

        panels.append(panel)
        panel.orderFrontRegardless()
        return panel
    }

    func closeAll() {
        let copy = panels
        panels.removeAll()
        for panel in copy {
            panel.delegate = nil
            panel.orderOut(nil)
            panel.close()
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        panels.removeAll { $0 === window }
    }
}

final class PinnedImagePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class PinnedImageView: NSView {
    private let cgImage: CGImage
    private let pngData: Data?
    private let baseSize: CGSize
    private let lang: UiLang
    private var zoom: CGFloat = 1.0
    private var hoverClose = false
    private var trackingArea: NSTrackingArea?

    init(frame: NSRect, cgImage: CGImage, pngData: Data?, baseSize: CGSize, lang: UiLang) {
        self.cgImage = cgImage
        self.pngData = pngData
        self.baseSize = baseSize
        self.lang = lang
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .openHand)
    }

    private func closeRect() -> NSRect {
        NSRect(x: bounds.maxX - 26, y: 6, width: 20, height: 20)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        let clipPath = NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
        clipPath.addClip()

        context.interpolationQuality = .high
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        image.draw(
            in: bounds,
            from: .zero,
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: [.interpolation: NSImageInterpolation.high.rawValue]
        )

        // 双层细描边确保在浅色与深色背景上均轮廓清晰。
        let outerBorder = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: 6, yRadius: 6)
        outerBorder.lineWidth = 0.5
        NSColor.black.withAlphaComponent(0.22).setStroke()
        outerBorder.stroke()

        let innerBorder = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: 5.5, yRadius: 5.5)
        innerBorder.lineWidth = 0.5
        NSColor.white.withAlphaComponent(0.32).setStroke()
        innerBorder.stroke()
        context.restoreGState()

        if hoverClose {
            let circleRect = closeRect()
            let circle = NSBezierPath(ovalIn: circleRect)
            NSColor.black.withAlphaComponent(0.62).setFill()
            circle.fill()
            NSColor.white.withAlphaComponent(0.35).setStroke()
            circle.lineWidth = 0.8
            circle.stroke()

            let inset = circleRect.insetBy(dx: 6.2, dy: 6.2)
            let cross = NSBezierPath()
            cross.move(to: CGPoint(x: inset.minX, y: inset.minY))
            cross.line(to: CGPoint(x: inset.maxX, y: inset.maxY))
            cross.move(to: CGPoint(x: inset.maxX, y: inset.minY))
            cross.line(to: CGPoint(x: inset.minX, y: inset.maxY))
            cross.lineWidth = 1.5
            cross.lineCapStyle = .round
            NSColor.white.withAlphaComponent(0.92).setStroke()
            cross.stroke()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        hoverClose = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hoverClose = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if hoverClose && closeRect().insetBy(dx: -4, dy: -4).contains(point) {
            window?.close()
            return
        }
        if event.clickCount == 2 {
            // 双击重置为 100% 初始缩放尺寸。
            resetZoom()
            return
        }
        window?.performDrag(with: event)
    }

    private func resetZoom() {
        guard abs(zoom - 1.0) > 0.002, let window else { return }
        zoom = 1.0
        let oldFrame = window.frame
        let center = CGPoint(x: oldFrame.midX, y: oldFrame.midY)
        let origin = CGPoint(x: center.x - baseSize.width / 2, y: center.y - baseSize.height / 2)
        window.setFrame(NSRect(origin: origin, size: baseSize), display: true)
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY
        guard delta != 0, let window else { return }
        let factor = 1.0 + delta * (event.hasPreciseScrollingDeltas ? 0.01 : 0.05)
        let newZoom = min(max(zoom * factor, 0.2), 4.0)
        guard abs(newZoom - zoom) > 0.002 else { return }
        zoom = newZoom
        let oldFrame = window.frame
        let center = CGPoint(x: oldFrame.midX, y: oldFrame.midY)
        let size = CGSize(width: max(24, baseSize.width * zoom), height: max(24, baseSize.height * zoom))
        var origin = CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2)
        let vf = (window.screen ?? NSScreen.main)?.visibleFrame ?? oldFrame
        origin.x = min(max(origin.x, vf.minX - size.width + 40), vf.maxX - 40)
        origin.y = min(max(origin.y, vf.minY - size.height + 40), vf.maxY - 40)
        window.setFrame(NSRect(origin: origin, size: size), display: true)
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        let copy = NSMenuItem(title: tr(lang, "Copy Image", "复制图片"), action: #selector(copyImage), keyEquivalent: "")
        copy.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        copy.target = self
        menu.addItem(copy)

        let save = NSMenuItem(title: tr(lang, "Save as PNG…", "保存为 PNG…"), action: #selector(saveImage), keyEquivalent: "")
        save.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil)
        save.target = self
        menu.addItem(save)

        if abs(zoom - 1.0) > 0.01 {
            let actual = NSMenuItem(title: tr(lang, "Reset Zoom (100%)", "重置缩放 (100%)"), action: #selector(resetZoomMenu), keyEquivalent: "")
            actual.image = NSImage(systemSymbolName: "1.magnifyingglass", accessibilityDescription: nil)
            actual.target = self
            menu.addItem(actual)
        }

        menu.addItem(.separator())
        let close = NSMenuItem(title: tr(lang, "Close Pin", "关闭贴图"), action: #selector(closePinned), keyEquivalent: "")
        close.image = NSImage(systemSymbolName: "xmark.circle", accessibilityDescription: nil)
        close.target = self
        menu.addItem(close)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func resetZoomMenu() {
        resetZoom()
    }

    @objc private func copyImage() {
        guard let pngData else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(pngData, forType: .png)
        if let tiff = EditorModel.tiffData(from: cgImage) {
            pasteboard.setData(tiff, forType: .tiff)
        }
    }

    @objc private func saveImage() {
        guard let window, let pngData else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        panel.nameFieldStringValue = "Pastey-\(formatter.string(from: Date())).png"
        panel.beginSheetModal(for: window) { response in
            if response == .OK, let url = panel.url {
                try? pngData.write(to: url)
            }
        }
    }

    @objc private func closePinned() {
        window?.close()
    }
}
