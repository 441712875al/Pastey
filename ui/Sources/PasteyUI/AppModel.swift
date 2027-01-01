import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

/// 前端状态与协调中心：与 Rust 引擎保持轻量同步，驱动面板、快捷键、截图与贴图交互。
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
    @Published var thumbnailCache: [Int: NSImage] = [:]
    @Published var fullImageCache: [Int: NSImage] = [:]
    @Published var capturingScreenshot: Bool = false

    private(set) var itemsByID: [Int: EngineItem] = [:]
    private var loadingThumbs: Set<Int> = []
    private var loadingFullImages: Set<Int> = []
    private let imageDecodeQueue = DispatchQueue(label: "dev.pastey.image.decode", qos: .userInitiated, attributes: .concurrent)
    private var noticeWorkItem: DispatchWorkItem?
    private var newestStampSeen: Int64 = 0
    private let hotkeys = HotKeyManager()
    private var lastShortcutConfig: [String]?
    var recordShortcut: ((Shortcut) -> Void)?
    @Published private var pendingConfig: Config?
    private var configRevision = 0
    private var queryRevision = 0
    private var pendingScreenshotNotice: String?
    private var screenshotPreviousApp: NSRunningApplication?
    private var savingScreenshot = false
    var isScreenshotEditorVisible: (() -> Bool)?

    // 由 AppDelegate / PanelController 绑定
    var onTogglePopup: (() -> Void)?
    /// 参数为是否恢复前序应用焦点，返回值为前序应用的进程 PID（用于极速自动粘贴探测）。
    var onHidePanel: ((Bool) -> pid_t?)?
    var onOpenSettings: (() -> Void)?
    var onLayoutChange: (() -> Void)?
    var onStatusChange: (() -> Void)?
    var onQuit: (() -> Void)?
    var onScreenshotCaptured: ((URL) -> Void)?
    var onPinImage: ((CGImage, UiLang) -> Void)?

    // MARK: - 派生状态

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

    /// 弹出面板当前精确高度（固定左上角动态伸缩）。
    var panelHeight: CGFloat {
        if viewMode == .preview { return 520 }
        let header = showSearch ? Metrics.headerHeight : 0
        let rows: CGFloat = state.visible.isEmpty
            ? 176
            : CGFloat(min(state.visible.count, Metrics.maxVisibleRows)) * Metrics.rowHeight + 8
        let footer = config.showFooter ? Metrics.footerHeight : 0
        return header + rows + footer
    }

    func item(_ id: Int) -> EngineItem? { itemsByID[id] }

    func thumbnail(_ id: Int) -> NSImage? { thumbnailCache[id] ?? fullImageCache[id] }

    func image(_ id: Int) -> NSImage? { fullImageCache[id] ?? thumbnailCache[id] }

    func hasFullImage(_ id: Int) -> Bool { fullImageCache[id] != nil }

    // MARK: - 生命周期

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
        if thumbnailCache.count > validIDs.count {
            thumbnailCache = thumbnailCache.filter { validIDs.contains($0.key) }
        }
        if !fullImageCache.isEmpty {
            fullImageCache = fullImageCache.filter { validIDs.contains($0.key) }
        }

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

    // MARK: - 历史面板交互

    func prepareForShow() {
        viewMode = .history
        let hadQuery = !query.isEmpty || !state.query.isEmpty
        query = ""
        selectedIndex = 0
        notice = nil
        noticeWorkItem?.cancel()
        panelVisible = true

        if hadQuery {
            queryRevision += 1
            let rev = queryRevision
            engine.send("set_query", ["query": "", "fast": true]) { [weak self] response in
                guard let self, rev == self.queryRevision, response.ok else { return }
                if let visible = response.visible {
                    self.state.query = ""
                    self.state.visible = visible
                    self.selectedIndex = 0
                    self.onLayoutChange?()
                } else if let state = response.state {
                    self.applyState(state, keepSelection: false)
                }
            }
        }

        // 异步触发一次轻量即时轮询，确保刚复制的内容在打开面板首帧立即可见，无变化时零状态传输。
        engine.send("poll_now") { [weak self] response in
            guard let self, response.ok, response.changed == true, let state = response.state else { return }
            self.applyState(state, fromEvent: true, keepSelection: false)
            if response.screenshotSaved == true {
                let message = self.pendingScreenshotNotice ?? self.t("Screenshot saved", "截图已保存")
                self.pendingScreenshotNotice = nil
                self.setNotice(message, kind: .success, duration: 3)
            }
        }

        onLayoutChange?()
        onStatusChange?()
    }

    func panelDidHide() {
        panelVisible = false
        viewMode = .history
        // 关闭面板时释放高清预览大图内存，仅保留轻量缩略图缓存。
        if !fullImageCache.isEmpty {
            fullImageCache.removeAll()
        }
        onStatusChange?()
    }

    func setQuery(_ newValue: String) {
        guard newValue != query else { return }
        query = newValue
        selectedIndex = 0
        queryRevision += 1
        let rev = queryRevision
        onLayoutChange?()
        engine.send("set_query", ["query": newValue, "fast": true]) { [weak self] response in
            guard let self, rev == self.queryRevision, response.ok else { return }
            if let visible = response.visible {
                self.state.query = response.query ?? newValue
                self.state.visible = visible
                self.selectedIndex = 0
                self.onLayoutChange?()
                self.onStatusChange?()
            } else if let state = response.state {
                self.applyState(state, keepSelection: false)
            }
        }
    }

    func moveSelection(_ delta: Int) {
        let count = state.visible.count
        guard count > 0 else { return }
        selectedIndex = (selectedIndex + delta + count) % count
    }

    func jumpToEdge(top: Bool) {
        let count = state.visible.count
        guard count > 0 else { return }
        selectedIndex = top ? 0 : count - 1
    }

    func select(id: Int) {
        if let idx = state.visible.firstIndex(of: id) {
            selectedIndex = idx
        }
    }

    func clickItem(_ id: Int) {
        let flags = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let cmd = flags.contains(.command)
        let shift = flags.contains(.shift)
        let opt = flags.contains(.option)
        select(id: id)
        // Shift（或兼容旧习惯 Option+Shift）纯文本粘贴；Command 反转自动粘贴行为。
        let plain = shift
        let paste = (cmd || opt) ? !config.pasteAutomatically : config.pasteAutomatically
        copyItem(id: id, paste: paste, plain: plain, close: true)
    }

    /// 按当前选中项执行复制/粘贴（保留旧签名兼容自测，同时支持新的纯文本与互补动作语义）。
    func copySelected(opt: Bool = false, shift: Bool = false, invertPaste: Bool = false) {
        guard let id = selectedID else { return }
        let plain = shift
        let paste: Bool
        if invertPaste {
            paste = !config.pasteAutomatically
        } else if opt && !shift {
            paste = true
        } else {
            paste = config.pasteAutomatically
        }
        copyItem(id: id, paste: paste, plain: plain, close: true)
    }

    /// `⌘1` ~ `⌘9` 快速选中并执行可见列表第 `index`（0-based）条记录。
    func triggerQuickIndex(_ index: Int, plain: Bool = false) {
        guard index >= 0 && index < state.visible.count else { return }
        selectedIndex = index
        let id = state.visible[index]
        copyItem(id: id, paste: config.pasteAutomatically, plain: plain, close: true)
    }

    func copyItem(id: Int, paste: Bool, plain: Bool, close: Bool) {
        engine.send("copy", ["id": id, "plain": plain]) { [weak self] response in
            guard let self else { return }
            guard response.ok else {
                self.setNotice(response.error ?? self.t("Copy failed", "复制失败"), kind: .warning)
                return
            }
            if let state = response.state { self.applyState(state, keepSelection: true) }
            guard close else {
                self.setNotice(
                    plain ? self.t("Copied as plain text", "已复制纯文本") : self.t("Copied", "已复制"),
                    kind: .success,
                    duration: 1.8
                )
                return
            }
            self.viewMode = .history
            let targetPID = self.onHidePanel?(true)
            if paste {
                guard Permissions.accessibilityTrusted else {
                    self.setNotice(
                        self.t("Accessibility needed to paste", "请授权辅助功能以自动粘贴"),
                        kind: .warning,
                        duration: 5
                    )
                    return
                }
                PasteHelper.pasteWhenReady(targetPID: targetPID)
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
                duration: 2.0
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
            self.setNotice(self.t("Deleted", "已删除"), kind: .success, duration: 2.0)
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
        guard let id = selectedID else { return }
        viewMode = .preview
        if item(id)?.kind == "image" {
            loadFullImageIfNeeded(id)
        }
        onLayoutChange?()
    }

    func leavePreview() {
        guard viewMode == .preview else { return }
        viewMode = .history
        onLayoutChange?()
    }

    func togglePreview() {
        if viewMode == .preview {
            leavePreview()
        } else {
            enterPreview()
        }
    }

    // MARK: - 配置与偏好设置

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
        setNotice("Pastey \(AppInfo.version) · macOS Clipboard Manager", kind: .success, duration: 4)
    }

    // MARK: - 提示通知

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

    // MARK: - 截图与贴图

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
        if panelVisible { _ = onHidePanel?(true) }
        capturingScreenshot = true
        onStatusChange?()

        // 留出极短时间让 WindowServer 移除浮动面板或菜单遮挡后再执行屏幕采集。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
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

    func screenshotEditorClosed(notice text: String?, kind: NoticeKind = .success) {
        capturingScreenshot = false
        if let text {
            setNotice(text, kind: kind, duration: 2.5)
        } else {
            onStatusChange?()
        }
        reactivateScreenshotPreviousApp()
    }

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

    // MARK: - 全局快捷键同步

    private func shortcutConfig(_ config: Config) -> [String] {
        ShortcutAction.allCases.map { config[keyPath: $0.keyPath] }
    }

    private func syncShortcuts() {
        let desired = shortcutConfig(config)
        guard desired != lastShortcutConfig else { return }
        hotkeys.apply(config)
        lastShortcutConfig = desired
    }

    // MARK: - 面板内键盘事件处理（精简核心快捷键，完全遵循 macOS 原生直觉）

    private static let numberKeyCodes: [UInt16: Int] = [
        UInt16(kVK_ANSI_1): 0,
        UInt16(kVK_ANSI_2): 1,
        UInt16(kVK_ANSI_3): 2,
        UInt16(kVK_ANSI_4): 3,
        UInt16(kVK_ANSI_5): 4,
        UInt16(kVK_ANSI_6): 5,
        UInt16(kVK_ANSI_7): 6,
        UInt16(kVK_ANSI_8): 7,
        UInt16(kVK_ANSI_9): 8,
    ]

    func handleKey(_ event: NSEvent) -> Bool {
        guard panelVisible else { return false }
        let code = event.keyCode
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let cmd = flags.contains(.command)
        let opt = flags.contains(.option)
        let shift = flags.contains(.shift)
        let ctrl = flags.contains(.control)

        // ⌘1 ~ ⌘9 快速粘贴/复制对应序号条目（配合 ⇧⌘1 ~ ⇧⌘9 为纯文本）
        if cmd && !opt && !ctrl, let quickIdx = Self.numberKeyCodes[code] {
            triggerQuickIndex(quickIdx, plain: shift)
            return true
        }

        // ⌘, 打开偏好设置；⌘W 关闭面板
        if cmd && !opt && !ctrl && !shift {
            if code == UInt16(kVK_ANSI_Comma) {
                onOpenSettings?()
                return true
            }
            if code == UInt16(kVK_ANSI_W) {
                _ = onHidePanel?(true)
                return true
            }
            // ⌘Y 快速查看预览（macOS Finder Quick Look 标准快捷键）
            if code == UInt16(kVK_ANSI_Y) {
                togglePreview()
                return true
            }
            // ⌘P 固定 / 取消固定当前条目
            if code == UInt16(kVK_ANSI_P) {
                togglePinSelected()
                return true
            }
            // ⌘⌫ / ⌘⌦ 删除当前选中的单条记录（不再危险清空整个历史库）
            if code == UInt16(kVK_Delete) || code == UInt16(kVK_ForwardDelete) {
                deleteSelected()
                return true
            }
        }

        // ⌃N / ⌃P 原生 macOS 风格上下移动选择
        if ctrl && !cmd && !opt && !shift {
            if code == UInt16(kVK_ANSI_N) {
                moveSelection(1)
                if viewMode == .preview, let id = selectedID, item(id)?.kind == "image" {
                    loadFullImageIfNeeded(id)
                }
                return true
            }
            if code == UInt16(kVK_ANSI_P) {
                moveSelection(-1)
                if viewMode == .preview, let id = selectedID, item(id)?.kind == "image" {
                    loadFullImageIfNeeded(id)
                }
                return true
            }
        }

        if viewMode == .preview {
            switch Int(code) {
            case kVK_Escape, kVK_Space:
                leavePreview()
                return true
            case kVK_DownArrow:
                if cmd { jumpToEdge(top: false) } else { moveSelection(1) }
                if let id = selectedID, item(id)?.kind == "image" { loadFullImageIfNeeded(id) }
                return true
            case kVK_UpArrow:
                if cmd { jumpToEdge(top: true) } else { moveSelection(-1) }
                if let id = selectedID, item(id)?.kind == "image" { loadFullImageIfNeeded(id) }
                return true
            case kVK_Return, kVK_ANSI_KeypadEnter:
                copySelected(opt: opt, shift: shift, invertPaste: cmd)
                return true
            default:
                return false
            }
        }

        switch Int(code) {
        case kVK_Escape:
            if !query.isEmpty {
                setQuery("")
            } else {
                _ = onHidePanel?(true)
            }
            return true
        case kVK_DownArrow:
            if cmd { jumpToEdge(top: false) } else { moveSelection(1) }
            return true
        case kVK_UpArrow:
            if cmd { jumpToEdge(top: true) } else { moveSelection(-1) }
            return true
        case kVK_Return, kVK_ANSI_KeypadEnter:
            copySelected(opt: opt, shift: shift, invertPaste: cmd)
            return true
        default:
            // 搜索框隐藏模式（仅搜索时显示）下直接输入可见字符即唤起搜索；绝不拦截搜索框自身的 Option 文本编辑快捷键。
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

    // MARK: - 图像异步解码（缩略图与原图分离）

    /// 列表视图按需加载 `128px` 轻量缩略图并在后台解码，大幅减少 IPC 负载与滚动内存开销。
    func loadThumbnailIfNeeded(_ id: Int) {
        if thumbnailCache[id] != nil || fullImageCache[id] != nil || loadingThumbs.contains(id) { return }
        loadingThumbs.insert(id)
        engine.send("get_image", ["id": id, "max_px": 128]) { [weak self] response in
            guard let self else { return }
            self.loadingThumbs.remove(id)
            guard response.ok, let base64 = response.png else { return }
            self.imageDecodeQueue.async { [weak self] in
                guard let data = Data(base64Encoded: base64), let image = NSImage(data: data) else { return }
                DispatchQueue.main.async {
                    self?.thumbnailCache[id] = image
                }
            }
        }
    }

    /// 预览视图按需加载完整分辨率原图。
    func loadFullImageIfNeeded(_ id: Int) {
        if fullImageCache[id] != nil || loadingFullImages.contains(id) { return }
        loadingFullImages.insert(id)
        engine.send("get_image", ["id": id]) { [weak self] response in
            guard let self else { return }
            self.loadingFullImages.remove(id)
            guard response.ok, let base64 = response.png else { return }
            self.imageDecodeQueue.async { [weak self] in
                guard let data = Data(base64Encoded: base64), let image = NSImage(data: data) else { return }
                DispatchQueue.main.async {
                    self?.fullImageCache[id] = image
                    if self?.thumbnailCache[id] == nil {
                        self?.thumbnailCache[id] = image
                    }
                }
            }
        }
    }
}
