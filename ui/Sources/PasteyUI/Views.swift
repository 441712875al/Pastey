import AppKit
import SwiftUI

enum Metrics {
    static let width: CGFloat = 520
    static let headerHeight: CGFloat = 46
    static let rowHeight: CGFloat = 44
    static let footerHeight: CGFloat = 32
    static let panelRadius: CGFloat = 13
    static let maxVisibleRows: Int = 9
}

// MARK: - 根容器

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if model.viewMode == .preview {
                PreviewView()
            } else {
                HistoryView()
            }
        }
        .frame(width: Metrics.width, height: model.panelHeight, alignment: .top)
        .background(WindowSurface(material: model.config.windowMaterial, role: .popup))
        .clipShape(RoundedRectangle(cornerRadius: Metrics.panelRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.panelRadius, style: .continuous)
                .strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.12),
                    lineWidth: 0.5
                )
                .allowsHitTesting(false)
        )
    }
}

// MARK: - 剪贴板历史主视图

struct HistoryView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            // 隐藏搜索框模式下仍保留焦点，支持直接键入唤起搜索栏。
            HeaderView()
                .frame(height: Metrics.headerHeight)
                .opacity(model.showSearch ? 1 : 0)
                .accessibilityHidden(!model.showSearch)
                .allowsHitTesting(model.showSearch)
                .frame(height: model.showSearch ? Metrics.headerHeight : 0, alignment: .top)
                .clipped()

            if model.visibleIDs.isEmpty {
                EmptyStateView()
                    .frame(height: 176)
            } else {
                HistoryListView()
                    .frame(height: CGFloat(min(model.visibleIDs.count, Metrics.maxVisibleRows)) * Metrics.rowHeight + 8)
            }

            if model.config.showFooter {
                FooterView()
                    .frame(height: Metrics.footerHeight)
            }
        }
        .frame(width: Metrics.width, alignment: .top)
    }
}

/// Spotlight 风格原生通栏搜索头：无自绘胶囊描边，干净通透。
struct HeaderView: View {
    @EnvironmentObject var model: AppModel
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)

                if model.config.showTitleBeforeSearchField {
                    Text("Pastey")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Rectangle()
                        .fill(Color(nsColor: .separatorColor))
                        .frame(width: 1, height: 14)
                }

                TextField(
                    model.t("Search clipboard…", "搜索剪贴板…"),
                    text: Binding(get: { model.query }, set: { model.setQuery($0) })
                )
                .textFieldStyle(.plain)
                .font(.system(size: 14.5, weight: .regular))
                .focused($searchFocused)

                if model.config.ignoreEvents {
                    Button {
                        model.togglePause()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "pause.fill")
                                .font(.system(size: 8.5, weight: .bold))
                            Text(model.t("Paused", "已暂停"))
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Color.orange.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                    .help(model.t("Click to resume monitoring", "点击恢复剪贴板监控"))
                }

                let visible = model.visibleIDs.count
                let total = model.state.items.count
                if !model.query.isEmpty {
                    Text("\(visible)/\(total)")
                        .font(.system(size: 11.5, weight: .regular).monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .accessibilityLabel(model.t("Items shown", "当前显示条目数"))
                        .accessibilityValue(model.t("\(visible) of \(total)", "共 \(total) 条，显示 \(visible) 条"))

                    Button {
                        model.setQuery("")
                        searchFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(model.t("Clear search (Esc)", "清除搜索 (Esc)"))
                    .accessibilityLabel(model.t("Clear search", "清除搜索"))
                } else if total > 0 {
                    Text("\(total)")
                        .font(.system(size: 11.5, weight: .regular).monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .help(model.t("Items in history", "历史记录总数"))
                }
            }
            .padding(.horizontal, 14)
            .frame(height: Metrics.headerHeight - 1)

            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: 0.5)
        }
        .frame(height: Metrics.headerHeight)
        .onAppear {
            DispatchQueue.main.async { searchFocused = true }
        }
        .onChange(of: model.focusTick) { _, _ in
            DispatchQueue.main.async { searchFocused = true }
        }
        .onChange(of: model.panelVisible) { _, visible in
            if visible { DispatchQueue.main.async { searchFocused = true } }
        }
    }
}

struct HistoryListView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(model.visibleIDs.enumerated()), id: \.element) { rank, id in
                        if let item = model.item(id) {
                            HistoryRow(
                                item: item,
                                rank: rank,
                                isSelected: id == model.selectedID
                            )
                            .id(id)
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
            }
            .onChange(of: model.selectedID) { _, selectedID in
                if let id = selectedID {
                    proxy.scrollTo(id)
                }
            }
            .onChange(of: model.query) { _, _ in
                if let first = model.visibleIDs.first {
                    proxy.scrollTo(first, anchor: .top)
                }
            }
        }
    }
}

/// 纯正 macOS 菜单/Spotlight 风格列表行：实心强调色选中态、零延迟键盘响应、左侧统一图标锚点、右侧 `⌘1–9` 快捷序号与右键菜单。
struct HistoryRow: View {
    @EnvironmentObject var model: AppModel
    let item: EngineItem
    let rank: Int
    let isSelected: Bool
    @State private var isHovered = false

    private var swatchColor: NSColor? {
        guard model.config.showHexColorSwatch, item.kind == "text", let text = item.text else { return nil }
        return parseHexColor(text)
    }

    var body: some View {
        let lang = model.lang
        let title = primaryLine(item, special: model.config.showSpecialSymbols, lang: lang)
        let details = secondaryLine(item, lang: lang, showSpecial: model.config.showSpecialSymbols)
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)

        Button {
            model.clickItem(item.id)
        } label: {
            HStack(spacing: 9) {
                RowLeadingAccessory(item: item, swatchColor: swatchColor, isSelected: isSelected)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .lineLimit(1)
                    Text(details)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(isSelected ? Color.white.opacity(0.78) : Color.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                if item.pinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isSelected ? Color.white.opacity(0.92) : Color.accentColor)
                        .help(model.t("Pinned", "已固定"))
                }

                if rank < 9 {
                    Text("⌘\(rank + 1)")
                        .font(.system(size: 11, weight: .regular).monospacedDigit())
                        .foregroundStyle(isSelected ? Color.white.opacity(0.76) : Color(nsColor: .tertiaryLabelColor))
                }
            }
            .padding(.horizontal, 9)
            .frame(height: Metrics.rowHeight - 2)
            .contentShape(shape)
            .background {
                if isSelected {
                    shape.fill(Color.accentColor)
                } else if isHovered {
                    shape.fill(Color.primary.opacity(0.055))
                }
            }
        }
        .buttonStyle(.plain)
        .padding(.vertical, 1)
        .onHover { isHovered = $0 }
        .contextMenu { rowContextMenu }
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(item.pinned ? "\(model.t("Pinned", "已固定")) · \(details)" : details))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private var rowContextMenu: some View {
        Button {
            model.copyItem(id: item.id, paste: model.config.pasteAutomatically, plain: false, close: true)
        } label: {
            Label(
                model.config.pasteAutomatically ? model.t("Paste", "粘贴") : model.t("Copy", "复制"),
                systemImage: model.config.pasteAutomatically ? "doc.on.clipboard.fill" : "doc.on.doc"
            )
        }

        if item.kind == "text" {
            Button {
                model.copyItem(id: item.id, paste: model.config.pasteAutomatically, plain: true, close: true)
            } label: {
                Label(
                    model.config.pasteAutomatically ? model.t("Paste as Plain Text", "纯文本粘贴") : model.t("Copy as Plain Text", "复制为纯文本"),
                    systemImage: "textformat"
                )
            }
        }

        Button {
            model.copyItem(id: item.id, paste: !model.config.pasteAutomatically, plain: false, close: true)
        } label: {
            Label(
                model.config.pasteAutomatically ? model.t("Copy Only", "仅复制") : model.t("Copy and Paste", "复制并粘贴"),
                systemImage: "clipboard"
            )
        }

        Divider()

        Button {
            model.select(id: item.id)
            model.enterPreview()
        } label: {
            Label(model.t("Quick Look", "快速预览"), systemImage: "eye")
        }

        if item.kind == "image" {
            Button {
                model.pinImageToDesktop(item: item)
            } label: {
                Label(model.t("Pin to Desktop", "贴在桌面"), systemImage: "macwindow.on.rectangle")
            }
        }

        Button {
            model.togglePin(id: item.id)
        } label: {
            Label(
                item.pinned ? model.t("Unpin", "取消固定") : model.t("Pin", "固定"),
                systemImage: item.pinned ? "pin.slash" : "pin"
            )
        }

        Divider()

        Button(role: .destructive) {
            model.delete(id: item.id)
        } label: {
            Label(model.t("Delete", "删除"), systemImage: "trash")
        }
    }
}

/// 列表行左侧统一图标区：支持图片缩略图、Finder 文件图标、十六进制色块、来源应用图标与语义类型图标。
private struct RowLeadingAccessory: View {
    @EnvironmentObject var model: AppModel
    let item: EngineItem
    let swatchColor: NSColor?
    let isSelected: Bool

    private var imageTileSize: CGFloat {
        CGFloat(min(max(model.config.imageHeight, 24), 34))
    }

    var body: some View {
        switch item.kind {
        case "image":
            Group {
                if let thumb = model.thumbnail(item.id) {
                    Image(nsImage: thumb)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                        .frame(width: imageTileSize, height: imageTileSize)
                        .background(Color.black.opacity(0.06))
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(isSelected ? Color.white.opacity(0.18) : Color.primary.opacity(0.06))
                        Image(systemName: item.isScreenshot ? "camera.viewfinder" : "photo")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(isSelected ? Color.white : Color.secondary)
                    }
                    .task(id: item.id) { model.loadThumbnailIfNeeded(item.id) }
                }
            }
            .frame(width: imageTileSize, height: imageTileSize)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(isSelected ? Color.white.opacity(0.45) : Color.primary.opacity(0.14), lineWidth: 0.5)
            )

        case "files":
            if let first = item.filePaths.first {
                Image(nsImage: fileIcon(for: first))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 24, height: 24)
                    .frame(width: 26, height: 26)
            } else {
                Image(systemName: "folder")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isSelected ? Color.white : Color.secondary)
                    .frame(width: 26, height: 26)
            }

        default:
            if let swatchColor {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color(nsColor: swatchColor))
                    .frame(width: 19, height: 19)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(isSelected ? Color.white.opacity(0.85) : Color.primary.opacity(0.22), lineWidth: 1)
                    )
                    .frame(width: 26, height: 26)
            } else if model.config.showApplicationIcons, let icon = appIcon(forBundle: item.sourceBundleId) {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 21, height: 21)
                    .frame(width: 26, height: 26)
            } else {
                Image(systemName: textSemanticSymbol(item))
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.90) : Color.secondary)
                    .frame(width: 26, height: 26)
            }
        }
    }
}

struct EmptyStateView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let noHistory = model.state.items.isEmpty
        let title = noHistory
            ? model.t("Clipboard History is Empty", "暂无剪贴板记录")
            : model.t("No Matching Items", "无匹配结果")
        let subtitle: String = {
            if noHistory {
                return model.t(
                    "Copied text, images and files will appear here automatically.",
                    "复制的文本、图片与文件会自动记录在此处。"
                )
            }
            switch model.config.searchMode {
            case .fuzzy:
                return model.t("Try shorter keywords for fuzzy matching.", "尝试更简短的关键词进行模糊检索。")
            case .exact:
                return model.t("Exact substring search is active.", "当前使用精确子串匹配。")
            case .regex:
                return model.t("Regular expression search is active.", "当前使用正则表达式匹配。")
            }
        }()

        VStack(spacing: 8) {
            Image(systemName: noHistory ? "doc.on.clipboard" : "magnifyingglass")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.primary)
            Text(subtitle)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)

            if noHistory {
                Button {
                    model.requestScreenshot()
                } label: {
                    Label(model.t("Capture Screenshot", "截取屏幕截图"), systemImage: "camera.viewfinder")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(.top, 4)
            } else {
                Button(model.t("Clear Search", "清除搜索")) {
                    model.setQuery("")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 原生紧凑底栏

struct HintStrip: View {
    @EnvironmentObject var model: AppModel
    let hints: [(String, String, String)]

    var body: some View {
        HStack(spacing: 10) {
            ForEach(hints.indices, id: \.self) { i in
                let hint = hints[i]
                HStack(spacing: 3.5) {
                    KeyCap(text: hint.0)
                    Text(model.t(hint.1, hint.2))
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
    }
}

private struct FooterIconButton: View {
    let icon: String
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(hover ? Color.primary : Color.secondary)
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.primary.opacity(hover ? 0.08 : 0))
                )
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

struct FooterView: View {
    @EnvironmentObject var model: AppModel

    private var hints: [(String, String, String)] {
        [
            model.config.pasteAutomatically ? ("⏎", "Paste", "粘贴") : ("⏎", "Copy", "复制"),
            ("⇧⏎", "Plain", "纯文本"),
            ("⌘P", "Pin", "固定"),
        ]
    }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: 0.5)

            HStack(spacing: 8) {
                if let notice = model.notice {
                    HStack(spacing: 5) {
                        Image(systemName: notice.kind == .warning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.system(size: 11.5))
                        Text(notice.text)
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(notice.kind == .warning ? Color.orange : Color.secondary)
                    Spacer(minLength: 4)
                } else {
                    HintStrip(hints: hints)
                    if model.selectedID != nil {
                        Button(action: model.enterPreview) {
                            HStack(spacing: 3.5) {
                                KeyCap(text: "⌘Y")
                                Text(model.t("Preview", "预览"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(PressableButtonStyle())
                        .help(model.t("Quick Look (⌘Y)", "快速预览 (⌘Y)"))
                        .accessibilityLabel(model.t("Preview selected item", "预览所选条目"))
                    }
                    Spacer(minLength: 4)
                }

                HStack(spacing: 2) {
                    let shotShortcut = model.activeShortcut(.screenshot).map { " (\($0.label))" } ?? ""
                    FooterIconButton(
                        icon: "camera.viewfinder",
                        help: model.t("Capture Screenshot", "快捷截图") + shotShortcut
                    ) {
                        model.requestScreenshot()
                    }
                    FooterIconButton(
                        icon: "gearshape",
                        help: model.t("Settings (⌘,)", "偏好设置 (⌘,)")
                    ) {
                        model.onOpenSettings?()
                    }
                }
            }
            .padding(.horizontal, 11)
            .frame(height: Metrics.footerHeight - 0.5)
        }
        .frame(height: Metrics.footerHeight)
    }
}

// MARK: - 快速查看预览视图（Quick Look 风格）

struct PreviewView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let id = model.selectedID, let item = model.item(id) {
            VStack(spacing: 0) {
                PreviewHeader(item: item)
                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(height: 0.5)
                PreviewContent(item: item)
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                    .padding(.bottom, 8)
                    .frame(maxHeight: .infinity)
                PreviewMetaBar(item: item)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                if model.config.showFooter {
                    PreviewFooter(item: item)
                }
            }
            .frame(width: Metrics.width, height: model.panelHeight, alignment: .top)
        }
    }
}

private struct PreviewHeader: View {
    @EnvironmentObject var model: AppModel
    let item: EngineItem

    private var typeLabel: String {
        switch item.kind {
        case "image": return item.isScreenshot ? model.t("Screenshot", "截图") : model.t("Image", "图片")
        case "files": return model.t("Files", "文件")
        default: return model.t("Text", "文本")
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: model.leavePreview) {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                    Text(model.t("Back", "返回"))
                        .font(.system(size: 12, weight: .regular))
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            VStack(alignment: .leading, spacing: 1) {
                Text(primaryLine(item, special: false, lang: model.lang))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    if model.config.showApplicationIcons,
                       let icon = appIcon(forBundle: item.sourceBundleId), !item.isScreenshot {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 12, height: 12)
                    }
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.leading, 2)

            Spacer(minLength: 6)

            HStack(spacing: 2) {
                if item.kind == "image" {
                    ToolbarIconButton(
                        icon: "macwindow.on.rectangle",
                        active: false,
                        help: model.t("Pin to Desktop", "贴在桌面")
                    ) {
                        model.pinImageToDesktop(item: item)
                    }
                }
                ToolbarIconButton(
                    icon: item.pinned ? "pin.fill" : "pin",
                    active: item.pinned,
                    help: item.pinned ? model.t("Unpin (⌘P)", "取消固定 (⌘P)") : model.t("Pin (⌘P)", "固定 (⌘P)")
                ) {
                    model.togglePin(id: item.id)
                }
                ToolbarIconButton(
                    icon: "trash",
                    active: false,
                    help: model.t("Delete (⌘⌫)", "删除 (⌘⌫)")
                ) {
                    model.delete(id: item.id)
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
    }

    private var subtitle: String {
        var parts: [String] = [typeLabel]
        if let app = item.sourceApp, !app.isEmpty, app != "Screenshot" {
            parts.append(app)
        }
        if item.hasRich { parts.append("RTF/HTML") }
        if item.pinned { parts.append(model.t("Pinned", "已固定")) }
        return parts.joined(separator: " · ")
    }
}

private struct ToolbarIconButton: View {
    let icon: String
    let active: Bool
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(active ? Color.accentColor : (hover ? Color.primary : Color.secondary))
                .frame(width: 26, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(active ? Color.accentColor.opacity(0.14) : Color.primary.opacity(hover ? 0.08 : 0))
                )
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
    }
}

private struct PreviewContent: View {
    @EnvironmentObject var model: AppModel
    let item: EngineItem

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor).opacity(0.48))
            switch item.kind {
            case "image":
                imageContent
            case "files":
                filesContent
            default:
                textContent
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
        )
    }

    @ViewBuilder private var imageContent: some View {
        if let image = model.image(item.id) {
            ZStack(alignment: .topTrailing) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if !model.hasFullImage(item.id) {
                    ProgressView()
                        .controlSize(.small)
                        .padding(8)
                }
            }
            .task(id: item.id) { model.loadFullImageIfNeeded(item.id) }
        } else {
            ProgressView()
                .controlSize(.small)
                .task(id: item.id) { model.loadFullImageIfNeeded(item.id) }
        }
    }

    @ViewBuilder private var textContent: some View {
        let text = item.text ?? ""
        if let color = parseHexColor(text) {
            VStack(spacing: 12) {
                Spacer(minLength: 0)
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: color))
                    .frame(width: 80, height: 80)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.16), lineWidth: 1)
                    )
                    .shadow(color: Color.black.opacity(0.12), radius: 8, y: 3)
                Text(text.trimmingCharacters(in: .whitespacesAndNewlines))
                    .font(.system(size: 14, weight: .medium, design: .monospaced))
                    .textSelection(.enabled)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let display = text.isEmpty ? model.t("(empty)", "（空文本）") : text
            let isCode = looksLikeCode(display)
            ScrollView(.vertical, showsIndicators: true) {
                Text(display)
                    .font(.system(size: isCode ? 12.5 : 13, design: isCode ? .monospaced : .default))
                    .lineSpacing(3)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        }
    }

    @ViewBuilder private var filesContent: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(item.filePaths.enumerated()), id: \.offset) { _, path in
                    HStack(spacing: 9) {
                        Image(nsImage: fileIcon(for: path))
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 26, height: 26)
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text(URL(fileURLWithPath: path).lastPathComponent)
                                .font(.system(size: 12.5, weight: .medium))
                                .lineLimit(1)
                            Text(path)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                    )
                }
            }
            .padding(8)
        }
    }
}

/// 预览底部单行紧凑元数据栏，取代原先臃肿的四宫格卡片。
private struct PreviewMetaBar: View {
    @EnvironmentObject var model: AppModel
    let item: EngineItem

    var body: some View {
        HStack(spacing: 6) {
            Text("\(model.t("Copied", "最近复制")) \(relativeTime(item.lastCopiedAt, model.lang))")
            Text("·").foregroundStyle(.quaternary)
            Text("\(model.t("Created", "首次")) \(relativeTime(item.createdAt, model.lang))")
            if item.copyCount > 1 {
                Text("·").foregroundStyle(.quaternary)
                Text("×\(item.copyCount)")
            }
            Spacer(minLength: 4)
            if item.kind == "text", item.textChars > 0 {
                Text("\(item.textChars) \(model.t("chars", "字符"))")
                Text("·").foregroundStyle(.quaternary)
            }
            Text(humanSize(item.sizeBytes))
                .monospacedDigit()
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
    }
}

private struct PreviewFooter: View {
    @EnvironmentObject var model: AppModel
    let item: EngineItem

    var body: some View {
        let hints: [(String, String, String)] = [
            ("↑↓", "Switch", "切换"),
            ("Space", "Close", "返回"),
            ("⇧⏎", "Plain", "纯文本"),
        ]
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: 0.5)
            HStack(spacing: 8) {
                HintStrip(hints: hints)
                Spacer(minLength: 6)
                Button {
                    model.copyItem(id: item.id, paste: model.config.pasteAutomatically, plain: false, close: true)
                } label: {
                    Text(model.config.pasteAutomatically ? model.t("Paste (⏎)", "粘贴 (⏎)") : model.t("Copy (⏎)", "复制 (⏎)"))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .frame(height: Metrics.footerHeight - 0.5)
        }
        .frame(height: Metrics.footerHeight)
    }
}
