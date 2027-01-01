import AppKit
import Darwin
import Foundation

/// Scripted end-to-end test for the SwiftUI front end + Rust engine protocol.
/// Enabled with `PASTEY_UITEST=1` and an isolated `PASTEY_DATA_DIR`.
enum SelfTest {
    private static let demoPNG: [UInt8] = [
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0xF8, 0xCF, 0xC0, 0xF0,
        0x1F, 0x00, 0x05, 0x00, 0x01, 0xFF, 0x89, 0x99, 0x3D, 0x1D, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45,
        0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
    ]

    static func run(
        model: AppModel,
        panel: PanelController,
        status: StatusBarController,
        editorManager: ScreenshotEditorManager
    ) {
        var passed = 0
        var failed = 0

        func check(_ name: String, _ condition: Bool) {
            if condition {
                passed += 1
                print("PASS \(name)")
            } else {
                failed += 1
                print("FAIL \(name)")
            }
        }

        func after(_ seconds: Double, _ block: @escaping () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: block)
        }

        var steps: [(Double, () -> Void)] = []
        func add(_ delay: Double = 0.34, _ block: @escaping () -> Void) {
            steps.append((delay, block))
        }
        var index = 0

        func finish() {
            print("UITEST \(passed) passed, \(failed) failed")
            model.shutdown()
            model.engine.pasteboard.releaseGlobally()
            fflush(stdout)
            exit(failed == 0 ? 0 : 1)
        }

        func next() {
            // The final step is asynchronous (screenshot arm/ingest) and calls
            // finish() from its own completion, so no auto-finish here.
            guard index < steps.count else { return }
            let (delay, block) = steps[index]
            index += 1
            after(delay) {
                block()
                next()
            }
        }

        var pinnedID = 0
        var pinnedText = ""
        var unpinnedID = 0
        var previewDeleteID = 0
        let otherInstanceRunning = NSRunningApplication
            .runningApplications(withBundleIdentifier: "dev.pastey.Pastey")
            .contains { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }

        add(0.0) {
            check("engine state loaded", !model.state.configPath.isEmpty && model.state.items.count >= 6)
            check("status bar controller is wired to the panel", status.panelController != nil)
            if otherInstanceRunning {
                // 开发机后台已运行正式版 Pastey 时，默认热键由正式版独占持有，自测改用隔离组合键验证注册能力。
                check("isolated open hotkey registered", model.setShortcut(.history, to: "ctrl+alt+shift+cmd+h") == nil && model.activeShortcut(.history) != nil)
                check("isolated screenshot hotkey registered", model.setShortcut(.screenshot, to: "ctrl+alt+shift+cmd+j") == nil && model.activeShortcut(.screenshot) != nil)
            } else {
                check("open hotkey registered", model.activeShortcut(.history) != nil)
                check("screenshot hotkey registered", model.activeShortcut(.screenshot) != nil)
            }
            panel.showPopup()
            check("popup visible", panel.isPanelVisible)
            check("popup uses floating level", panel.popupWindowLevel == 3)
        }
        add(0.3) {
            check("search field visible", model.showSearch)
            model.setQuery("github")
        }
        add(0.45) {
            check("typing updates query", model.query == "github")
            check(
                "fuzzy search finds the project URL",
                model.state.visible.count == 1 && (model.item(model.state.visible[0])?.text?.hasPrefix("https://github.com/") ?? false)
            )
            check("count pill source updates", model.state.visible.count == 1)
            model.setQuery("")
        }
        add(0.45) {
            check("clearing query restores items", model.state.visible.count >= 6)
            if let xcode = model.state.items.first(where: { $0.sourceApp == "Xcode" }) {
                pinnedID = xcode.id
                pinnedText = xcode.text ?? ""
                model.select(id: xcode.id)
                check("selecting pinned item works", model.selectedID == xcode.id)
                check("pinned item is first", model.state.visible.first == xcode.id)
            } else {
                check("find pinned demo item", false)
            }
            model.togglePinSelected()
        }
        add(0.4) {
            check("unpin via model works", model.item(pinnedID)?.pinned == false)
            model.select(id: pinnedID)
            model.togglePinSelected()
        }
        add(0.4) {
            check("re-pin works", model.item(pinnedID)?.pinned == true)
            model.enterPreview()
        }
        add(0.3) {
            check("preview mode entered", model.viewMode == .preview && model.panelHeight == 520)
            let before = model.selectedIndex
            model.moveSelection(1)
            check("preview arrow moves selection", model.selectedIndex != before)
            if let spaceEvent = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: " ",
                charactersIgnoringModifiers: " ",
                isARepeat: false,
                keyCode: 49
            ) {
                check("Space key closes preview", model.handleKey(spaceEvent) && model.viewMode == .history)
            } else {
                model.leavePreview()
            }
            if let cmdYEvent = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "y",
                charactersIgnoringModifiers: "y",
                isARepeat: false,
                keyCode: 16
            ) {
                check("Cmd+Y toggles preview on", model.handleKey(cmdYEvent) && model.viewMode == .preview)
                check("Cmd+Y toggles preview off", model.handleKey(cmdYEvent) && model.viewMode == .history)
            }
        }
        add(0.3) {
            check("leaving preview returns to history", model.viewMode == .history && model.panelHeight != 520)
            model.mutateConfig { $0.pasteAutomatically = false }
        }
        add(0.4) {
            check("config update reaches engine", model.config.pasteAutomatically == false)
            model.select(id: pinnedID)
            model.copySelected(opt: false, shift: false)
        }
        add(0.55) {
            check("copy hides panel", !panel.isPanelVisible)
            let clip = model.engine.pasteboard.string(forType: .string)
            if clip != pinnedText {
                print("DEBUG clipboard=\(String(describing: clip)) expected=\(pinnedText)")
            }
            check("clipboard holds copied text", clip == pinnedText)
            check("copy bumps copy count", (model.item(pinnedID)?.copyCount ?? 0) >= 2)
            panel.showPopup()
        }
        add(0.45) {
            check("popup reopens after copy", panel.isPanelVisible)
            if let wechat = model.state.items.first(where: { $0.sourceApp == "WeChat" }) {
                unpinnedID = wechat.id
                model.delete(id: wechat.id)
            } else {
                check("find deletable item", false)
            }
        }
        add(0.4) {
            check("delete removes item", model.item(unpinnedID) == nil)
            if let other = model.state.items.first(where: { !$0.pinned }) {
                previewDeleteID = other.id
                model.select(id: other.id)
                model.enterPreview()
            } else {
                check("find second unpinned item", false)
            }
        }
        add(0.25) {
            check("preview opened for delete", model.viewMode == .preview && model.selectedID == previewDeleteID)
            model.deleteSelected()
        }
        add(0.4) {
            check("delete from preview returns to history", model.viewMode == .history)
            check("preview delete removed its item", model.item(previewDeleteID) == nil)
            check("pinned item survives delete", model.item(pinnedID) != nil)
            panel.openSettings()
        }
        add(0.5) {
            check("settings window opens", panel.isSettingsVisible && !panel.isPanelVisible)
            model.settingsTab = "appearance"
            model.mutateConfig { $0.showFooter = false }
        }
        add(0.45) {
            check("settings mutation applied", model.config.showFooter == false)
            if let raw = try? String(contentsOfFile: model.state.configPath, encoding: .utf8) {
                check("config.json persisted", raw.contains("\"show_footer\": false"))
            } else {
                check("config.json persisted", false)
            }
            model.settingsTab = "shortcuts"
            let original = model.activeShortcut(.history)
            let captureCombo = otherInstanceRunning ? "ctrl+alt+shift+cmd+j" : "command+control+shift+s"
            let duplicate = model.setShortcut(.history, to: captureCombo)
            check("reject equivalent shortcut already assigned to capture", duplicate != nil)
            check("conflict keeps the original global shortcut", model.activeShortcut(.history) == original)
            check("reject a bare letter as a global shortcut", model.setShortcut(.history, to: "p") != nil)
            check("disable history shortcut", model.setShortcut(.history, to: "") == nil && model.activeShortcut(.history) == nil)
            check("register new shortcut live", model.setShortcut(.history, to: "ctrl+alt+shift+cmd+y") == nil)
            model.mutateConfig {
                $0.showFooter = true
                $0.screenshotMode = .window
                $0.screenshotAction = .copy
                $0.appearance = .dark
                $0.windowMaterial = .solid
                $0.menuIcon = .camera
            }
        }
        add {
            check("custom shortcut remains active", model.activeShortcut(.history) == Shortcut("ctrl+alt+shift+cmd+y"))
            let saved = model.state.config
            check("capture defaults persist through engine", saved.screenshotMode == .window && saved.screenshotAction == .copy)
            check("appearance persists through engine", saved.appearance == .dark && saved.windowMaterial == .solid && saved.menuIcon == .camera)
            if otherInstanceRunning {
                check("default shortcut occupied by running instance is detected", !model.restoreShortcutDefaults())
                check("isolated shortcut restores cleanly", model.setShortcut(.history, to: "ctrl+alt+shift+cmd+h") == nil && model.activeShortcut(.history) == Shortcut("ctrl+alt+shift+cmd+h"))
            } else {
                check("restore global shortcuts", model.restoreShortcutDefaults())
                check("default history shortcut is active again", model.activeShortcut(.history) == Shortcut(Config().openHotkey))
            }
        }
        add(0.45) {
            check("footer restored", model.config.showFooter == true)
            model.clearHistory(includePinned: false)
        }
        add(0.45) {
            check(
                "clear unpinned keeps only pinned",
                model.state.items.count == 1 && model.state.items.allSatisfy { $0.pinned }
            )
            model.mutateConfig { $0.clearSystemClipboard = false }
            model.clearHistory(includePinned: true)
        }
        add(0.45) {
            check("clear all empties history", model.state.items.isEmpty)
            model.mutateConfig { $0.clearSystemClipboard = true }
        }
        add(0.4) {
            model.engine.send("arm_screenshot") { response in
                check("arm screenshot accepted", response.ok && (response.state?.screenshotPending ?? false))
                let pasteboard = model.engine.pasteboard
                pasteboard.clearContents()
                after(0.15) {
                    pasteboard.setData(Data(demoPNG), forType: .png)
                }
                after(0.85) {
                    let items = model.state.items
                    check(
                        "screenshot stored as image",
                        items.count == 1 && items[0].kind == "image" && items[0].isScreenshot
                    )
                    check("screenshot source tagged", items.first?.sourceApp == "Screenshot")
                    check(
                        "screenshot saved notice shown",
                        model.notice?.text == model.t("Screenshot saved", "截图已保存")
                    )
                    check("screenshot pending cleared", model.state.screenshotPending == false)
                    model.engine.send("arm_screenshot") { resp in
                        check("arm again sets pending", resp.ok && (resp.state?.screenshotPending ?? true))
                        model.engine.send("cancel_screenshot") { resp2 in
                            check("cancel clears pending", resp2.ok && (resp2.state?.screenshotPending == false))
                            check("status bar item exists", status.buttonView != nil)
                            runEditorChecks(
                                model: model,
                                editorManager: editorManager,
                                check: check,
                                after: after,
                                finish: finish
                            )
                        }
                    }
                }
            }
        }

        next()
    }

    // MARK: Screenshot editor + pin window checks

    private static func runEditorChecks(
        model: AppModel,
        editorManager: ScreenshotEditorManager,
        check: @escaping (String, Bool) -> Void,
        after: @escaping (Double, @escaping () -> Void) -> Void,
        finish: @escaping () -> Void
    ) {
        guard let testCG = ScreenshotEditorManager.makeTestImage(width: 400, height: 240) else {
            check("create editor test image", false)
            finish()
            return
        }

        // 1. Pure annotation model + export renderer.
        let m = EditorModel(baseImage: testCG, maxDisplaySize: CGSize(width: 800, height: 600), baseURL: nil, lang: .zh)
        check("editor display size matches image", m.displaySize == CGSize(width: 400, height: 240))
        let emptyPNG = m.renderFinalPNG()
        m.selectColor(0)
        m.selectLineWidth(1)
        m.add(kind: .rectangle(CGRect(x: 24, y: 24, width: 120, height: 80)))
        m.selectColor(4)
        m.add(kind: .ellipse(CGRect(x: 170, y: 22, width: 90, height: 66)))
        m.selectColor(0)
        m.add(kind: .arrow(CGPoint(x: 40, y: 200), CGPoint(x: 180, y: 130)))
        m.selectColor(2)
        m.selectLineWidth(2)
        m.add(kind: .brush([CGPoint(x: 30, y: 160), CGPoint(x: 70, y: 140), CGPoint(x: 110, y: 168), CGPoint(x: 150, y: 138)]))
        m.selectLineWidth(1)
        m.add(kind: .mosaic(CGRect(x: 250, y: 140, width: 120, height: 70)))
        m.selectColor(6)
        m.add(kind: .text("Pastey 测试", CGPoint(x: 24, y: 196)))
        check("editor stores six annotation types", m.annotations.count == 6)
        if case .mosaic(let mosaicRect)? = m.annotations.first(where: { if case .mosaic = $0.kind { return true } else { return false } })?.kind {
            let id = m.annotations.first(where: { if case .mosaic = $0.kind { return true } else { return false } })!.id
            check("mosaic patch produced", m.mosaicPatch(for: id) != nil && mosaicRect.width > 0)
        } else {
            check("mosaic patch produced", false)
        }
        let annotatedPNG = m.renderFinalPNG()
        if let annotatedPNG, let rep = NSBitmapImageRep(data: annotatedPNG) {
            check("annotated export keeps image dimensions", rep.pixelsWide == 400 && rep.pixelsHigh == 240)
        } else {
            check("annotated export keeps image dimensions", false)
        }
        check("annotated export differs from base image", annotatedPNG != nil && emptyPNG != nil && annotatedPNG != emptyPNG)
        m.undo()
        check("undo removes last annotation", m.annotations.count == 5)
        m.clearAll()
        check("clearAll empties annotations", m.annotations.isEmpty && !m.canUndo)

        // 2. Editor window: open, annotate, commit copy + engine ingestion.
        var countBeforeCopy = 0
        var countBeforePin = 0
        var countBeforeCancel = 0
        var editorCG: CGImage?
        var tempEditorURL: URL?
        var steps: [(Double, () -> Void)] = []
        func addStep(_ delay: Double, _ block: @escaping () -> Void) { steps.append((delay, block)) }
        var index = 0
        func nextStep() {
            guard index < steps.count else {
                finish()
                return
            }
            let (delay, block) = steps[index]
            index += 1
            after(delay) {
                block()
                nextStep()
            }
        }

        // 3. Capture-file → editor wiring (exercises the AppDelegate callback and
        //    temp-file cleanup used by the real screencapture flow).
        addStep(0.1) {
            let url = ScreenshotLauncher.makeTempURL()
            do {
                try Data(demoPNG).write(to: url)
                tempEditorURL = url
                model.onScreenshotCaptured?(url)
            } catch {
                check("write temporary capture file", false)
            }
        }
        addStep(0.65) {
            check(
                "captured file opens editor",
                editorManager.isEditorVisible && editorManager.currentModel?.baseURL == tempEditorURL
            )
            editorManager.testCancel()
        }
        addStep(0.4) {
            check(
                "cancel deletes temporary capture file",
                tempEditorURL.map { !FileManager.default.fileExists(atPath: $0.path) } ?? false
            )
            check("editor closed after cancel", !editorManager.isEditorVisible)
        }

        // 4. Editor window: open, annotate, commit copy + engine ingestion.
        addStep(0.1) {
            guard let cg = ScreenshotEditorManager.makeTestImage() else {
                check("create full-size editor test image", false)
                return
            }
            editorCG = cg
            editorManager.open(cgImage: cg, baseURL: nil)
        }
        addStep(0.6) {
            check("editor window opens", editorManager.isEditorVisible)
            if let em = editorManager.currentModel {
                editorManager.addDemoAnnotations(to: em)
                check("demo annotations added", em.annotations.count == 6)
                em.selectTool(.text)
                em.selectColor(5)
                let ok = em.canvas?.testCommitText("编辑文字 Test", at: CGPoint(x: 130, y: 150)) ?? false
                let hasText = em.annotations.contains { annotation in
                    if case .text(let text, _) = annotation.kind { return text == "编辑文字 Test" }
                    return false
                }
                check("inline text editing commits annotation", ok && hasText)
                em.selectTool(.rectangle)
            } else {
                check("demo annotations added", false)
            }
        }
        addStep(0.35) {
            countBeforeCopy = model.state.items.count
            check("demo annotations persisted", editorManager.currentModel?.annotations.count == 7)
            editorManager.testCommitCopy()
        }
        addStep(1.45) {
            check("editor closes after Done", !editorManager.isEditorVisible)
            check("Done copies edited PNG to clipboard", model.engine.pasteboard.data(forType: .png) != nil)
            let newest = model.state.items.max(by: { ($0.lastCopiedAt, $0.id) < ($1.lastCopiedAt, $1.id) })
            check("edited screenshot stored in history", model.state.items.count == countBeforeCopy + 1)
            check("edited screenshot tagged as screenshot", newest?.isScreenshot == true && newest?.kind == "image")
            check("edited screenshot shows saved notice", model.notice?.text == model.t("Screenshot saved", "截图已保存"))
        }

        // 3. Editor window: annotate and pin on top of all windows.
        addStep(0.15) {
            if let cg = ScreenshotEditorManager.makeTestImage() {
                editorCG = cg
                editorManager.open(cgImage: cg, baseURL: nil)
            }
        }
        addStep(0.6) {
            check("editor reopens for pin", editorManager.isEditorVisible)
            if let em = editorManager.currentModel { editorManager.addDemoAnnotations(to: em) }
        }
        addStep(0.35) {
            countBeforePin = model.state.items.count
            editorManager.testPin()
        }
        addStep(0.95) {
            check("editor closes after Pin", !editorManager.isEditorVisible)
            check("pin window created", PinWindowManager.shared.pinCount == 1)
            check("pin window stays on top", PinWindowManager.shared.topPanelLevel == NSWindow.Level.statusBar.rawValue)
            check("pin window visible", PinWindowManager.shared.topPanelIsVisible)
            // `state.items` is in storage order; inspect the newest item.
            // Pinning renders the same image as Done, so it is de-duplicated.
            let newest = model.state.items.max(by: { ($0.lastCopiedAt, $0.id) < ($1.lastCopiedAt, $1.id) })
            let added = model.state.items.count == countBeforePin + 1
            let deduped = model.state.items.count == countBeforePin && (newest?.copyCount ?? 0) >= 2
            if !(added || deduped) {
                print("DEBUG pin history count=\(model.state.items.count) before=\(countBeforePin) newest=\(String(describing: newest))")
            }
            check("pinned image stored in history", (added || deduped) && newest?.isScreenshot == true)
            check("pinned notice shown", model.notice?.text == model.t("Pinned to desktop", "已钉在桌面"))
            PinWindowManager.shared.closeAll()
        }
        addStep(0.25) {
            check("pin windows can be closed", PinWindowManager.shared.pinCount == 0)
            countBeforeCancel = model.state.items.count
            if let cg = editorCG { editorManager.open(cgImage: cg, baseURL: nil) }
        }
        addStep(0.6) {
            check("editor opens for cancel", editorManager.isEditorVisible)
            editorManager.testCancel()
        }
        addStep(0.45) {
            check("cancel closes editor", !editorManager.isEditorVisible)
            check("cancel leaves history untouched", model.state.items.count == countBeforeCancel)
            check("cancel leaves no pin window", PinWindowManager.shared.pinCount == 0)
        }

        var quickCaptureURL: URL?
        addStep(0.1) {
            let url = ScreenshotLauncher.makeTempURL()
            quickCaptureURL = url
            countBeforeCopy = model.state.items.count
            do {
                try Data(demoPNG).write(to: url)
                model.didCaptureScreenshot(at: url, action: .copy)
            } catch {
                check("write sample for quick capture", false)
            }
        }
        addStep(0.7) {
            check("quick capture skips editor", !editorManager.isEditorVisible)
            check("quick capture removes temporary PNG", quickCaptureURL.map { !FileManager.default.fileExists(atPath: $0.path) } ?? false)
            check("quick capture writes PNG and TIFF", model.engine.pasteboard.data(forType: .png) == Data(demoPNG)
                && model.engine.pasteboard.data(forType: .tiff) != nil)
            check("quick capture appears in screenshot history", model.state.items.count == countBeforeCopy
                && model.state.items.contains { $0.isScreenshot && $0.imageWidth == 1 && $0.copyCount >= 2 })
        }

        nextStep()
    }
}
