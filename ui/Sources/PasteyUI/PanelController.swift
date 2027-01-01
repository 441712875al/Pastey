import AppKit
import Combine
import SwiftUI

final class PasteyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 管理剪贴板浮动面板与原生 macOS 偏好设置窗口（配备原生 `.preference` 样式 `NSToolbar`）。
final class PanelController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    private let model: AppModel
    private let panel: PasteyPanel
    private let hostingView: NSHostingView<AnyView>
    private var settingsWindow: NSWindow?
    private var settingsToolbar: NSToolbar?
    private var tabSubscription: AnyCancellable?
    private var keyMonitor: Any?
    private var prevApp: NSRunningApplication?
    private var topLeft: NSPoint?
    private var lastPosition: NSPoint?
    private var appliedAppearance: Appearance?
    weak var statusController: StatusBarController?

    init(model: AppModel) {
        self.model = model
        let panel = PasteyPanel(
            contentRect: NSRect(x: 0, y: 0, width: Metrics.width, height: 300),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow

        let hosting = NSHostingView(rootView: AnyView(RootView().environmentObject(model)))
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.layer?.cornerRadius = Metrics.panelRadius
        hosting.layer?.masksToBounds = true
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting

        self.panel = panel
        self.hostingView = hosting
        super.init()
        panel.delegate = self

        model.onTogglePopup = { [weak self] in self?.togglePopup() }
        model.onHidePanel = { [weak self] reactivate in self?.hide(reactivatePrevious: reactivate) }
        model.onOpenSettings = { [weak self] in self?.openSettings() }
        model.onLayoutChange = { [weak self] in self?.layoutChanged() }
        model.onStatusChange = { [weak self] in
            self?.refreshAppearance()
            self?.syncSettingsToolbar()
            self?.statusController?.update()
        }
        model.onQuit = { NSApp.terminate(nil) }

        tabSubscription = model.$settingsTab.sink { [weak self] tabID in
            DispatchQueue.main.async {
                self?.syncSettingsToolbar(tabID: tabID)
            }
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.panel.isVisible, self.panel.isKeyWindow else { return event }
            return self.model.handleKey(event) ? nil : event
        }
    }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    // MARK: - 浮动面板显示与隐藏

    func togglePopup() {
        if panel.isVisible {
            _ = hide(reactivatePrevious: true)
        } else {
            showPopup()
        }
    }

    func showPopup() {
        guard !model.captureInProgress else { return }
        if panel.isVisible {
            model.prepareForShow()
            model.focusTick += 1
            return
        }
        capturePreviousApp()
        model.prepareForShow()
        computeTopLeft()
        applyFrame()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeFirstResponder(hostingView)
        model.focusTick += 1
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panel.isVisible else { return }
            self.panel.makeFirstResponder(self.hostingView)
            if ProcessInfo.processInfo.environment["PASTEY_DEBUG_FOCUS"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    guard let self else { return }
                    let responder = String(describing: self.panel.firstResponder)
                    let line = "DEBUG focus key=\(self.panel.isKeyWindow) active=\(NSApp.isActive) responder=\(responder)\n"
                    FileHandle.standardError.write(Data(line.utf8))
                }
            }
        }
    }

    @discardableResult
    func hide(reactivatePrevious: Bool) -> pid_t? {
        guard panel.isVisible || model.panelVisible else {
            return reactivatePrevious ? activatePreviousApp() : nil
        }
        if let topLeft { lastPosition = topLeft }
        panel.orderOut(nil)
        model.panelDidHide()
        if reactivatePrevious {
            return activatePreviousApp()
        } else {
            prevApp = nil
            return nil
        }
    }

    func appResignedActive() {
        if panel.isVisible {
            _ = hide(reactivatePrevious: false)
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === panel else { return }
        if panel.isVisible {
            _ = hide(reactivatePrevious: false)
        }
    }

    private func capturePreviousApp() {
        let pid = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != pid {
            prevApp = front
        }
    }

    @discardableResult
    private func activatePreviousApp() -> pid_t? {
        let targetPID = prevApp?.processIdentifier
        if let app = prevApp {
            app.activate(options: [.activateAllWindows])
        }
        prevApp = nil
        return targetPID
    }

    // MARK: - 面板定位与尺寸计算

    func layoutChanged() {
        guard panel.isVisible else { return }
        applyFrame()
    }

    private func applyFrame() {
        guard let anchor = topLeft else { return }
        let width = Metrics.width
        let height = max(120, model.panelHeight)
        let clamped = clampTopLeft(anchor, width: width, height: height)
        topLeft = clamped
        let frame = NSRect(x: clamped.x, y: clamped.y - height, width: width, height: height)
        panel.setFrame(frame, display: true)
        hostingView.frame = NSRect(origin: .zero, size: frame.size)
        panel.invalidateShadow()
    }

    private func visibleFrame(for point: NSPoint) -> NSRect {
        for screen in NSScreen.screens where screen.frame.contains(point) {
            return screen.visibleFrame
        }
        return NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 25, width: 1440, height: 875)
    }

    private func clampTopLeft(_ point: NSPoint, width: CGFloat, height: CGFloat) -> NSPoint {
        let probe = NSPoint(x: point.x + width / 2, y: point.y - height / 2)
        let vf = visibleFrame(for: probe)
        let margin: CGFloat = 8
        let minX = vf.minX + margin
        let maxX = vf.maxX - width - margin
        let x = maxX < minX ? vf.maxX - width : min(max(point.x, minX), maxX)
        let maxTop = vf.maxY - margin
        let minTop = vf.minY + height + margin
        let y = minTop > maxTop ? maxTop : min(max(point.y, minTop), maxTop)
        return NSPoint(x: x, y: y)
    }

    private func computeTopLeft() {
        let width = Metrics.width
        let height = max(120, model.panelHeight)
        let mouse = NSEvent.mouseLocation
        let candidate: NSPoint
        switch model.config.popupAt {
        case .cursor:
            candidate = NSPoint(x: mouse.x - width / 2, y: mouse.y - 12)
        case .screenCenter:
            let vf = visibleFrame(for: mouse)
            candidate = NSPoint(x: vf.midX - width / 2, y: vf.midY + height / 2)
        case .menuIcon:
            if let frame = statusController?.buttonFrameInScreen {
                candidate = NSPoint(x: frame.midX - width / 2, y: frame.minY - 6)
            } else {
                candidate = NSPoint(x: mouse.x - width / 2, y: mouse.y - 12)
            }
        case .lastPosition:
            if let last = lastPosition {
                candidate = last
            } else {
                candidate = NSPoint(x: mouse.x - width / 2, y: mouse.y - 12)
            }
        }
        topLeft = clampTopLeft(candidate, width: width, height: height)
    }

    // MARK: - 原生 macOS 偏好设置窗口（NSToolbar .preference）

    func openSettings() {
        if panel.isVisible {
            _ = hide(reactivatePrevious: false)
        }
        if settingsWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: SettingsView.size),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.toolbarStyle = .preference

            let toolbar = NSToolbar(identifier: "PasteyPreferencesToolbar")
            toolbar.delegate = self
            toolbar.allowsUserCustomization = false
            toolbar.autosavesConfiguration = false
            toolbar.displayMode = .iconAndLabel
            window.toolbar = toolbar
            self.settingsToolbar = toolbar

            let content = NSHostingView(rootView: SettingsView().environmentObject(model))
            content.frame = NSRect(origin: .zero, size: SettingsView.size)
            window.contentView = content
            window.setContentSize(SettingsView.size)
            window.center()
            window.setFrameAutosaveName("PasteyNativePreferencesWindow")
            settingsWindow = window
        }
        syncSettingsToolbar(tabID: model.settingsTab)
        model.settingsOpen = true
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func syncSettingsToolbar(tabID: String? = nil) {
        guard let window = settingsWindow else { return }
        let activeID = tabID ?? model.settingsTab
        let tab = SettingsCatalog.tab(for: activeID)
        let identifier = NSToolbarItem.Identifier(tab.id)
        if settingsToolbar?.selectedItemIdentifier != identifier {
            settingsToolbar?.selectedItemIdentifier = identifier
        }
        window.title = model.t(tab.en, tab.zh)
        if let items = settingsToolbar?.items {
            for item in items {
                let info = SettingsCatalog.tab(for: item.itemIdentifier.rawValue)
                let label = model.t(info.en, info.zh)
                if item.label != label {
                    item.label = label
                    item.paletteLabel = label
                }
            }
        }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsCatalog.tabs.map { NSToolbarItem.Identifier($0.id) }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsCatalog.tabs.map { NSToolbarItem.Identifier($0.id) }
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsCatalog.tabs.map { NSToolbarItem.Identifier($0.id) }
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        let info = SettingsCatalog.tab(for: itemIdentifier.rawValue)
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        let label = model.t(info.en, info.zh)
        item.label = label
        item.paletteLabel = label
        item.image = NSImage(systemSymbolName: info.icon, accessibilityDescription: label)
        item.target = self
        item.action = #selector(selectSettingsTab(_:))
        return item
    }

    @objc private func selectSettingsTab(_ sender: NSToolbarItem) {
        let id = sender.itemIdentifier.rawValue
        if model.settingsTab != id {
            model.settingsTab = id
        }
        syncSettingsToolbar(tabID: id)
    }

    private func refreshAppearance() {
        let override = ProcessInfo.processInfo.environment["PASTEY_FORCE_APPEARANCE"]
        let appearance = override.flatMap(Appearance.init(rawValue:)) ?? model.config.appearance
        guard appliedAppearance != appearance else { return }
        NSApp.appearance = appearance.appKitAppearance
        appliedAppearance = appearance
    }

    // MARK: - 开发与测试辅助访问器

    var panelView: NSView { panel.contentView ?? hostingView }
    var settingsContentView: NSView? { settingsWindow?.contentView?.superview ?? settingsWindow?.contentView }
    var isSettingsVisible: Bool { settingsWindow?.isVisible ?? false }
    var isPanelVisible: Bool { panel.isVisible }
    var popupFrame: NSRect { panel.frame }
    var popupWindowLevel: Int { panel.level.rawValue }
}
