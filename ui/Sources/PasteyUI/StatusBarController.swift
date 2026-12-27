import AppKit

/// Menu bar item with a styled template icon, optional recent-copy title,
/// rich context menu and Option-click pause shortcuts.
final class StatusBarController: NSObject {
    private let model: AppModel
    private let statusItem: NSStatusItem
    private lazy var logo: NSImage = {
        let image = AppInfo.icon.copy() as? NSImage ?? NSImage(size: NSSize(width: 19, height: 19))
        image.size = NSSize(width: 19, height: 19)
        return image
    }()
    weak var panelController: PanelController?

    init(model: AppModel) {
        self.model = model
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "Pastey — clipboard history"
        }
        update()
    }

    var buttonView: NSView? { statusItem.button }

    var buttonFrameInScreen: NSRect? {
        guard let button = statusItem.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    // MARK: Status item appearance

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
            title = truncate(notice.text, 24)
        } else if model.config.ignoreEvents {
            symbol = "pause.circle.fill"
            title = model.t("Paused", "已暂停")
        } else if model.config.showRecentCopyInMenuBar {
            if let recent = model.state.items.max(by: { ($0.lastCopiedAt, $0.id) < ($1.lastCopiedAt, $1.id) }) {
                title = truncate(primaryLine(recent, special: false, lang: model.lang), 22)
            }
        }

        let showBrand = symbol == MenuIcon.pastey.symbol && model.config.menuIcon == .pastey
        if let image = showBrand ? logo : Self.symbol(symbol, pointSize: 15.5, weight: .medium) {
            button.image = image
            button.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        } else {
            button.image = nil
            button.imagePosition = .noImage
            if title.isEmpty { title = "📋" }
        }
        button.attributedTitle = Self.title(title)
        let history = menuTitle(model.t("Show History", "显示剪贴板历史"), shortcut: .history)
        button.toolTip = "Pastey · " + history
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
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.labelColor,
            ]
        )
    }

    // MARK: Click handling

    @objc private func statusItemClicked(_ sender: Any?) {
        let event = NSApp.currentEvent
        let flags = event?.modifierFlags ?? []
        if event?.type == .rightMouseUp {
            popUpMenu()
            return
        }
        if flags.contains(.option) {
            if flags.contains(.shift) {
                model.ignoreNext()
            } else {
                model.togglePause()
            }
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

    private func menuIcon(_ name: String) -> NSImage? {
        Self.symbol(name, pointSize: 13, weight: .medium)
    }

    private func addItem(
        _ menu: NSMenu,
        _ title: String,
        _ action: Selector,
        key: String = "",
        modifiers: NSEvent.ModifierFlags = [],
        icon: String? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        item.keyEquivalentModifierMask = modifiers
        if let icon, let image = menuIcon(icon) {
            item.image = image
        }
        menu.addItem(item)
        return item
    }

    private func buildMenu() -> NSMenu {
        let lang = model.lang
        let menu = NSMenu()
        menu.autoenablesItems = false

        _ = addItem(menu, menuTitle(tr(lang, "Show History", "显示剪贴板历史"), shortcut: .history), #selector(showPopup), icon: "clock.arrow.circlepath")
        menu.addItem(.separator())
        addItem(menu, menuTitle(tr(lang, "Quick Screenshot", "快捷截图"), shortcut: .screenshot), #selector(quickCapture), icon: "camera.viewfinder")
            .isEnabled = !model.captureInProgress
        _ = addItem(menu, tr(lang, "Capture Region", "截取区域"), #selector(captureRegion), icon: "viewfinder")
        _ = addItem(menu, tr(lang, "Capture Window", "截取窗口"), #selector(captureWindow), icon: "macwindow")
        _ = addItem(menu, tr(lang, "Capture Full Screen", "截取整个屏幕"), #selector(captureFullScreen), icon: "display")
        menu.addItem(.separator())
        let pause = addItem(
            menu,
            tr(lang, "Pause Monitoring", "暂停监控"),
            #selector(togglePause),
            icon: model.config.ignoreEvents ? "play.circle" : "pause.circle"
        )
        pause.state = model.config.ignoreEvents ? .on : .off
        _ = addItem(menu, tr(lang, "Ignore Next Copy", "忽略下一次复制"), #selector(ignoreNext), icon: "forward.end")
        menu.addItem(.separator())
        _ = addItem(menu, tr(lang, "Clear Unpinned History", "清除未固定的记录"), #selector(clearUnpinned), icon: "trash")
        _ = addItem(menu, tr(lang, "Clear All History", "清除全部记录"), #selector(clearAll), icon: "trash.fill")
        menu.addItem(.separator())
        _ = addItem(menu, tr(lang, "Preferences…", "偏好设置…"), #selector(openPreferences), key: ",", modifiers: [.command], icon: "gearshape")
        _ = addItem(menu, tr(lang, "Open Screen Recording Settings…", "打开屏幕录制权限设置…"), #selector(openScreenSettings), icon: "record.circle")
        _ = addItem(menu, tr(lang, "About Pastey", "关于 Pastey"), #selector(about), icon: "info.circle")
        menu.addItem(.separator())
        _ = addItem(menu, tr(lang, "Quit Pastey", "退出 Pastey"), #selector(quit), key: "q", modifiers: [.command], icon: "power")
        return menu
    }

    private func menuTitle(_ title: String, shortcut: ShortcutAction) -> String {
        guard let active = model.activeShortcut(shortcut) else { return title }
        return title + "   " + active.label
    }

    // MARK: Menu actions

    @objc private func showPopup() {
        panelController?.showPopup()
    }

    @objc private func quickCapture() {
        model.requestScreenshot()
    }

    @objc private func captureRegion() {
        model.requestScreenshot(.region)
    }

    @objc private func captureWindow() {
        model.requestScreenshot(.window)
    }

    @objc private func captureFullScreen() {
        model.requestScreenshot(.fullScreen)
    }

    @objc private func togglePause() {
        model.togglePause()
    }

    @objc private func ignoreNext() {
        model.ignoreNext()
    }

    @objc private func clearUnpinned() {
        model.clearHistory(includePinned: false)
    }

    @objc private func clearAll() {
        model.clearHistory(includePinned: true)
    }

    @objc private func openPreferences() {
        panelController?.openSettings()
    }

    @objc private func openScreenSettings() {
        model.openScreenRecordingSettings()
    }

    @objc private func about() {
        model.showAboutNotice()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
