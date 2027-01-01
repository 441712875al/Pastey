import AppKit

/// 菜单栏状态项控制器：采用自适应单色系统模板图标，支持左键唤起面板、右键菜单与 Option+点击暂停监控。
final class StatusBarController: NSObject {
    private let model: AppModel
    private let statusItem: NSStatusItem
    weak var panelController: PanelController?

    init(model: AppModel) {
        self.model = model
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "Pastey"
        }
        update()
    }

    var buttonView: NSView? { statusItem.button }

    var buttonFrameInScreen: NSRect? {
        guard let button = statusItem.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    // MARK: - 状态栏图标与文本更新

    func update() {
        guard let button = statusItem.button else { return }
        let noticeActive = model.notice.map { $0.expires > Date() } ?? false
        let noticeForStatus = model.panelVisible ? nil : (noticeActive ? model.notice : nil)
        let capturePending = model.capturingScreenshot

        var symbol = model.config.menuIcon.symbol
        var title = ""
        if capturePending {
            symbol = "camera.viewfinder"
            title = model.t("Capturing…", "正在截图…")
        } else if let notice = noticeForStatus {
            if model.config.ignoreEvents { symbol = "pause.circle.fill" }
            title = truncate(notice.text, 22)
        } else if model.config.ignoreEvents {
            symbol = "pause.circle.fill"
            title = model.t("Paused", "已暂停")
        } else if model.config.showRecentCopyInMenuBar {
            if let recent = model.state.items.max(by: { ($0.lastCopiedAt, $0.id) < ($1.lastCopiedAt, $1.id) }) {
                title = truncate(primaryLine(recent, special: false, lang: model.lang), 20)
            }
        }

        if let image = Self.symbol(symbol, pointSize: 15, weight: .medium) {
            button.image = image
            button.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        } else {
            button.image = nil
            button.imagePosition = .noImage
            if title.isEmpty { title = "Pastey" }
        }
        button.attributedTitle = title.isEmpty ? NSAttributedString() : Self.title(" " + title)
        let shortcutSuffix = model.activeShortcut(.history).map { " (\($0.label))" } ?? ""
        button.toolTip = "Pastey" + shortcutSuffix
    }

    private static func symbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: "Pastey")?
            .withSymbolConfiguration(config)
        else { return nil }
        image.isTemplate = true
        return image
    }

    private static func title(_ text: String) -> NSAttributedString {
        NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.menuBarFont(ofSize: 12),
                .foregroundColor: NSColor.labelColor,
            ]
        )
    }

    // MARK: - 点击与原生菜单

    @objc private func statusItemClicked(_ sender: Any?) {
        let event = NSApp.currentEvent
        let flags = event?.modifierFlags ?? []
        if event?.type == .rightMouseUp || flags.contains(.control) {
            popUpMenu()
            return
        }
        if flags.contains(.option) {
            model.togglePause()
            return
        }
        model.onTogglePopup?()
    }

    private func popUpMenu() {
        let menu = buildMenu()
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private func addItem(
        _ menu: NSMenu,
        _ title: String,
        _ action: Selector,
        key: String = "",
        modifiers: NSEvent.ModifierFlags = [],
        shortcut: ShortcutAction? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        item.keyEquivalentModifierMask = modifiers
        if let shortcut, let active = model.activeShortcut(shortcut) {
            applyShortcutEquivalent(active, to: item)
        }
        menu.addItem(item)
        return item
    }

    /// 将全局快捷键转换为原生 `NSMenuItem` 右侧标准修饰键显示，代替在标题字符串里手拼空格。
    private func applyShortcutEquivalent(_ shortcut: Shortcut, to item: NSMenuItem) {
        let parts = shortcut.serialized.split(separator: "+").map(String.init)
        guard let keyToken = parts.last, keyToken.count == 1 else { return }
        var mask: NSEvent.ModifierFlags = []
        for mod in parts.dropLast() {
            switch mod {
            case "cmd": mask.insert(.command)
            case "shift": mask.insert(.shift)
            case "alt": mask.insert(.option)
            case "ctrl": mask.insert(.control)
            default: break
            }
        }
        item.keyEquivalent = keyToken.lowercased()
        item.keyEquivalentModifierMask = mask
    }

    private func buildMenu() -> NSMenu {
        let lang = model.lang
        let menu = NSMenu()
        menu.autoenablesItems = false

        _ = addItem(menu, tr(lang, "Show Clipboard History", "显示剪贴板历史"), #selector(showPopup), shortcut: .history)
        menu.addItem(.separator())

        let quickShot = addItem(menu, tr(lang, "Quick Screenshot", "快捷截图"), #selector(quickCapture), shortcut: .screenshot)
        quickShot.isEnabled = !model.captureInProgress
        _ = addItem(menu, tr(lang, "Capture Region", "截取区域"), #selector(captureRegion))
        _ = addItem(menu, tr(lang, "Capture Window", "截取窗口"), #selector(captureWindow))
        _ = addItem(menu, tr(lang, "Capture Full Screen", "截取全屏"), #selector(captureFullScreen))
        menu.addItem(.separator())

        let pause = addItem(menu, tr(lang, "Pause Monitoring", "暂停剪贴板监控"), #selector(togglePause))
        pause.state = model.config.ignoreEvents ? .on : .off
        _ = addItem(menu, tr(lang, "Ignore Next Copy", "忽略下一次复制"), #selector(ignoreNext))
        menu.addItem(.separator())

        _ = addItem(menu, tr(lang, "Clear Unpinned History", "清除未固定的记录"), #selector(clearUnpinned))
        _ = addItem(menu, tr(lang, "Clear All History…", "清除全部记录"), #selector(clearAll))
        menu.addItem(.separator())

        if !Permissions.screenRecordingTrusted {
            _ = addItem(menu, tr(lang, "Grant Screen Recording Access…", "授权屏幕录制权限…"), #selector(openScreenSettings))
            menu.addItem(.separator())
        }

        _ = addItem(menu, tr(lang, "Settings…", "偏好设置…"), #selector(openPreferences), key: ",", modifiers: [.command])
        _ = addItem(menu, tr(lang, "Quit Pastey", "退出 Pastey"), #selector(quit), key: "q", modifiers: [.command])
        return menu
    }

    // MARK: - 菜单动作

    @objc private func showPopup() { panelController?.showPopup() }
    @objc private func quickCapture() { model.requestScreenshot() }
    @objc private func captureRegion() { model.requestScreenshot(.region) }
    @objc private func captureWindow() { model.requestScreenshot(.window) }
    @objc private func captureFullScreen() { model.requestScreenshot(.fullScreen) }
    @objc private func togglePause() { model.togglePause() }
    @objc private func ignoreNext() { model.ignoreNext() }
    @objc private func clearUnpinned() { model.clearHistory(includePinned: false) }
    @objc private func clearAll() { model.clearHistory(includePinned: true) }
    @objc private func openPreferences() { panelController?.openSettings() }
    @objc private func openScreenSettings() { model.openScreenRecordingSettings() }
    @objc private func quit() { NSApp.terminate(nil) }
}
