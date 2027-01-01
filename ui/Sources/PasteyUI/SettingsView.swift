import AppKit
import SwiftUI

enum SettingsCatalog {
    struct TabInfo {
        let id: String
        let icon: String
        let en: String
        let zh: String
    }

    static let tabs: [TabInfo] = [
        TabInfo(id: "general", icon: "gearshape", en: "General", zh: "通用"),
        TabInfo(id: "shortcuts", icon: "keyboard", en: "Shortcuts", zh: "快捷键"),
        TabInfo(id: "appearance", icon: "paintbrush", en: "Appearance", zh: "外观"),
        TabInfo(id: "storage", icon: "internaldrive", en: "Storage", zh: "存储"),
        TabInfo(id: "ignore", icon: "eye.slash", en: "Ignore", zh: "忽略"),
        TabInfo(id: "advanced", icon: "slider.horizontal.3", en: "Advanced", zh: "高级"),
    ]

    static func tab(for id: String) -> TabInfo {
        tabs.first { $0.id == id } ?? tabs[0]
    }
}

extension SearchMode {
    func label(_ lang: UiLang) -> String {
        switch self {
        case .fuzzy: return tr(lang, "Fuzzy", "模糊匹配")
        case .exact: return tr(lang, "Exact", "精确子串")
        case .regex: return tr(lang, "Regular Expression", "正则表达式")
        }
    }
}

extension SortBy {
    func label(_ lang: UiLang) -> String {
        switch self {
        case .lastCopied: return tr(lang, "Last Copied", "最近复制")
        case .firstCopied: return tr(lang, "First Copied", "首次复制")
        case .copies: return tr(lang, "Number of Copies", "复制次数")
        case .title: return tr(lang, "Alphabetical", "按标题字母")
        }
    }
}

extension PopupAt {
    func label(_ lang: UiLang) -> String {
        switch self {
        case .cursor: return tr(lang, "Mouse Cursor", "鼠标光标处")
        case .screenCenter: return tr(lang, "Screen Center", "屏幕中央")
        case .menuIcon: return tr(lang, "Menu Bar Icon", "菜单栏图标下")
        case .lastPosition: return tr(lang, "Last Position", "上次弹出位置")
        }
    }
}

extension PinTo {
    func label(_ lang: UiLang) -> String {
        self == .top ? tr(lang, "Top", "列表顶部") : tr(lang, "Bottom", "列表底部")
    }
}

extension SearchVisibility {
    func label(_ lang: UiLang) -> String {
        self == .always ? tr(lang, "Always Visible", "始终显示") : tr(lang, "When Typing", "输入搜索时显示")
    }
}

extension Language {
    func label(_ lang: UiLang) -> String {
        switch self {
        case .auto: return tr(lang, "System Default", "跟随系统")
        case .en: return "English"
        case .zh: return "简体中文"
        }
    }
}

/// 原生 macOS 偏好设置表单：配合 `NSWindow` 的 `.preference` 工具栏，使用系统标准 `Form(.grouped)` 呈现。
struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var activeRecording: ShortcutAction?
    static let size = NSSize(width: 540, height: 470)

    var body: some View {
        Form {
            switch model.settingsTab {
            case "shortcuts": shortcutsTab
            case "appearance": appearanceTab
            case "storage": storageTab
            case "ignore": ignoreTab
            case "advanced": advancedTab
            default: generalTab
            }
        }
        .formStyle(.grouped)
        .frame(width: Self.size.width, height: Self.size.height)
        .overlay(alignment: .bottom) {
            if let notice = model.notice {
                HStack(spacing: 6) {
                    Image(systemName: notice.kind == .warning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(notice.kind == .warning ? Color.orange : Color.accentColor)
                    Text(notice.text)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
                .shadow(color: Color.black.opacity(0.10), radius: 6, y: 2)
                .padding(.bottom, 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.16), value: model.notice)
        .onChange(of: model.settingsTab) { _, _ in
            activeRecording = nil
        }
    }

    // MARK: - 双向绑定辅助

    private func toggle(_ keyPath: WritableKeyPath<Config, Bool>) -> Binding<Bool> {
        Binding(
            get: { model.config[keyPath: keyPath] },
            set: { value in model.mutateConfig { $0[keyPath: keyPath] = value } }
        )
    }

    private func picker<T: Hashable>(_ keyPath: WritableKeyPath<Config, T>) -> Binding<T> {
        Binding(
            get: { model.config[keyPath: keyPath] },
            set: { value in model.mutateConfig { $0[keyPath: keyPath] = value } }
        )
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { model.config.launchAtLogin },
            set: { model.setLaunchAtLogin($0) }
        )
    }

    private var pauseBinding: Binding<Bool> {
        Binding(
            get: { model.config.ignoreEvents },
            set: { _ in model.togglePause() }
        )
    }

    @ViewBuilder
    private func itemLabel(_ title: String, _ subtitle: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 通用

    @ViewBuilder private var generalTab: some View {
        Section(model.t("Startup & Behavior", "启动与行为")) {
            Toggle(isOn: launchAtLoginBinding) {
                itemLabel(
                    model.t("Launch at login", "登录时自动启动"),
                    model.t("Start Pastey automatically in the menu bar.", "登录 macOS 时自动在菜单栏运行 Pastey。")
                )
            }

            Toggle(isOn: toggle(\.pasteAutomatically)) {
                itemLabel(
                    model.t("Paste automatically", "选中后自动粘贴"),
                    model.t("Paste directly into the active app. Requires Accessibility access.", "确认条目后直接粘贴至当前应用（需辅助功能权限）。")
                )
            }

            Picker(selection: picker(\.searchMode)) {
                ForEach(SearchMode.allCases, id: \.self) { mode in
                    Text(mode.label(model.lang)).tag(mode)
                }
            } label: {
                itemLabel(model.t("Search mode", "默认搜索模式"))
            }

            Toggle(isOn: pauseBinding) {
                itemLabel(
                    model.t("Pause clipboard monitoring", "暂停剪贴板监控"),
                    model.t("Temporarily stop recording new copies (or ⌥-click menu bar icon).", "恢复前忽略新的复制内容（也可按住 ⌥ 点击菜单栏图标）。")
                )
            }

            Toggle(isOn: toggle(\.playSound)) {
                itemLabel(model.t("Play sound on new copy", "捕获新内容时播放提示音"))
            }
        }

        Section(model.t("Language", "界面语言")) {
            Picker(model.t("Language", "显示语言"), selection: picker(\.language)) {
                ForEach(Language.allCases, id: \.self) { lang in
                    Text(lang.label(model.lang)).tag(lang)
                }
            }
        }
    }

    // MARK: - 快捷键

    @ViewBuilder private var shortcutsTab: some View {
        Section {
            LabeledContent {
                InlineShortcutRecorder(action: .history, activeRecording: $activeRecording)
            } label: {
                itemLabel(
                    ShortcutAction.history.title(model.lang),
                    model.t("Click to record, press Esc to cancel.", "点击右侧框直接按键录制，按 Esc 取消。")
                )
            }

            LabeledContent {
                InlineShortcutRecorder(action: .screenshot, activeRecording: $activeRecording)
            } label: {
                itemLabel(ShortcutAction.screenshot.title(model.lang))
            }

            LabeledContent(model.t("Default global shortcuts", "恢复默认全局快捷键")) {
                Button(model.t("Restore Defaults", "恢复默认")) {
                    activeRecording = nil
                    _ = model.restoreShortcutDefaults()
                }
                .controlSize(.small)
            }
        } header: {
            Text(model.t("Global Shortcuts", "全局快捷键"))
        }

        Section(model.t("Panel Keyboard Shortcuts", "面板核心快捷键")) {
            shortcutReferenceRow(
                keys: ["⌘1", "…", "⌘9"],
                title: model.t("Quick paste / copy item 1–9", "快速粘贴 / 复制第 1–9 条记录")
            )
            shortcutReferenceRow(
                keys: ["⏎"],
                title: model.config.pasteAutomatically
                    ? model.t("Paste selected item", "粘贴所选条目")
                    : model.t("Copy selected item", "复制所选条目")
            )
            shortcutReferenceRow(
                keys: ["⇧⏎"],
                title: model.t("Paste / copy as plain text", "纯文本粘贴 / 复制（清除格式）")
            )
            shortcutReferenceRow(
                keys: ["⌘⏎"],
                title: model.config.pasteAutomatically
                    ? model.t("Copy without pasting", "仅复制不自动粘贴")
                    : model.t("Copy and paste immediately", "复制并立即粘贴")
            )
            shortcutReferenceRow(
                keys: ["⌘Y"],
                title: model.t("Quick Look preview (Space to close)", "快速查看预览（预览中按空格返回）")
            )
            shortcutReferenceRow(
                keys: ["⌘P"],
                title: model.t("Pin or unpin selected item", "固定 / 取消固定所选条目")
            )
            shortcutReferenceRow(
                keys: ["⌘⌫"],
                title: model.t("Delete selected item", "删除所选单条记录")
            )
        }

        Section(model.t("Screenshot Options", "截图偏好")) {
            Picker(model.t("Quick capture area", "快捷截图范围"), selection: picker(\.screenshotMode)) {
                ForEach(CaptureMode.allCases, id: \.self) { mode in
                    Text(mode.label(model.lang)).tag(mode)
                }
            }
            Picker(model.t("After capture", "截图完成后"), selection: picker(\.screenshotAction)) {
                Text(model.t("Annotate in Editor", "打开标注编辑器")).tag(ScreenshotAction.edit)
                Text(model.t("Copy Immediately", "直接复制到剪贴板")).tag(ScreenshotAction.copy)
            }
        }
    }

    private func shortcutReferenceRow(keys: [String], title: String) -> some View {
        LabeledContent {
            HStack(spacing: 4) {
                ForEach(keys, id: \.self) { token in
                    if token == "…" {
                        Text("…")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    } else {
                        KeyCap(text: token, prominent: true)
                    }
                }
            }
        } label: {
            Text(title)
                .foregroundStyle(.primary)
        }
    }

    // MARK: - 外观

    @ViewBuilder private var appearanceTab: some View {
        Section(model.t("Theme & Window", "主题与窗口")) {
            Picker(model.t("Appearance", "外观模式"), selection: picker(\.appearance)) {
                Text(model.t("System", "跟随系统")).tag(Appearance.system)
                Text(model.t("Light", "浅色")).tag(Appearance.light)
                Text(model.t("Dark", "深色")).tag(Appearance.dark)
            }
            .pickerStyle(.segmented)

            Picker(model.t("Panel material", "面板材质"), selection: picker(\.windowMaterial)) {
                Text(model.t("Vibrancy", "系统毛玻璃")).tag(WindowMaterial.glass)
                Text(model.t("Opaque", "不透明")).tag(WindowMaterial.solid)
            }
            .pickerStyle(.segmented)

            Picker(model.t("Popup position", "面板弹出位置"), selection: picker(\.popupAt)) {
                ForEach(PopupAt.allCases, id: \.self) { pos in
                    Text(pos.label(model.lang)).tag(pos)
                }
            }

            Picker(model.t("Pinned items position", "固定条目位置"), selection: picker(\.pinTo)) {
                ForEach(PinTo.allCases, id: \.self) { pin in
                    Text(pin.label(model.lang)).tag(pin)
                }
            }
            .pickerStyle(.segmented)
        }

        Section(model.t("Menu Bar", "菜单栏")) {
            Picker(model.t("Menu bar icon", "菜单栏图标"), selection: picker(\.menuIcon)) {
                Label("Pastey", systemImage: MenuIcon.pastey.symbol).tag(MenuIcon.pastey)
                Label(model.t("Clipboard", "剪贴板"), systemImage: MenuIcon.clipboard.symbol).tag(MenuIcon.clipboard)
                Label(model.t("Viewfinder", "取景框"), systemImage: MenuIcon.camera.symbol).tag(MenuIcon.camera)
            }
            Toggle(model.t("Show recent copy next to icon", "在菜单栏图标旁显示最近复制内容"), isOn: toggle(\.showRecentCopyInMenuBar))
        }

        Section(model.t("List Details", "列表细节")) {
            Picker(model.t("Search field", "顶部搜索框"), selection: picker(\.searchVisibility)) {
                ForEach(SearchVisibility.allCases, id: \.self) { vis in
                    Text(vis.label(model.lang)).tag(vis)
                }
            }
            Toggle(model.t("Show app icons in rows", "显示来源应用图标"), isOn: toggle(\.showApplicationIcons))
            Toggle(model.t("Show hex color swatches", "显示十六进制颜色色块"), isOn: toggle(\.showHexColorSwatch))
            Toggle(
                isOn: toggle(\.showSpecialSymbols)
            ) {
                itemLabel(
                    model.t("Show whitespace symbols", "显示换行与空白符号"),
                    model.t("Reveal ⏎, ⇥ and leading/trailing spaces.", "在单行预览中标记换行、制表符与首尾空格。")
                )
            }
            Toggle(model.t("Show shortcut hints footer", "显示底部快捷键提示栏"), isOn: toggle(\.showFooter))
            Toggle(model.t("Show Pastey label in search bar", "在搜索框前显示应用名"), isOn: toggle(\.showTitleBeforeSearchField))

            LabeledContent(model.t("Image thumbnail size", "图片缩略图尺寸")) {
                HStack(spacing: 8) {
                    Text("\(Int(model.config.imageHeight.rounded())) pt")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Stepper(
                        "",
                        value: Binding(
                            get: { model.config.imageHeight },
                            set: { value in model.mutateConfig { $0.imageHeight = min(max(value, 24), 44) } }
                        ),
                        in: 24...44,
                        step: 4
                    )
                    .labelsHidden()
                }
            }
        }
    }

    // MARK: - 存储

    @ViewBuilder private var storageTab: some View {
        let totalBytes = model.state.items.reduce(0) { $0 + $1.sizeBytes }

        Section(model.t("History Retention", "历史记录保留")) {
            LabeledContent {
                HStack(spacing: 8) {
                    Text(model.config.maxHistoryItems == 0 ? model.t("Unlimited", "无限制") : "\(model.config.maxHistoryItems)")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Stepper(
                        "",
                        value: Binding(
                            get: { model.config.maxHistoryItems },
                            set: { value in model.mutateConfig { $0.maxHistoryItems = min(max(value, 0), 2000) } }
                        ),
                        in: 0...2000,
                        step: 25
                    )
                    .labelsHidden()
                }
            } label: {
                itemLabel(
                    model.t("Maximum history items", "最大历史条数"),
                    model.t("Pinned items are never trimmed automatically (0 = unlimited).", "超出上限时自动淘汰旧条目，固定项不受影响（0 为不限）。")
                )
            }

            Picker(model.t("Sort order", "列表排序方式"), selection: picker(\.sortBy)) {
                ForEach(SortBy.allCases, id: \.self) { sort in
                    Text(sort.label(model.lang)).tag(sort)
                }
            }

            LabeledContent(model.t("Current usage", "当前存储占用")) {
                Text("\(model.state.items.count) \(model.t("items", "条")) · \(humanSize(totalBytes))")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }

        Section(model.t("Captured Content Types", "记录内容类型")) {
            Toggle(model.t("Text, RTF and HTML", "文本与富文本（RTF / HTML）"), isOn: toggle(\.saveText))
            Toggle(model.t("Images and screenshots", "图片与截图"), isOn: toggle(\.saveImages))
            Toggle(model.t("Files copied in Finder", "Finder 中复制的文件"), isOn: toggle(\.saveFiles))
        }

        Section(model.t("Cleanup", "清理与退出行为")) {
            Toggle(model.t("Clear unpinned items on quit", "退出应用时清除未固定记录"), isOn: toggle(\.clearHistoryOnQuit))
            Toggle(model.t("Also clear system clipboard when clearing all", "清空全部记录时同步清空系统剪贴板"), isOn: toggle(\.clearSystemClipboard))

            LabeledContent(model.t("Clear history now", "立即清理历史")) {
                HStack(spacing: 8) {
                    Button(model.t("Clear Unpinned", "清除未固定项")) {
                        model.clearHistory(includePinned: false)
                    }
                    .controlSize(.small)

                    Button(model.t("Clear All", "全部清空"), role: .destructive) {
                        model.clearHistory(includePinned: true)
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - 忽略规则

    @ViewBuilder private var ignoreTab: some View {
        Section(model.t("Privacy & Filtering", "隐私与过滤控制")) {
            Toggle(isOn: pauseBinding) {
                itemLabel(model.t("Pause monitoring", "暂停剪贴板监控"))
            }

            LabeledContent {
                Button(model.t("Ignore Next Copy", "忽略下一次")) {
                    model.ignoreNext()
                }
                .controlSize(.small)
            } label: {
                itemLabel(
                    model.t("One-time ignore", "单次忽略"),
                    model.t("Skip recording the very next clipboard change.", "跳过紧接着发生的下一次复制操作。")
                )
            }

            Toggle(isOn: toggle(\.ignoreAllAppsExceptListed)) {
                itemLabel(
                    model.t("Allowlist mode", "白名单模式"),
                    model.t("Only record copies from bundle IDs listed in ignored_apps.", "仅记录 ignored_apps 列表内的应用，忽略其他所有应用。")
                )
            }
        }

        Section(model.t("Active Filter Rules", "当前生效规则")) {
            LabeledContent(model.t("Ignored pasteboard types", "忽略的剪贴板类型")) {
                Text("\(model.config.ignoredPasteboardTypes.count)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            LabeledContent(model.t("Listed application bundle IDs", "配置的应用 Bundle ID 数")) {
                Text("\(model.config.ignoredApps.count)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            LabeledContent(model.t("Ignored regular expressions", "忽略的正则表达式数")) {
                Text("\(model.config.ignoredRegexps.count)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            LabeledContent {
                Button(model.t("Edit config.json…", "编辑 config.json…")) {
                    model.saveConfigThenOpenFile()
                }
                .controlSize(.small)
            } label: {
                itemLabel(
                    model.t("Custom filter rules", "自定义过滤列表"),
                    model.t("Password manager & transient markers are ignored by default.", "默认已自动过滤密码管理器与系统隐私标记。")
                )
            }
        }
    }

    // MARK: - 高级

    @ViewBuilder private var advancedTab: some View {
        Section(model.t("Permissions", "系统权限")) {
            LabeledContent {
                HStack(spacing: 8) {
                    Text(Permissions.accessibilityTrusted ? model.t("Granted", "已授权") : model.t("Not Granted", "未授权"))
                        .font(.caption)
                        .foregroundStyle(Permissions.accessibilityTrusted ? Color.green : Color.secondary)
                    if !Permissions.accessibilityTrusted {
                        Button(model.t("Open Settings…", "去授权…")) {
                            Permissions.openAccessibilitySettings()
                        }
                        .controlSize(.small)
                    }
                }
            } label: {
                itemLabel(
                    model.t("Accessibility", "辅助功能权限"),
                    model.t("Needed to paste directly into other apps.", "用于向目标窗口自动发送粘贴指令。")
                )
            }

            LabeledContent {
                HStack(spacing: 8) {
                    Text(Permissions.screenRecordingTrusted ? model.t("Granted", "已授权") : model.t("Not Granted", "未授权"))
                        .font(.caption)
                        .foregroundStyle(Permissions.screenRecordingTrusted ? Color.green : Color.secondary)
                    Button(model.t("Open Settings…", "系统设置…")) {
                        model.openScreenRecordingSettings()
                    }
                    .controlSize(.small)
                }
            } label: {
                itemLabel(
                    model.t("Screen Recording", "屏幕录制权限"),
                    model.t("Needed for capturing screenshots.", "用于快捷截图功能。")
                )
            }
        }

        Section(model.t("Files & Storage Paths", "配置文件与数据目录")) {
            LabeledContent {
                Button(model.t("Open", "打开")) {
                    model.saveConfigThenOpenFile()
                }
                .controlSize(.small)
            } label: {
                itemLabel(model.t("Configuration file", "配置文件"), model.state.configPath)
            }

            LabeledContent {
                Button(model.t("Show in Finder", "在 Finder 中打开")) {
                    model.openDataFolder()
                }
                .controlSize(.small)
            } label: {
                itemLabel(model.t("Data directory", "数据存储目录"), model.state.dataDir)
            }
        }

        Section(model.t("Reset & About", "重置与关于")) {
            LabeledContent {
                Button(model.t("Reset All Settings", "恢复默认设置"), role: .destructive) {
                    model.resetDefaults()
                }
                .controlSize(.small)
            } label: {
                itemLabel(
                    model.t("Restore factory defaults", "重置所有偏好选项"),
                    model.t("Keeps history items and launch-at-login state intact.", "保留剪贴板历史数据与开机自启状态。")
                )
            }

            LabeledContent("Pastey") {
                Text("v\(AppInfo.version) · Rust + SwiftUI")
                    .foregroundStyle(.secondary)
            }
        }
    }
}
