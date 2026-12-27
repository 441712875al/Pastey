import AppKit
import Combine
import SwiftUI

/// Front-end state and orchestration. The Rust engine is the source of truth
/// for history/config; this model mirrors it for SwiftUI and drives actions.
final class AppModel: ObservableObject {
    let engine = EngineClient()

    @Published var state: EngineState = .placeholder
    @Published var query: String = ""
    @Published var selectedIndex: Int = 0
    @Published var viewMode: ViewMode = .history
    @Published var notice: Notice?
    @Published var focusTick: Int = 0
    @Published var panelVisible: Bool = false
    @Published var settingsOpen: Bool = false
    @Published var settingsTab: String = "general"
    @Published var imageCache: [Int: NSImage] = [:]
    @Published var capturingScreenshot: Bool = false

    private(set) var itemsByID: [Int: EngineItem] = [:]
    private var loadingImages: Set<Int> = []
    private var imageWaiters: [Int: [(NSImage?) -> Void]] = [:]
    private var noticeWorkItem: DispatchWorkItem?
    private var newestStampSeen: Int64 = 0
    private let hotkeys = HotKeyManager()
    private var lastShortcutConfig: [String]?
    var recordShortcut: ((Shortcut) -> Void)?
    @Published private var pendingConfig: Config?
    private var configRevision = 0
    private var pendingScreenshotNotice: String?
    private var screenshotPreviousApp: NSRunningApplication?
    private var savingScreenshot = false
    var isScreenshotEditorVisible: (() -> Bool)?

    // Wired by AppDelegate / PanelController.
    var onTogglePopup: (() -> Void)?
    var onHidePanel: ((Bool) -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenPreviewSettings: (() -> Void)?
    var onLayoutChange: (() -> Void)?
    var onStatusChange: (() -> Void)?
    var onQuit: (() -> Void)?
    var onScreenshotCaptured: ((URL) -> Void)?
    var onPinImage: ((CGImage, UiLang) -> Void)?

    // MARK: Derived state

    var config: Config { pendingConfig ?? state.config }
    var lang: UiLang { UiLang.resolve(config.language) }
    var captureInProgress: Bool { capturingScreenshot || savingScreenshot || isScreenshotEditorVisible?() == true }

    func activeShortcut(_ action: ShortcutAction) -> Shortcut? {
        hotkeys.activeShortcut(for: action)
    }

    func t(_ en: String, _ zh: String) -> String { tr(lang, en, zh) }

    var visibleIDs: [Int] { state.visible }
    var selectedID: Int? {
        guard selectedIndex >= 0 && selectedIndex < state.visible.count else { return nil }
        return state.visible[selectedIndex]
    }

    var showSearch: Bool {
        config.searchVisibility == .always || !query.isEmpty
    }

    /// Exact popup height for the current view/selection count (the panel uses
    /// this to resize itself, preserving the top-left corner).
    var panelHeight: CGFloat {
        if viewMode == .preview { return 568 }
        let header = showSearch ? Metrics.headerHeight : 0
        let rows: CGFloat = state.visible.isEmpty
            ? 188
            : CGFloat(min(state.visible.count, 8)) * Metrics.rowHeight + 8
        let footer = config.showFooter ? Metrics.footerHeight : 0
        return header + rows + footer
    }

    func item(_ id: Int) -> EngineItem? { itemsByID[id] }

    func image(_ id: Int) -> NSImage? { imageCache[id] }

    // MARK: Lifecycle

    func start() {
        engine.onEvent = { [weak self] event in self?.handleEvent(event) }
        engine.onExit = { [weak self] in
            self?.setNotice(self?.t("Engine stopped", "引擎已停止") ?? "Engine stopped", kind: .warning, duration: 6)
        }
        engine.start()
        hotkeys.onAction = { [weak self] action, key in
            guard let self else { return }
            if let record = self.recordShortcut, NSApp.isActive {
                record(key)
                return
            }
            guard !self.captureInProgress else { return }
            switch action {
            case .history: self.onTogglePopup?()
            case .screenshot: self.requestScreenshot()
            }
        }
        engine.send("get_state") { [weak self] response in
            guard let self, response.ok, let state = response.state else { return }
            self.applyState(state, keepSelection: false)
        }
    }

    func shutdown() {
        engine.shutdown()
    }

    private func handleEvent(_ event: EngineEvent) {
        switch event.event {
        case "ready", "state":
            if let state = event.state { applyState(state, fromEvent: true) }
        case "screenshot_saved":
            let message = pendingScreenshotNotice ?? t("Screenshot saved", "截图已保存")
            pendingScreenshotNotice = nil
            setNotice(message, kind: .success, duration: 3)
        default:
            break
        }
    }

    private func applyState(_ new: EngineState, fromEvent: Bool = false, keepSelection: Bool = true) {
        let previousSelected = selectedID
        let previousNewest = newestStampSeen
        itemsByID = Dictionary(new.items.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        state = new
        let validIDs = Set(new.items.map(\.id))
        imageCache = imageCache.filter { validIDs.contains($0.key) }

        let newNewest = new.items.map(\.lastCopiedAt).max() ?? 0
        newestStampSeen = newNewest
        if fromEvent && new.config.playSound && newNewest > previousNewest {
            Haptics.playCopySound()
        }

        if keepSelection, let previousSelected, let idx = new.visible.firstIndex(of: previousSelected) {
            selectedIndex = idx
        } else if !keepSelection {
            selectedIndex = 0
        } else {
            selectedIndex = min(max(0, selectedIndex), max(0, new.visible.count - 1))
        }

        syncShortcuts()
        onLayoutChange?()
        onStatusChange?()
    }

    // MARK: History interactions

    func prepareForShow() {
        viewMode = .history
        query = ""
        selectedIndex = 0
        notice = nil
        noticeWorkItem?.cancel()
        panelVisible = true
        engine.send("set_query", ["query": ""]) { [weak self] response in
            guard let self, response.ok, let state = response.state else { return }
            self.applyState(state, keepSelection: false)
        }
        onLayoutChange?()
        onStatusChange?()
    }

    func panelDidHide() {
        panelVisible = false
        viewMode = .history
        onStatusChange?()
    }

    func setQuery(_ newValue: String) {
        guard newValue != query else { return }
        query = newValue
        selectedIndex = 0
        onLayoutChange?()
        engine.send("set_query", ["query": newValue]) { [weak self] response in
            guard let self, response.ok, let state = response.state else { return }
            self.applyState(state, keepSelection: false)
        }
    }

    func moveSelection(_ delta: Int) {
        let count = state.visible.count
        guard count > 0 else { return }
        selectedIndex = (selectedIndex + delta + count) % count
    }

    func select(id: Int) {
        if let idx = state.visible.firstIndex(of: id) {
            selectedIndex = idx
        }
    }

    func clickItem(_ id: Int) {
        let flags = NSEvent.modifierFlags
        let opt = flags.contains(.option)
        let shift = flags.contains(.shift)
        select(id: id)
        copySelected(opt: opt, shift: shift)
    }

    func copySelected(opt: Bool, shift: Bool) {
        guard let id = selectedID else { return }
        let paste = opt || config.pasteAutomatically
        let plain = opt && shift
        copyItem(id: id, paste: paste, plain: plain, close: true)
    }

    func copyItem(id: Int, paste: Bool, plain: Bool, close: Bool) {
        engine.send("copy", ["id": id, "plain": plain]) { [weak self] response in
            guard let self else { return }
            guard response.ok else {
                self.setNotice(response.error ?? self.t("Copy failed", "复制失败"), kind: .warning)
                return
            }
            if let state = response.state { self.applyState(state, keepSelection: true) }
            guard close else { return }
            self.viewMode = .history
            self.onHidePanel?(true)
            if paste {
                guard Permissions.accessibilityTrusted else {
                    self.setNotice(
                        self.t("Accessibility needed to paste", "请授权辅助功能以自动粘贴"),
                        kind: .warning,
                        duration: 5
                    )
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                    PasteHelper.sendCmdV()
                }
            }
        }
    }

    private func setPinned(id: Int, pinned: Bool) {
        engine.send("pin", ["id": id, "pinned": pinned]) { [weak self] response in
            guard let self, response.ok, let state = response.state else { return }
            self.applyState(state, keepSelection: true)
            self.setNotice(
                pinned ? self.t("Pinned", "已固定") : self.t("Unpinned", "已取消固定"),
                kind: .success,
                duration: 2.2
            )
        }
    }

    func togglePinSelected() {
        guard let id = selectedID, let item = item(id) else { return }
        setPinned(id: id, pinned: !item.pinned)
    }

    func togglePin(id: Int) {
        guard let item = item(id) else { return }
        setPinned(id: id, pinned: !item.pinned)
    }

    func deleteSelected() {
        guard let id = selectedID else { return }
        delete(id: id)
    }

    func delete(id: Int) {
        engine.send("delete", ["id": id]) { [weak self] response in
            guard let self, response.ok, let state = response.state else { return }
            self.applyState(state, keepSelection: true)
            if self.viewMode == .preview {
                self.viewMode = .history
                self.onLayoutChange?()
            }
            self.setNotice(self.t("Deleted", "已删除"), kind: .success, duration: 2.2)
        }
    }

    func clearHistory(includePinned: Bool) {
        engine.send("clear", ["include_pinned": includePinned]) { [weak self] response in
            guard let self, response.ok, let state = response.state else { return }
            self.selectedIndex = 0
            self.applyState(state, keepSelection: false)
            self.setNotice(
                includePinned ? self.t("History cleared", "历史已清空") : self.t("Unpinned items cleared", "已清除未固定的记录"),
                kind: .success,
                duration: 2.5
            )
        }
    }

    func togglePause() {
        var next = config
        next.ignoreEvents.toggle()
        updateConfig(next)
        setNotice(
            next.ignoreEvents ? t("Monitoring paused", "已暂停监控") : t("Monitoring resumed", "已恢复监控"),
            kind: .success,
            duration: 2.5
        )
    }

    func ignoreNext() {
        var next = config
        next.ignoreOnlyNextEvent = true
        updateConfig(next)
        setNotice(t("Ignoring the next copy", "将忽略下一次复制"), kind: .success, duration: 2.5)
    }

    func enterPreview() {
        guard selectedID != nil else { return }
        viewMode = .preview
        onLayoutChange?()
    }

    func leavePreview() {
        guard viewMode == .preview else { return }
        viewMode = .history
        onLayoutChange?()
    }

    // MARK: Config & settings

    @discardableResult
    func updateConfig(_ newConfig: Config, noticeText: String? = nil, noticeKind: NoticeKind = .success) -> Bool {
        if let issue = applyConfig(newConfig, noticeText: noticeText, noticeKind: noticeKind) {
            setNotice(issue, kind: .warning, duration: 5)
            return false
        }
        return true
    }

    private func applyConfig(_ newConfig: Config, noticeText: String? = nil, noticeKind: NoticeKind = .success) -> String? {
        guard newConfig != config else { return nil }
        let changed = Set(ShortcutAction.allCases.filter { newConfig[keyPath: $0.keyPath] != config[keyPath: $0.keyPath] })
        if !changed.isEmpty {
            if let failure = hotkeys.apply(newConfig, requiring: changed) {
                switch failure {
                case .invalid:
                    return t("Use a supported key with ⌘, ⌃ or ⌥.", "请搭配 ⌘、⌃ 或 ⌥ 使用受支持的按键。")
                case .duplicate:
                    return t("This shortcut is already assigned in Pastey.", "Pastey 已将此快捷键用于其他操作。")
                case .unavailable:
                    return t("macOS or another app is already using this shortcut.", "macOS 或其他应用已占用此快捷键。")
                }
            }
            lastShortcutConfig = shortcutConfig(newConfig)
        }

        configRevision += 1
        let revision = configRevision
        pendingConfig = newConfig
        onLayoutChange?()
        onStatusChange?()
        engine.send("update_config", ["config": newConfig]) { [weak self] response in
            guard let self else { return }
            let latest = revision == self.configRevision
            if latest { self.pendingConfig = nil }
            if response.ok, let state = response.state {
                self.applyState(state)
                if latest, let noticeText {
                    self.setNotice(noticeText, kind: noticeKind, duration: 2.5)
                }
            } else if latest {
                self.syncShortcuts()
                self.onLayoutChange?()
                self.setNotice(response.error ?? self.t("Could not save settings", "保存设置失败"), kind: .warning)
            }
        }
        return nil
    }

    func setShortcut(_ action: ShortcutAction, to value: String) -> String? {
        var next = config
        if value == next[keyPath: action.keyPath], activeShortcut(action) == nil, !value.isEmpty {
            let failure = hotkeys.apply(next, requiring: [action])
            onStatusChange?()
            if failure == nil {
                objectWillChange.send()
                return nil
            }
            return t("This shortcut is unavailable. Try a different combination.", "此快捷键不可用，请尝试其他组合。")
        }
        next[keyPath: action.keyPath] = value
        return applyConfig(next)
    }

    func restoreShortcutDefaults() -> Bool {
        var next = config
        for action in ShortcutAction.allCases {
            next[keyPath: action.keyPath] = Config()[keyPath: action.keyPath]
        }
        return updateConfig(next)
    }

    func mutateConfig(_ transform: (inout Config) -> Void) {
        var next = config
        transform(&next)
        updateConfig(next)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        switch LoginItem.set(enabled) {
        case .success:
            mutateConfig { $0.launchAtLogin = enabled }
            setNotice(
                enabled ? t("Launch at login enabled", "已开启登录时启动") : t("Launch at login disabled", "已关闭登录时启动"),
                kind: .success,
                duration: 2.5
            )
        case .failure(let error):
            NSLog("Pastey: launch at login failed: %@", String(describing: error))
            setNotice(t("Login item failed", "登录启动设置失败"), kind: .warning, duration: 4)
        }
    }

    func saveConfigThenOpenFile() {
        engine.send("update_config", ["config": config]) { [weak self] response in
            guard let self else { return }
            if response.ok, let state = response.state { self.applyState(state) }
            SystemOpen.configFile(self.state.configPath)
        }
    }

    func openDataFolder() {
        SystemOpen.path(state.dataDir)
    }

    func openScreenRecordingSettings() {
        Permissions.openScreenRecordingSettings()
    }

    func resetDefaults() {
        var defaults = Config()
        defaults.launchAtLogin = config.launchAtLogin
        updateConfig(defaults, noticeText: t("Settings reset to defaults", "已恢复默认设置"))
    }

    func showAboutNotice() {
        setNotice("Pastey \(AppInfo.version) · Rust + SwiftUI", kind: .success, duration: 4)
    }

    // MARK: Notices

    func setNotice(_ text: String, kind: NoticeKind = .success, duration: TimeInterval = 3) {
        noticeWorkItem?.cancel()
        let newNotice = Notice(text: text, kind: kind, expires: Date().addingTimeInterval(duration))
        notice = newNotice
        onStatusChange?()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.notice == newNotice else { return }
            self.notice = nil
            self.onStatusChange?()
            self.onLayoutChange?()
        }
        noticeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    // MARK: Screenshots

    func requestScreenshot(_ mode: CaptureMode? = nil) {
        guard !captureInProgress else { return }
        guard Permissions.requestScreenRecording() else {
            Permissions.openScreenRecordingSettings()
            setNotice(t("Enable Screen Recording", "请开启屏幕录制权限"), kind: .warning, duration: 8)
            return
        }
        let mode = mode ?? config.screenshotMode
        let action = config.screenshotAction
        let pid = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != pid {
            screenshotPreviousApp = front
        }
        if panelVisible { onHidePanel?(true) }
        capturingScreenshot = true
        onStatusChange?()

        // Let WindowServer remove the history panel or status menu before capture.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
            guard let self else { return }
            let url = ScreenshotLauncher.makeTempURL()
            let launched = ScreenshotLauncher.launch(mode, to: url) { [weak self] process in
                DispatchQueue.main.async {
                    self?.didCaptureScreenshot(at: url, action: action, status: process.terminationStatus)
                }
            }
            if !launched {
                self.capturingScreenshot = false
                self.reactivateScreenshotPreviousApp()
                self.setNotice(self.t("Screenshot failed", "截图失败"), kind: .warning)
            }
        }
    }

    func didCaptureScreenshot(at url: URL, action: ScreenshotAction, status: Int32 = 0) {
        capturingScreenshot = false
        if status == 0, let data = try? Data(contentsOf: url), let image = EditorModel.loadCGImage(from: data) {
            if action == .edit, let onScreenshotCaptured {
                onScreenshotCaptured(url)
                onStatusChange?()
                return
            } else if action == .copy {
                saveScreenshot(cgImage: image, pngData: data, pin: false)
            }
        }
        try? FileManager.default.removeItem(at: url)
        reactivateScreenshotPreviousApp()
        onStatusChange?()
    }

    private func reactivateScreenshotPreviousApp() {
        if let app = screenshotPreviousApp {
            app.activate(options: [.activateAllWindows])
        }
        screenshotPreviousApp = nil
    }

    /// Called by the editor window after the user cancels or saves to disk.
    func screenshotEditorClosed(notice text: String?, kind: NoticeKind = .success) {
        capturingScreenshot = false
        if let text {
            setNotice(text, kind: kind, duration: 2.5)
        } else {
            onStatusChange?()
        }
        reactivateScreenshotPreviousApp()
    }

    /// Arms the engine so the image is stored as a screenshot, then copies it to
    /// the pasteboard (PNG + TIFF) so other apps can paste it immediately.
    func saveScreenshot(cgImage: CGImage, pngData: Data, pin: Bool) {
        capturingScreenshot = false
        savingScreenshot = true
        onStatusChange?()
        let item = NSPasteboardItem()
        item.setData(pngData, forType: .png)
        if let tiff = EditorModel.tiffData(from: cgImage) {
            item.setData(tiff, forType: .tiff)
        }
        engine.send("arm_screenshot") { [weak self] response in
            guard let self else { return }
            defer { self.savingScreenshot = false }
            let pasteboard = self.engine.pasteboard
            pasteboard.clearContents()
            guard pasteboard.writeObjects([item]) else {
                if response.ok { self.engine.send("cancel_screenshot") }
                self.setNotice(self.t("Could not copy screenshot", "无法复制截图"), kind: .warning)
                return
            }
            if response.ok, let state = response.state {
                self.pendingScreenshotNotice = pin ? self.t("Pinned to desktop", "已钉在桌面") : nil
                self.applyState(state, keepSelection: true)
            } else {
                self.setNotice(self.t("Screenshot copied. History unavailable.", "截图已复制，暂时无法写入历史。"), kind: .warning)
            }
        }
        reactivateScreenshotPreviousApp()
    }

    /// Pin an existing image from history on top of all windows.
    func pinImageToDesktop(item: EngineItem) {
        guard item.kind == "image" else { return }
        engine.send("get_image", ["id": item.id]) { [weak self] response in
            guard let self else { return }
            guard response.ok, let base64 = response.png, let data = Data(base64Encoded: base64),
                  let cgImage = EditorModel.loadCGImage(from: data)
            else {
                self.setNotice(self.t("Could not load image", "无法读取图片"), kind: .warning)
                return
            }
            self.onPinImage?(cgImage, self.lang)
            self.setNotice(self.t("Pinned to desktop", "已钉在桌面"), kind: .success, duration: 2.5)
        }
    }

    // MARK: Global hotkeys

    private func shortcutConfig(_ config: Config) -> [String] {
        ShortcutAction.allCases.map { config[keyPath: $0.keyPath] }
    }

    private func syncShortcuts() {
        let desired = shortcutConfig(config)
        guard desired != lastShortcutConfig else { return }
        hotkeys.apply(config)
        lastShortcutConfig = desired
    }

    // MARK: Keyboard handling (called from the panel's local event monitor)

    func handleKey(_ event: NSEvent) -> Bool {
        guard panelVisible else { return false }
        let code = event.keyCode
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let cmd = flags.contains(.command)
        let opt = flags.contains(.option)
        let shift = flags.contains(.shift)
        let ctrl = flags.contains(.control)

        if code == 1 && cmd && shift && !opt && !ctrl {
            requestScreenshot()
            return true
        }

        if viewMode == .preview {
            switch code {
            case 53:
                leavePreview()
                return true
            case 49 where ctrl:
                leavePreview()
                return true
            case 125:
                moveSelection(1); return true
            case 126:
                moveSelection(-1); return true
            case 36, 76:
                copySelected(opt: opt, shift: shift); return true
            case 35 where opt:
                togglePinSelected(); return true
            case 51 where opt:
                deleteSelected(); return true
            case 117 where opt:
                deleteSelected(); return true
            case 12 where cmd:
                onQuit?(); return true
            case 13 where cmd:
                onHidePanel?(true); return true
            default:
                return opt || ctrl || cmd
            }
        }

        switch code {
        case 53: // Esc
            if !query.isEmpty {
                setQuery("")
            } else {
                onHidePanel?(true)
            }
            return true
        case 125:
            moveSelection(1); return true
        case 126:
            moveSelection(-1); return true
        case 36, 76:
            copySelected(opt: opt, shift: shift); return true
        case 51: // Backspace / Delete
            if opt {
                deleteSelected(); return true
            }
            if cmd {
                clearHistory(includePinned: shift); return true
            }
            return false
        case 117: // Forward delete
            if opt { deleteSelected(); return true }
            return true
        case 35: // P
            if opt { togglePinSelected(); return true }
            return false
        case 43: // Comma
            if cmd { onOpenSettings?(); return true }
            return false
        case 49: // Space
            if ctrl { enterPreview(); return true }
            return false
        case 12: // Q
            if cmd { onQuit?(); return true }
            return false
        case 13: // W
            if cmd { onHidePanel?(true); return true }
            return false
        default:
            if opt && !cmd && !ctrl { return true }
            // When the search field is hidden ("during search" mode), start
            // typing directly into the query.
            if !showSearch && !cmd && !ctrl, let chars = event.characters, !chars.isEmpty {
                let printable = chars.unicodeScalars.contains { !CharacterSet.controlCharacters.contains($0) }
                if printable {
                    setQuery(query + chars)
                    return true
                }
            }
            return false
        }
    }

    // MARK: Image loading

    func loadImageIfNeeded(_ id: Int) {
        if imageCache[id] != nil || loadingImages.contains(id) { return }
        loadingImages.insert(id)
        engine.send("get_image", ["id": id]) { [weak self] response in
            guard let self else { return }
            self.loadingImages.remove(id)
            guard response.ok, let base64 = response.png, let data = Data(base64Encoded: base64),
                  let image = NSImage(data: data)
            else { return }
            self.imageCache[id] = image
        }
    }
}
