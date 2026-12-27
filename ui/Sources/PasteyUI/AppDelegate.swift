import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    private var panelController: PanelController!
    private var statusController: StatusBarController!
    private var editorManager: ScreenshotEditorManager!

    func applicationDidFinishLaunching(_ notification: Notification) {
        let env = ProcessInfo.processInfo.environment
        panelController = PanelController(model: model)
        statusController = StatusBarController(model: model)
        panelController.statusController = statusController
        statusController.panelController = panelController
        editorManager = ScreenshotEditorManager(model: model)
        model.isScreenshotEditorVisible = { [weak self] in self?.editorManager.isEditorVisible == true }
        model.onScreenshotCaptured = { [weak self] url in
            self?.editorManager.open(url: url)
        }
        model.onPinImage = { cgImage, lang in
            PinWindowManager.shared.pin(cgImage: cgImage, near: NSEvent.mouseLocation, lang: lang)
        }
        buildMainMenu()
        model.start()

        runDevHooks(env)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        model.shutdown()
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.shutdown()
    }

    func applicationDidResignActive(_ notification: Notification) {
        panelController?.appResignedActive()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // MARK: Main menu (needed for ⌘C/⌘V in text fields and ⌘Q while Settings is key)

    private func buildMainMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appItem.submenu = appMenu
        let about = NSMenuItem(title: "About Pastey", action: #selector(menuAbout), keyEquivalent: "")
        about.target = self
        appMenu.addItem(about)
        appMenu.addItem(.separator())
        let prefs = NSMenuItem(title: "Preferences…", action: #selector(menuPreferences), keyEquivalent: ",")
        prefs.keyEquivalentModifierMask = [.command]
        prefs.target = self
        appMenu.addItem(prefs)
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Hide Pastey", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Quit Pastey", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editItem.submenu = editMenu
        editMenu.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redo)
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))

        NSApp.mainMenu = mainMenu
    }

    @objc private func menuAbout() {
        model.showAboutNotice()
    }

    @objc private func menuPreferences() {
        panelController.openSettings()
    }

    // MARK: Dev / test hooks (PASTEY_START, PASTEY_DUMP_UI, ...)

    private func runDevHooks(_ env: [String: String]) {
        let start = env["PASTEY_START"]?.lowercased() ?? ""
        let dumpUI = env["PASTEY_DUMP_UI"]
        let dumpStatus = env["PASTEY_DUMP_STATUS"]
        let tab = env["PASTEY_SETTINGS_TAB"]
        let quitAfter = env["PASTEY_QUIT_AFTER"].flatMap(Double.init)

        if !start.isEmpty || dumpUI != nil || dumpStatus != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                guard let self else { return }
                if let tab, !tab.isEmpty {
                    self.model.settingsTab = tab
                }
                switch start {
                case "show":
                    self.panelController.showPopup()
                case "preview":
                    self.panelController.showPopup()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                        self?.model.enterPreview()
                    }
                case "settings":
                    self.panelController.openSettings()
                case "editor":
                    self.editorManager.openTestImage(
                        demoAnnotations: env["PASTEY_EDITOR_DEMO"] != nil,
                        exportPath: env["PASTEY_EDITOR_EXPORT"]
                    )
                case "pin":
                    let editor = EditorModel(
                        baseImage: ScreenshotEditorManager.makeTestImage()!,
                        maxDisplaySize: CGSize(width: 700, height: 420),
                        baseURL: nil,
                        lang: self.model.lang
                    )
                    self.editorManager.addDemoAnnotations(to: editor)
                    if let cgImage = editor.renderFinalImage() {
                        PinWindowManager.shared.pin(cgImage: cgImage, near: nil, lang: self.model.lang)
                    }
                case "notice":
                    self.panelController.showPopup()
                    self.model.setNotice(self.model.t("Screenshot saved", "截图已保存"), kind: .success, duration: 30)
                case "warning":
                    self.panelController.showPopup()
                    self.model.setNotice(self.model.t("Enable Screen Recording", "请开启屏幕录制权限"), kind: .warning, duration: 30)
                default:
                    break
                }
            }
        }
        if let dumpUI {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.9) { [weak self] in
                guard let self else { return }
                if self.editorManager.isEditorVisible, let view = self.editorManager.editorContentView {
                    DebugDump.dump(view: view, to: dumpUI)
                } else if let pin = PinWindowManager.shared.topPanel, let view = pin.contentView {
                    DebugDump.dump(view: view, to: dumpUI)
                } else if self.panelController.isSettingsVisible, let view = self.panelController.settingsContentView {
                    DebugDump.dump(view: view, to: dumpUI)
                } else {
                    DebugDump.dump(view: self.panelController.panelView, to: dumpUI)
                }
            }
        }
        if let dumpStatus {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.9) { [weak self] in
                guard let self, let view = self.statusController.buttonView else { return }
                DebugDump.dump(view: view, to: dumpStatus)
            }
        }
        if let quitAfter {
            DispatchQueue.main.asyncAfter(deadline: .now() + quitAfter) {
                NSApp.terminate(nil)
            }
        }
        if env["PASTEY_UITEST"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                guard let self else { return }
                SelfTest.run(
                    model: self.model,
                    panel: self.panelController,
                    status: self.statusController,
                    editorManager: self.editorManager
                )
            }
        }
    }
}
