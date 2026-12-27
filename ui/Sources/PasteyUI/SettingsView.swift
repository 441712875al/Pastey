import AppKit
import SwiftUI

extension SearchMode {
    func label(_ lang: UiLang) -> String {
        switch self {
        case .fuzzy: return tr(lang, "Fuzzy", "模糊")
        case .exact: return tr(lang, "Exact", "精确")
        case .regex: return tr(lang, "Regular expression", "正则表达式")
        }
    }
}

extension SortBy {
    func label(_ lang: UiLang) -> String {
        switch self {
        case .lastCopied: return tr(lang, "Last copied", "最近复制")
        case .firstCopied: return tr(lang, "First copied", "首次复制")
        case .copies: return tr(lang, "Copies", "复制次数")
        case .title: return tr(lang, "Title", "标题")
        }
    }
}

extension PopupAt {
    func label(_ lang: UiLang) -> String {
        switch self {
        case .cursor: return tr(lang, "Cursor", "光标处")
        case .screenCenter: return tr(lang, "Screen center", "屏幕中央")
        case .menuIcon: return tr(lang, "Menu icon", "菜单栏图标")
        case .lastPosition: return tr(lang, "Last position", "上次位置")
        }
    }
}

extension PinTo {
    func label(_ lang: UiLang) -> String {
        self == .top ? tr(lang, "Top", "顶部") : tr(lang, "Bottom", "底部")
    }
}

extension SearchVisibility {
    func label(_ lang: UiLang) -> String {
        self == .always ? tr(lang, "Always", "始终显示") : tr(lang, "During search", "搜索时显示")
    }
}

extension Language {
    func label(_ lang: UiLang) -> String {
        switch self {
        case .auto: return tr(lang, "System", "跟随系统")
        case .en: return "English"
        case .zh: return "中文"
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var recording: ShortcutAction?
    static let size = NSSize(width: 800, height: 610)

    private let tabs: [(id: String, icon: String, en: String, zh: String)] = [
        ("general", "gearshape", "General", "通用"),
        ("shortcuts", "keyboard", "Shortcuts", "快捷键"),
        ("appearance", "circle.lefthalf.filled", "Appearance", "外观"),
        ("storage", "internaldrive", "Storage", "存储"),
        ("ignore", "eye.slash", "Ignore", "忽略"),
        ("advanced", "slider.horizontal.3", "Advanced", "高级"),
    ]

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 188)
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(width: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    content
                }
                .padding(.horizontal, 26)
                .padding(.top, 42)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(WindowSurface(material: model.config.windowMaterial, role: .settings))
        .sheet(item: $recording) { action in
            ShortcutRecorder(action: action)
                .environmentObject(model)
        }
        .overlay(alignment: .bottom) {
            if let notice = model.notice {
                HStack(spacing: 7) {
                    Image(systemName: notice.kind == .warning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(notice.text)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(notice.kind == .warning ? Color.orange : Color.accentColor)
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
                .shadow(color: Color.black.opacity(0.12), radius: 8, y: 3)
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.notice)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        ZStack {
            Color.primary.opacity(0.035)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    PasteyLogo(size: 37)
                    Text("Pastey")
                        .font(.system(size: 17, weight: .semibold))
                }
                .padding(.horizontal, 16)
                .padding(.top, 40)
                .padding(.bottom, 20)

                VStack(spacing: 3) {
                    ForEach(tabs, id: \.id) { tab in
                        SidebarTab(
                            icon: tab.icon,
                            title: model.t(tab.en, tab.zh),
                            selected: model.settingsTab == tab.id
                        ) {
                            model.settingsTab = tab.id
                        }
                    }
                }
                .padding(.horizontal, 10)

                Spacer(minLength: 10)

            }
        }
    }

    // MARK: Header / content switch

    private var header: some View {
        let tab = tabs.first { $0.id == model.settingsTab } ?? tabs[0]
        return Text(model.t(tab.en, tab.zh))
            .font(.system(size: 27, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var content: some View {
        switch model.settingsTab {
        case "shortcuts": shortcutsTab
        case "appearance": appearanceTab
        case "storage": storageTab
        case "ignore": ignoreTab
        case "advanced": advancedTab
        default: generalTab
        }
    }

    // MARK: Bindings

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

    // MARK: Tabs

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard(title: model.t("Behaviour", "启动与行为")) {
                SettingRow(icon: "magnifyingglass", title: model.t("Search mode", "搜索模式")) {
                    Picker("", selection: picker(\.searchMode)) {
                        ForEach(SearchMode.allCases, id: \.self) { mode in
                            Text(mode.label(model.lang)).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 150)
                }
                CardDivider()
                SettingRow(
                    icon: "arrow.down.doc",
                    title: model.t("Paste automatically", "自动粘贴"),
                    subtitle: model.t(
                        "After selecting an item, paste it into the previous app. Requires Accessibility permission.",
                        "选中条目后自动粘贴到之前的应用，需要辅助功能权限。"
                    )
                ) {
                    Toggle("", isOn: toggle(\.pasteAutomatically)).labelsHidden().toggleStyle(.switch).tint(.accentColor)
                }
                CardDivider()
                SettingRow(
                    icon: "power",
                    title: model.t("Launch at login", "登录时启动"),
                    subtitle: model.t("Start Pastey automatically when you log in.", "登录 macOS 时自动启动 Pastey。")
                ) {
                    Toggle("", isOn: launchAtLoginBinding).labelsHidden().toggleStyle(.switch).tint(.accentColor)
                }
                CardDivider()
                SettingRow(
                    icon: "pause.circle",
                    title: model.t("Pause monitoring", "暂停监控"),
                    subtitle: model.t("Ignore new copies until you resume.", "恢复前忽略新的复制内容。")
                ) {
                    Toggle("", isOn: pauseBinding).labelsHidden().toggleStyle(.switch).tint(.accentColor)
                }
            }

            SettingsCard(title: model.t("Interface", "界面")) {
                SettingRow(
                    icon: "globe",
                    title: model.t("Language", "语言"),
                    subtitle: model.t("Interface language.", "界面显示语言。")
                ) {
                    Picker("", selection: picker(\.language)) {
                        ForEach(Language.allCases, id: \.self) { lang in
                            Text(lang.label(model.lang)).tag(lang)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 140)
                }
            }
        }
    }

    private var shortcutsTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard(title: model.t("Global shortcuts", "全局快捷键")) {
                shortcutRow(.history, icon: "clock.arrow.circlepath", subtitle: model.t(
                    "Type to search, use ↑ ↓ to select, and press ↩︎ to confirm.",
                    "输入即可搜索，按 ↑ ↓ 选择，按回车确认。"
                ))
                CardDivider()
                shortcutRow(.screenshot, icon: "camera.viewfinder", subtitle: nil)
                CardDivider()
                SettingRow(icon: "arrow.counterclockwise", title: model.t("Default shortcuts", "默认快捷键")) {
                    ActionButton(title: model.t("Restore", "恢复")) { _ = model.restoreShortcutDefaults() }
                }
            }

            SettingsCard(title: model.t("Screenshot", "截图")) {
                SettingRow(icon: "viewfinder", title: model.t("Quick capture mode", "快捷截图范围")) {
                    Picker("", selection: picker(\.screenshotMode)) {
                        ForEach(CaptureMode.allCases, id: \.self) { mode in
                            Text(mode.label(model.lang)).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 156)
                }
                CardDivider()
                SettingRow(icon: "arrow.right.circle", title: model.t("After capture", "截图后"), subtitle: model.t(
                    "Copied screenshots are added to clipboard history.",
                    "复制的截图会同时加入剪贴板历史。"
                )) {
                    Picker("", selection: picker(\.screenshotAction)) {
                        Text(model.t("Open editor", "打开编辑器")).tag(ScreenshotAction.edit)
                        Text(model.t("Copy immediately", "直接复制")).tag(ScreenshotAction.copy)
                    }
                    .labelsHidden()
                    .frame(width: 156)
                }
            }
        }
    }

    private func shortcutRow(_ action: ShortcutAction, icon: String, subtitle: String?) -> some View {
        let raw = model.config[keyPath: action.keyPath]
        let active = model.activeShortcut(action)
        let label = active?.label ?? (raw.isEmpty
            ? model.t("Off", "已停用")
            : model.t("Unavailable", "不可用"))
        return SettingRow(icon: icon, title: action.title(model.lang), subtitle: subtitle) {
            Button {
                recording = action
            } label: {
                HStack(spacing: 7) {
                    Text(label).font(.system(size: 13, weight: .medium).monospaced())
                    Image(systemName: "pencil").imageScale(.small)
                }
                .padding(.horizontal, 5)
            }
            .controlSize(.large)
            .accessibilityLabel(model.t("Change shortcut for", "更改快捷键") + " · " + action.title(model.lang))
            .accessibilityValue(label)
        }
    }

    private var appearanceTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard(title: model.t("Style", "样式")) {
                SettingRow(icon: "circle.lefthalf.filled", title: model.t("Color scheme", "颜色模式")) {
                    Picker("", selection: picker(\.appearance)) {
                        Text(model.t("System", "跟随系统")).tag(Appearance.system)
                        Text(model.t("Light", "浅色")).tag(Appearance.light)
                        Text(model.t("Dark", "深色")).tag(Appearance.dark)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 210)
                }
                CardDivider()
                SettingRow(icon: "square.on.square", title: model.t("Window material", "窗口材质")) {
                    Picker("", selection: picker(\.windowMaterial)) {
                        Text(model.t("Frosted glass", "磨砂玻璃")).tag(WindowMaterial.glass)
                        Text(model.t("Solid", "不透明")).tag(WindowMaterial.solid)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 210)
                }
                CardDivider()
                SettingRow(icon: "menubar.rectangle", title: model.t("Menu bar logo", "菜单栏图标")) {
                    Picker("", selection: picker(\.menuIcon)) {
                        Label("Pastey", systemImage: MenuIcon.pastey.symbol).tag(MenuIcon.pastey)
                        Label(model.t("Clipboard", "剪贴板"), systemImage: MenuIcon.clipboard.symbol).tag(MenuIcon.clipboard)
                        Label(model.t("Viewfinder", "取景框"), systemImage: MenuIcon.camera.symbol).tag(MenuIcon.camera)
                    }
                    .labelsHidden()
                    .frame(width: 156)
                }
            }

            SettingsCard(title: model.t("Interface", "界面元素")) {
                SettingRow(icon: "rectangle.bottomthird.inset.filled", title: model.t("Show footer", "显示底部提示栏")) {
                    Toggle("", isOn: toggle(\.showFooter)).labelsHidden().toggleStyle(.switch).tint(.accentColor)
                }
                CardDivider()
                SettingRow(icon: "magnifyingglass", title: model.t("Search field", "搜索框")) {
                    Picker("", selection: picker(\.searchVisibility)) {
                        ForEach(SearchVisibility.allCases, id: \.self) { vis in
                            Text(vis.label(model.lang)).tag(vis)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 150)
                }
                CardDivider()
                SettingRow(icon: "character.cursor.ibeam", title: model.t("Show title before search field", "在搜索框前显示标题")) {
                    Toggle("", isOn: toggle(\.showTitleBeforeSearchField)).labelsHidden().toggleStyle(.switch).tint(.accentColor)
                }
                CardDivider()
                SettingRow(icon: "app.badge", title: model.t("Show application icons", "显示应用图标")) {
                    Toggle("", isOn: toggle(\.showApplicationIcons)).labelsHidden().toggleStyle(.switch).tint(.accentColor)
                }
                CardDivider()
                SettingRow(
                    icon: "paragraph",
                    title: model.t("Show special symbols", "显示特殊符号"),
                    subtitle: model.t("Reveal newlines, tabs and leading/trailing spaces.", "显示换行、制表符与首尾空格。")
                ) {
                    Toggle("", isOn: toggle(\.showSpecialSymbols)).labelsHidden().toggleStyle(.switch).tint(.accentColor)
                }
                CardDivider()
                SettingRow(
                    icon: "paintpalette",
                    title: model.t("Show hex color swatch", "显示十六进制色块"),
                    subtitle: model.t("Preview hex color codes such as #0A84FF.", "为 #0A84FF 等十六进制色值显示色块。")
                ) {
                    Toggle("", isOn: toggle(\.showHexColorSwatch)).labelsHidden().toggleStyle(.switch).tint(.accentColor)
                }
                CardDivider()
                SettingRow(
                    icon: "menubar.rectangle",
                    title: model.t("Show recent copy next to menu icon", "在菜单栏图标旁显示最近复制")
                ) {
                    Toggle("", isOn: toggle(\.showRecentCopyInMenuBar)).labelsHidden().toggleStyle(.switch).tint(.accentColor)
                }
            }

            SettingsCard(title: model.t("Panel", "弹出面板")) {
                SettingRow(icon: "pin", title: model.t("Pin to", "固定到")) {
                    Picker("", selection: picker(\.pinTo)) {
                        ForEach(PinTo.allCases, id: \.self) { pin in
                            Text(pin.label(model.lang)).tag(pin)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 150)
                }
                CardDivider()
                SettingRow(icon: "macwindow.on.rectangle", title: model.t("Popup at", "弹出位置")) {
                    Picker("", selection: picker(\.popupAt)) {
                        ForEach(PopupAt.allCases, id: \.self) { pos in
                            Text(pos.label(model.lang)).tag(pos)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 160)
                }
                CardDivider()
                SettingRow(
                    icon: "photo",
                    title: model.t("Image thumbnail height", "图片缩略图高度"),
                    subtitle: model.t("Height of image thumbnails in the history list.", "历史列表中图片缩略图的高度。")
                ) {
                    HStack(spacing: 8) {
                        Text("\(Int(model.config.imageHeight.rounded())) px")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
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
                CardDivider()
                SettingRow(icon: "speaker.wave.2", title: model.t("Play sound on copy", "复制时播放提示音")) {
                    Toggle("", isOn: toggle(\.playSound)).labelsHidden().toggleStyle(.switch).tint(.accentColor)
                }
            }
        }
    }

    private var storageTab: some View {
        let totalBytes = model.state.items.reduce(0) { $0 + $1.sizeBytes }
        return VStack(alignment: .leading, spacing: 16) {
            SettingsCard(title: model.t("History", "历史记录")) {
                SettingRow(
                    icon: "tray.full",
                    title: model.t("History size", "历史记录数量"),
                    subtitle: model.t("Unpinned items beyond this limit are removed. 0 means unlimited.", "超出数量的未固定条目会被移除，0 表示不限制。")
                ) {
                    HStack(spacing: 8) {
                        Text(model.config.maxHistoryItems == 0 ? "∞" : "\(model.config.maxHistoryItems)")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 34, alignment: .trailing)
                        Stepper(
                            "",
                            value: Binding(
                                get: { model.config.maxHistoryItems },
                                set: { value in model.mutateConfig { $0.maxHistoryItems = min(max(value, 0), 2000) } }
                            ),
                            in: 0...2000,
                            step: 10
                        )
                        .labelsHidden()
                    }
                }
                CardDivider()
                SettingRow(icon: "arrow.up.arrow.down", title: model.t("Sort by", "排序方式")) {
                    Picker("", selection: picker(\.sortBy)) {
                        ForEach(SortBy.allCases, id: \.self) { sort in
                            Text(sort.label(model.lang)).tag(sort)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 150)
                }
                CardDivider()
                SettingRow(icon: "doc.text", title: model.t("Save text", "保存文本"), subtitle: model.t("Plain text, RTF and HTML.", "纯文本、RTF 与 HTML。")) {
                    Toggle("", isOn: toggle(\.saveText)).labelsHidden().toggleStyle(.switch).tint(.accentColor)
                }
                CardDivider()
                SettingRow(icon: "photo", title: model.t("Save images", "保存图片"), subtitle: model.t("PNG / TIFF images, stored as PNG.", "PNG / TIFF 图片，统一存为 PNG。")) {
                    Toggle("", isOn: toggle(\.saveImages)).labelsHidden().toggleStyle(.switch).tint(.accentColor)
                }
                CardDivider()
                SettingRow(icon: "folder", title: model.t("Save files", "保存文件"), subtitle: model.t("File URLs copied from Finder.", "从 Finder 复制的文件 URL。")) {
                    Toggle("", isOn: toggle(\.saveFiles)).labelsHidden().toggleStyle(.switch).tint(.accentColor)
                }
                CardDivider()
                SettingRow(icon: "internaldrive", title: model.t("Stored on disk", "当前占用")) {
                    Text("\(model.state.items.count) \(model.t("items", "条"))  ·  \(humanSize(totalBytes))")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }

            SettingsCard(title: model.t("Maintenance", "清理")) {
                SettingRow(
                    icon: "trash",
                    title: model.t("Clear unpinned items", "清除未固定的记录"),
                    subtitle: model.t("Pinned items stay in history.", "固定项会保留在历史中。")
                ) {
                    ActionButton(title: model.t("Clear", "清除")) { model.clearHistory(includePinned: false) }
                }
                CardDivider()
                SettingRow(
                    icon: "trash.fill",
                    title: model.t("Clear all items", "清除全部记录"),
                    subtitle: model.t("Also clears the system clipboard when enabled below.", "启用“同时清空系统剪贴板”时也会清空系统剪贴板。")
                ) {
                    ActionButton(title: model.t("Clear all", "全部清除"), destructive: true) {
                        model.clearHistory(includePinned: true)
                    }
                }
                CardDivider()
                SettingRow(icon: "power", title: model.t("Clear history on quit", "退出时清空历史"), subtitle: model.t("Remove unpinned items before quitting.", "退出前移除所有未固定的条目。")) {
                    Toggle("", isOn: toggle(\.clearHistoryOnQuit)).labelsHidden().toggleStyle(.switch).tint(.accentColor)
                }
                CardDivider()
                SettingRow(icon: "clipboard", title: model.t("Clear system clipboard too", "同时清空系统剪贴板"), subtitle: model.t("When clearing history.", "清空历史时一并清空。")) {
                    Toggle("", isOn: toggle(\.clearSystemClipboard)).labelsHidden().toggleStyle(.switch).tint(.accentColor)
                }
            }
        }
    }

    private var ignoreTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard(title: model.t("Monitoring", "监控")) {
                SettingRow(icon: "pause.circle", title: model.t("Pause monitoring", "暂停监控"), subtitle: model.t("You can also ⌥-click the menu bar icon.", "也可以按住 ⌥ 点击菜单栏图标。")) {
                    Toggle("", isOn: pauseBinding).labelsHidden().toggleStyle(.switch).tint(.accentColor)
                }
                CardDivider()
                SettingRow(icon: "forward.end", title: model.t("Ignore next copy", "忽略下一次复制"), subtitle: model.t("Or press ⌥⇧ and click the menu bar icon.", "或按住 ⌥⇧ 点击菜单栏图标。")) {
                    ActionButton(title: model.t("Ignore", "忽略")) { model.ignoreNext() }
                }
                CardDivider()
                SettingRow(
                    icon: "line.3.horizontal.decrease.circle",
                    title: model.t("Ignore all apps except listed", "仅记录列表内的应用"),
                    subtitle: model.t("Only record copies from apps in ignored_apps.", "仅记录 ignored_apps 中列出的应用。")
                ) {
                    Toggle("", isOn: toggle(\.ignoreAllAppsExceptListed)).labelsHidden().toggleStyle(.switch).tint(.accentColor)
                }
            }

            SettingsCard(title: model.t("Ignore rules", "忽略规则")) {
                SettingRow(icon: "doc.on.clipboard", title: model.t("Ignored pasteboard types", "忽略的剪贴板类型"), subtitle: model.t("Concealed, transient and password-manager types are ignored by default.", "默认忽略隐藏、临时与密码管理器类型。")) {
                    CountBadge(value: model.config.ignoredPasteboardTypes.count)
                }
                CardDivider()
                SettingRow(icon: "app.dashed", title: model.t("Ignored applications", "忽略的应用"), subtitle: model.t("Bundle identifiers listed in ignored_apps.", "ignored_apps 中的 Bundle ID 列表。")) {
                    CountBadge(value: model.config.ignoredApps.count)
                }
                CardDivider()
                SettingRow(icon: "curlybraces", title: model.t("Ignored regular expressions", "忽略的正则表达式"), subtitle: model.t("Copies matching any pattern in ignored_regexps are skipped.", "匹配 ignored_regexps 中任意规则的复制会被跳过。")) {
                    CountBadge(value: model.config.ignoredRegexps.count)
                }
                CardDivider()
                SettingRow(
                    icon: "doc.text",
                    title: model.t("Edit ignore lists", "编辑忽略列表"),
                    subtitle: model.t("Pasteboard types, applications and regexps live in config.json.", "剪贴板类型、应用与正则保存在 config.json 中。")
                ) {
                    ActionButton(title: model.t("Open config.json", "打开 config.json")) {
                        model.saveConfigThenOpenFile()
                    }
                }
            }
        }
    }

    private var advancedTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard(title: model.t("System", "系统")) {
                SettingRow(icon: "doc.text", title: model.t("Configuration file", "配置文件"), subtitle: model.state.configPath) {
                    ActionButton(title: model.t("Open", "打开")) { model.saveConfigThenOpenFile() }
                }
                CardDivider()
                SettingRow(icon: "folder", title: model.t("Data folder", "数据目录"), subtitle: model.state.dataDir) {
                    ActionButton(title: model.t("Open", "打开")) { model.openDataFolder() }
                }
                CardDivider()
                SettingRow(
                    icon: "record.circle",
                    title: model.t("Screen Recording permission", "屏幕录制权限"),
                    subtitle: model.t("Required for capturing screenshots.", "截取屏幕截图时需要此权限。")
                ) {
                    ActionButton(title: model.t("Open Settings", "打开系统设置")) {
                        model.openScreenRecordingSettings()
                    }
                }
            }

            SettingsCard(title: model.t("Reset", "重置")) {
                SettingRow(
                    icon: "arrow.counterclockwise",
                    title: model.t("Reset to defaults", "恢复默认设置"),
                    subtitle: model.t("Reset every option except Launch at login.", "重置除“登录时启动”之外的所有选项。")
                ) {
                    ActionButton(title: model.t("Reset", "重置"), destructive: true) { model.resetDefaults() }
                }
                CardDivider()
                SettingRow(icon: "info.circle", title: model.t("About Pastey", "关于 Pastey"), subtitle: model.t("Rust engine + SwiftUI front end.", "Rust 引擎 + SwiftUI 前端。")) {
                    ActionButton(title: "v\(AppInfo.version)") { model.showAboutNotice() }
                }
            }
        }
    }
}

// MARK: - Settings building blocks

private struct SidebarTab: View {
    let icon: String
    let title: String
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .semibold))
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                Spacer(minLength: 0)
            }
            .foregroundStyle(selected ? Color.accentColor : Color.primary)
            .padding(.horizontal, 10)
            .frame(height: 37)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(hover ? 0.055 : 0))
            )
            .overlay(alignment: .leading) {
                if selected {
                    Capsule().fill(Color.accentColor)
                        .frame(width: 2, height: 15)
                        .padding(.leading, 3)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

private struct SettingsCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            VStack(spacing: 0) {
                content()
            }
            .background(Color.primary.opacity(0.038), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.085)))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

private struct SettingRow<Control: View>: View {
    let icon: String
    let title: String
    var subtitle: String? = nil
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.accentColor.opacity(0.11))
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(width: 27, height: 27)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            control()
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(minHeight: 46)
    }
}

private struct CardDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.06))
            .frame(height: 1)
            .padding(.leading, 50)
    }
}

private struct ActionButton: View {
    let title: String
    var destructive: Bool = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(destructive ? Color.red : Color.accentColor)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill((destructive ? Color.red : Color.accentColor).opacity(hover ? 0.16 : 0.09))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder((destructive ? Color.red : Color.accentColor).opacity(hover ? 0.36 : 0.20), lineWidth: 1)
                )
        }
        .buttonStyle(PressableButtonStyle())
        .onHover { hover = $0 }
    }
}

private struct CountBadge: View {
    let value: Int

    var body: some View {
        Text("\(value)")
            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .frame(minWidth: 26, minHeight: 22)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
    }
}
