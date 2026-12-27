import AppKit
import CoreText
import SwiftUI
import UniformTypeIdentifiers

final class EditorPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Owns the post-capture screenshot editor window (WeChat-style annotation
/// toolbar) and hands finished images to the engine / pin window manager.
final class ScreenshotEditorManager: NSObject {
    private let model: AppModel
    private var panel: EditorPanel?
    private var editorModel: EditorModel?
    private var keyMonitor: Any?
    private var tempURL: URL?

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    var isEditorVisible: Bool { panel?.isVisible ?? false }
    var editorContentView: NSView? { panel?.contentView }
    var currentModel: EditorModel? { editorModel }

    // MARK: Opening

    func open(url: URL) {
        guard let cgImage = EditorModel.loadCGImage(from: url) else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        open(cgImage: cgImage, baseURL: url)
    }

    func open(cgImage: CGImage, baseURL: URL? = nil) {
        if panel != nil {
            closePanel(deleteTemp: true)
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
        let maxDisplay = CGSize(
            width: max(220, vf.width * 0.88 - 24),
            height: max(160, vf.height * 0.88 - 100)
        )
        let m = EditorModel(
            baseImage: cgImage,
            maxDisplaySize: maxDisplay,
            baseURL: baseURL,
            lang: model.lang
        )
        editorModel = m
        tempURL = baseURL

        let actions = EditorActions(
            save: { [weak self] in self?.save() },
            pin: { [weak self] in self?.pin() },
            copy: { [weak self] in self?.copyAndFinish() },
            cancel: { [weak self] in self?.cancel() }
        )
        let hosting = NSHostingView(rootView: ScreenshotEditorView(model: m, actions: actions, material: model.config.windowMaterial))
        let size = NSSize(
            width: max(m.displaySize.width + 24, 512),
            height: m.displaySize.height + 12 + 10 + 44 + 12
        )
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = 14
        hosting.layer?.masksToBounds = true

        let p = EditorPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.appearance = NSAppearance(named: .darkAqua)
        p.animationBehavior = .utilityWindow
        p.contentView = hosting

        var x = vf.midX - size.width / 2
        var y = vf.midY - size.height / 2 + 16
        x = min(max(x, vf.minX + 8), max(vf.minX + 8, vf.maxX - size.width - 8))
        y = min(max(y, vf.minY + 8), max(vf.minY + 8, vf.maxY - size.height - 8))
        p.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        panel = p

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, let panel = self.panel, panel.isKeyWindow, let em = self.editorModel else { return event }
            return self.handleKey(event, model: em) ? nil : event
        }

        p.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { [weak self] in
            guard let self, let em = self.editorModel, let canvas = em.canvas else { return }
            self.panel?.makeFirstResponder(canvas)
            if ProcessInfo.processInfo.environment["PASTEY_DEBUG_FOCUS"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    guard let self, let panel = self.panel else { return }
                    let responder = String(describing: panel.firstResponder)
                    let line = "DEBUG editorFocus key=\(panel.isKeyWindow) active=\(NSApp.isActive) responder=\(responder)\n"
                    FileHandle.standardError.write(Data(line.utf8))
                }
            }
        }
        model.onStatusChange?()
    }

    private func closePanel(deleteTemp: Bool) {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        panel?.orderOut(nil)
        panel = nil
        editorModel = nil
        if deleteTemp, let tempURL {
            try? FileManager.default.removeItem(at: tempURL)
        }
        tempURL = nil
    }

    // MARK: Actions

    private func save() {
        guard let m = editorModel, let panel, let cg = m.renderFinalImage(), let png = EditorModel.pngData(from: cg) else {
            return
        }
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.png]
        savePanel.canCreateDirectories = true
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        savePanel.nameFieldStringValue = "Pastey-\(formatter.string(from: Date())).png"
        savePanel.beginSheetModal(for: panel) { [weak self] response in
            guard let self, response == .OK, let url = savePanel.url else { return }
            do {
                try png.write(to: url)
                self.closePanel(deleteTemp: true)
                self.model.screenshotEditorClosed(
                    notice: self.model.t("Saved to file", "已保存到文件"),
                    kind: .success
                )
            } catch {
                self.model.setNotice(self.model.t("Could not save file", "保存文件失败"), kind: .warning)
            }
        }
    }

    private func copyAndFinish() {
        guard let m = editorModel, let cg = m.renderFinalImage(), let png = EditorModel.pngData(from: cg) else {
            return
        }
        closePanel(deleteTemp: true)
        model.saveScreenshot(cgImage: cg, pngData: png, pin: false)
    }

    private func pin() {
        guard let m = editorModel, let cg = m.renderFinalImage(), let png = EditorModel.pngData(from: cg) else {
            return
        }
        let lang = m.lang
        closePanel(deleteTemp: true)
        PinWindowManager.shared.pin(cgImage: cg, near: NSEvent.mouseLocation, lang: lang)
        model.saveScreenshot(cgImage: cg, pngData: png, pin: true)
    }

    private func cancel() {
        closePanel(deleteTemp: true)
        model.screenshotEditorClosed(notice: nil, kind: .success)
    }

    // MARK: Keyboard shortcuts

    private func handleKey(_ event: NSEvent, model m: EditorModel) -> Bool {
        // While typing a text annotation the field editor owns the keyboard
        // (Return commits, Esc cancels the text edit).
        if m.isEditingText { return false }
        let code = event.keyCode
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let cmd = flags.contains(.command)
        let ctrl = flags.contains(.control)
        let opt = flags.contains(.option)

        if code == 53 || (cmd && code == 13) {
            cancel()
            return true
        }
        if code == 36 || code == 76 || (cmd && code == 8) {
            copyAndFinish()
            return true
        }
        if cmd && code == 6 {
            m.undo()
            return true
        }
        if cmd && code == 1 {
            save()
            return true
        }
        if cmd && code == 2 {
            pin()
            return true
        }
        if !cmd && !ctrl && !opt {
            switch code {
            case 18: m.selectTool(.rectangle); return true
            case 19: m.selectTool(.ellipse); return true
            case 20: m.selectTool(.arrow); return true
            case 21: m.selectTool(.brush); return true
            case 23: m.selectTool(.mosaic); return true
            case 22: m.selectTool(.text); return true
            default: break
            }
        }
        return false
    }

    // MARK: Dev / test helpers

    func openTestImage(demoAnnotations: Bool = false, exportPath: String? = nil) {
        guard let cg = Self.makeTestImage() else { return }
        open(cgImage: cg, baseURL: nil)
        guard let m = editorModel else { return }
        if demoAnnotations {
            addDemoAnnotations(to: m)
        }
        if let exportPath, let png = m.renderFinalPNG() {
            try? png.write(to: URL(fileURLWithPath: exportPath))
        }
    }

    func addDemoAnnotations(to m: EditorModel) {
        m.selectColor(0)
        m.selectLineWidth(1)
        m.add(kind: .rectangle(CGRect(x: 64, y: 78, width: 236, height: 132)))
        m.selectColor(4)
        m.add(kind: .ellipse(CGRect(x: 342, y: 60, width: 170, height: 118)))
        m.selectColor(0)
        m.add(kind: .arrow(CGPoint(x: 182, y: 388), CGPoint(x: 330, y: 292)))
        m.selectColor(2)
        m.selectLineWidth(2)
        let wave: [CGPoint] = (0...40).map { i in
            CGPoint(x: 104 + CGFloat(i) * 7.2, y: 312 + sin(CGFloat(i) * 0.36) * 26)
        }
        m.add(kind: .brush(wave))
        m.selectLineWidth(1)
        m.selectColor(6)
        m.add(kind: .mosaic(CGRect(x: 452, y: 296, width: 232, height: 88)))
        m.selectColor(6)
        m.add(kind: .text("Pastey 截图编辑器", CGPoint(x: 58, y: 28)))
    }

    /// Test-only hooks used by SelfTest.
    func testCommitCopy() { copyAndFinish() }
    func testPin() { pin() }
    func testCancel() { cancel() }

    static func makeTestImage(width: Int = 760, height: Int = 440) -> CGImage? {
        let w = width
        let h = height
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        let heightF = CGFloat(h)

        // Blue → violet sky gradient.
        let colors = [
            CGColor(srgbRed: 0.30, green: 0.68, blue: 0.98, alpha: 1),
            CGColor(srgbRed: 0.55, green: 0.42, blue: 0.95, alpha: 1),
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1]) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: heightF),
                end: CGPoint(x: CGFloat(w), y: 0),
                options: []
            )
        }

        // Decorative soft circles.
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.16))
        ctx.fillEllipse(in: CGRect(x: 560, y: 250, width: 230, height: 230))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0.82, blue: 0.30, alpha: 0.92))
        ctx.fillEllipse(in: CGRect(x: 640, y: 318, width: 78, height: 78))

        // Frosted UI card.
        let card = CGPath(roundedRect: CGRect(x: 44, y: 58, width: 520, height: 288), cornerWidth: 22, cornerHeight: 22, transform: nil)
        ctx.addPath(card)
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.24))
        ctx.fillPath()
        ctx.addPath(card)
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.45))
        ctx.setLineWidth(1.5)
        ctx.strokePath()

        func topText(_ text: String, x: CGFloat, top: CGFloat, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
            let font = NSFont.systemFont(ofSize: size, weight: weight)
            let attributed = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
            let line = CTLineCreateWithAttributedString(attributed)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: x, y: heightF - top - ascent)
            CTLineDraw(line, ctx)
        }

        topText("Design Review", x: 72, top: 98, size: 34, weight: .bold, color: .white)
        topText("Pastey screenshot editor", x: 74, top: 146, size: 17, weight: .medium, color: NSColor.white.withAlphaComponent(0.88))

        // Skeleton text lines.
        let lineWidths: [CGFloat] = [300, 240, 280, 180]
        for (i, width) in lineWidths.enumerated() {
            let bar = CGPath(
                roundedRect: CGRect(x: 74, y: 132 - CGFloat(i) * 22, width: width, height: 9),
                cornerWidth: 4.5,
                cornerHeight: 4.5,
                transform: nil
            )
            ctx.addPath(bar)
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.34))
            ctx.fillPath()
        }

        // Bottom status bars (for mosaic / brush demos).
        let statusWidths: [CGFloat] = [210, 150, 186]
        for (i, width) in statusWidths.enumerated() {
            let bar = CGPath(
                roundedRect: CGRect(x: 452, y: 118 - CGFloat(i) * 20, width: width, height: 8),
                cornerWidth: 4,
                cornerHeight: 4,
                transform: nil
            )
            ctx.addPath(bar)
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.30))
            ctx.fillPath()
        }

        return ctx.makeImage()
    }
}
