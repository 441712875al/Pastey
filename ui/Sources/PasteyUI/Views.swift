import AppKit
import SwiftUI

enum Metrics {
    static let width: CGFloat = 560
    static let headerHeight: CGFloat = 64
    static let rowHeight: CGFloat = 52
    static let footerHeight: CGFloat = 44
    static let panelRadius: CGFloat = 24
}

// MARK: - Root

struct RootView: View {
    @EnvironmentObject var model: AppModel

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
                    LinearGradient(colors: [.white.opacity(0.42), .primary.opacity(0.16)], startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
        )
    }
}

// MARK: - History

struct HistoryView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            // Kept in the hierarchy even when hidden so the search field keeps
            // keyboard focus for the "during search" visibility mode.
            HeaderView()
                .frame(height: Metrics.headerHeight)
                .opacity(model.showSearch ? 1 : 0)
                .allowsHitTesting(model.showSearch)
                .frame(height: model.showSearch ? Metrics.headerHeight : 0, alignment: .top)
                .clipped()

            if model.visibleIDs.isEmpty {
                EmptyStateView()
                    .frame(height: 188)
            } else {
                HistoryListView()
                    .frame(height: CGFloat(min(model.visibleIDs.count, 8)) * Metrics.rowHeight + 8)
            }

            if model.config.showFooter {
                FooterView()
                    .frame(height: Metrics.footerHeight)
            }
        }
        .frame(width: Metrics.width, alignment: .top)
    }
}

struct HeaderView: View {
    @EnvironmentObject var model: AppModel
    @FocusState private var searchFocused: Bool

    var body: some View {
        HStack(spacing: 12) {
            if model.config.showTitleBeforeSearchField {
                HStack(spacing: 8) {
                    PasteyLogo(size: 32)
                    Text("Pastey")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                }
                Divider()
                    .frame(height: 22)
                    .opacity(0.45)
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(searchFocused ? Color.accentColor : Color.secondary)
                TextField(
                    model.t("Search clipboard history…", "搜索剪贴板历史…"),
                    text: Binding(get: { model.query }, set: { model.setQuery($0) })
                )
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused($searchFocused)
                if !model.query.isEmpty {
                    Button {
                        model.setQuery("")
                        searchFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help(model.t("Clear search", "清除搜索"))
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        searchFocused ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08),
                        lineWidth: searchFocused ? 1.3 : 1
                    )
            )
            .animation(.easeOut(duration: 0.15), value: searchFocused)

            Text("\(model.state.visible.count)")
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .frame(minWidth: 26, minHeight: 22)
                .background(Capsule().fill(Color.primary.opacity(0.07)))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
                .help(model.t("Items shown", "当前显示条目数"))
        }
        .padding(.horizontal, 14)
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
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(model.visibleIDs.enumerated()), id: \.element) { index, id in
                        if let item = model.item(id) {
                            HistoryRow(item: item, isSelected: index == model.selectedIndex)
                                .id(id)
                                .onTapGesture { model.clickItem(id) }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
            }
            .onChange(of: model.selectedIndex) { _, _ in
                if let id = model.selectedID {
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
        }
    }
}

struct HistoryRow: View {
    @EnvironmentObject var model: AppModel
    let item: EngineItem
    let isSelected: Bool
    @State private var isHovered = false

    var body: some View {
        let lang = model.lang
        HStack(spacing: 11) {
            LeadingIconTile(item: item)

            VStack(alignment: .leading, spacing: 3) {
                Text(primaryLine(item, special: model.config.showSpecialSymbols, lang: lang))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: 5) {
                    if model.config.showApplicationIcons, !item.isScreenshot,
                       let icon = appIcon(forBundle: item.sourceBundleId) {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 13, height: 13)
                    }
                    Text(secondaryLine(item, lang: lang, showSpecial: model.config.showSpecialSymbols))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if item.pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.accentColor.opacity(0.14)))
                    .help(model.t("Pinned", "已固定"))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 48)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(
                    isSelected
                        ? Color.accentColor.opacity(0.17)
                        : (isHovered ? Color.primary.opacity(0.07) : Color.clear)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.32) : Color.clear, lineWidth: 1)
        )
        .padding(.vertical, 2)
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.1), value: isSelected)
        .animation(.easeOut(duration: 0.1), value: isHovered)
    }
}

struct LeadingIconTile: View {
    @EnvironmentObject var model: AppModel
    let item: EngineItem

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            content
            if item.kind == "image" && item.isScreenshot {
                Image(systemName: "camera.fill")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 15, height: 15)
                    .background(Circle().fill(Brand.blue))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1.1))
                    .offset(x: 3, y: 3)
            }
        }
        .frame(width: 36, height: 36)
    }

    @ViewBuilder private var content: some View {
        if item.kind == "image" {
            if let image = model.image(item.id) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 36, height: 36)
                    .background(Color.primary.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.7)
                    )
                    .task(id: item.id) { model.loadImageIfNeeded(item.id) }
            } else {
                iconTile(icon: item.isScreenshot ? "camera.fill" : "photo.fill", colors: [Brand.teal, Brand.blue])
                    .task(id: item.id) { model.loadImageIfNeeded(item.id) }
            }
        } else if item.kind == "files" {
            if let first = item.filePaths.first {
                Image(nsImage: fileIcon(for: first))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 34, height: 34)
                    .frame(width: 36, height: 36)
            } else {
                iconTile(icon: "folder.fill", colors: [Color.orange, Color.yellow])
            }
        } else if model.config.showHexColorSwatch, let text = item.text, let color = parseHexColor(text) {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(nsColor: color))
                .frame(width: 36, height: 36)
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
                )
                .shadow(color: Color(nsColor: color).opacity(0.35), radius: 3, y: 1)
        } else if isURLText(item) {
            iconTile(icon: "link", colors: [Brand.teal, Brand.blue])
        } else if looksLikeCode(item.text ?? "") {
            iconTile(icon: "chevron.left.forwardslash.chevron.right", colors: [Color.purple, Brand.indigo])
        } else {
            iconTile(icon: "text.alignleft", colors: [Brand.blue, Brand.indigo])
        }
    }

    private func iconTile(icon: String, colors: [Color]) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: colors.map { $0.opacity(0.88) },
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Image(systemName: icon)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: 36, height: 36)
        .shadow(color: (colors.first ?? .blue).opacity(0.22), radius: 3, y: 1)
    }
}

struct EmptyStateView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let noHistory = model.state.items.isEmpty
        let title = noHistory
            ? model.t("No clipboard history yet", "还没有剪贴板记录")
            : model.t("No matches", "没有匹配项")
        let subtitle: String = {
            if noHistory {
                return model.t(
                    "Copy something, or capture a screenshot to get started.",
                    "复制任意内容，或截取一张屏幕截图开始使用。"
                )
            }
            switch model.config.searchMode {
            case .fuzzy:
                return model.t("Try fewer characters — fuzzy search finds subsequences.", "试试更少的关键字 — 模糊搜索支持子序列匹配。")
            case .exact:
                return model.t("Exact substring search is on.", "当前为精确子串搜索。")
            case .regex:
                return model.t("Regular expression search — check the pattern.", "正则表达式搜索 — 请检查表达式。")
            }
        }()

        VStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(Brand.gradient.opacity(0.16))
                    .frame(width: 52, height: 52)
                Image(systemName: noHistory ? "list.clipboard" : "magnifyingglass")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Brand.blue)
            }
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 370)
            if noHistory {
                Button {
                    model.requestScreenshot()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "camera.viewfinder").font(.system(size: 12, weight: .semibold))
                        Text(model.t("Capture a screenshot", "截取屏幕截图"))
                            .font(.system(size: 12, weight: .semibold))
                        if let shortcut = model.activeShortcut(.screenshot) {
                            KeyCap(text: shortcut.label, accent: true)
                        }
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.opacity(0.12)))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.25), lineWidth: 1)
                    )
                }
                .buttonStyle(PressableButtonStyle())
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Footer / shared controls

struct KeyCap: View {
    let text: String
    var accent = false

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundStyle(accent ? Color.accentColor : Color.secondary)
            .padding(.horizontal, 5.5)
            .frame(minWidth: 21, minHeight: 19)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(accent ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.065))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(accent ? Color.clear : Color.primary.opacity(0.13), lineWidth: 0.8)
            )
    }
}

struct HintStrip: View {
    @EnvironmentObject var model: AppModel
    let hints: [(String, String, String)]

    var body: some View {
        HStack(spacing: 9) {
            ForEach(hints.indices, id: \.self) { i in
                let hint = hints[i]
                HStack(spacing: 4) {
                    KeyCap(text: hint.0)
                    Text(model.t(hint.1, hint.2))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
    }
}

struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct ScreenshotPill: View {
    @EnvironmentObject var model: AppModel
    @State private var hover = false

    var body: some View {
        Button {
            model.requestScreenshot()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 12, weight: .semibold))
                Text(model.t("Screenshot", "截图"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .fixedSize()
                if let shortcut = model.activeShortcut(.screenshot) {
                    KeyCap(text: shortcut.label, accent: true)
                }
            }
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 8)
            .frame(height: 27)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(hover ? 0.22 : 0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(hover ? 0.45 : 0.24), lineWidth: 1)
            )
        }
        .buttonStyle(PressableButtonStyle())
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
    }
}

struct FooterView: View {
    @EnvironmentObject var model: AppModel

    private var hints: [(String, String, String)] {
        [
            model.config.pasteAutomatically ? ("⏎", "Paste", "粘贴") : ("⏎", "Copy", "复制"),
            model.config.pasteAutomatically ? ("⌥⇧⏎", "Plain", "纯文本") : ("⌥⏎", "Paste", "粘贴"),
            ("⌥P", "Pin", "固定"),
            ("⌃Space", "Preview", "预览"),
        ]
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.primary.opacity(0.035)
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 1)
            HStack(spacing: 10) {
                if let notice = model.notice {
                    HStack(spacing: 7) {
                        Image(systemName: notice.kind == .warning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.system(size: 13, weight: .semibold))
                        Text(notice.text)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(notice.kind == .warning ? Color.orange : Color.accentColor)
                    .transition(.opacity.combined(with: .move(edge: .leading)))
                    Spacer(minLength: 6)
                } else {
                    HintStrip(hints: hints)
                    Spacer(minLength: 6)
                }
                ScreenshotPill()
            }
            .padding(.horizontal, 14)
            .frame(height: Metrics.footerHeight)
            .padding(.top, 1)
        }
        .frame(height: Metrics.footerHeight)
        .animation(.easeOut(duration: 0.18), value: model.notice)
    }
}

// MARK: - Preview

struct PreviewView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let id = model.selectedID, let item = model.item(id) {
            VStack(spacing: 0) {
                PreviewHeader(item: item)
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 1)
                PreviewContent(item: item)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .frame(maxHeight: .infinity)
                PreviewStats(item: item)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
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

    private var typeIcon: String {
        switch item.kind {
        case "image": return item.isScreenshot ? "camera.fill" : "photo.fill"
        case "files": return "folder.fill"
        default: return isURLText(item) ? "link" : "text.alignleft"
        }
    }

    private var typeColor: Color {
        switch item.kind {
        case "image": return Brand.teal
        case "files": return Color.orange
        default: return isURLText(item) ? Brand.teal : Brand.blue
        }
    }

    private var typeLabel: String {
        switch item.kind {
        case "image": return item.isScreenshot ? model.t("Screenshot", "截图") : model.t("Image", "图片")
        case "files": return model.t("Files", "文件")
        default: return model.t("Text", "文本")
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Button {
                model.leavePreview()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").font(.system(size: 11, weight: .bold))
                    Text(model.t("Back", "返回")).font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .frame(height: 27)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
            }
            .buttonStyle(PressableButtonStyle())

            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(typeColor.opacity(0.16))
                Image(systemName: typeIcon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(typeColor)
            }
            .frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 1) {
                Text(primaryLine(item, special: false, lang: model.lang))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    if let icon = appIcon(forBundle: item.sourceBundleId), !item.isScreenshot {
                        Image(nsImage: icon).resizable().interpolation(.high).frame(width: 12, height: 12)
                    }
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            if item.kind == "image" {
                HeaderIconButton(
                    icon: "macwindow.on.rectangle",
                    tint: .secondary,
                    active: false,
                    help: model.t("Pin to desktop", "钉在桌面")
                ) {
                    model.pinImageToDesktop(item: item)
                }
            }
            HeaderIconButton(
                icon: item.pinned ? "pin.fill" : "pin",
                tint: item.pinned ? Color.accentColor : Color.secondary,
                active: item.pinned,
                help: item.pinned ? model.t("Unpin", "取消固定") : model.t("Pin", "固定")
            ) {
                model.togglePin(id: item.id)
            }
            HeaderIconButton(icon: "trash", tint: .secondary, active: false, help: model.t("Delete", "删除")) {
                model.delete(id: item.id)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 54)
    }

    private var subtitle: String {
        var parts: [String] = [typeLabel]
        if let app = item.sourceApp, !app.isEmpty, app != "Screenshot" {
            parts.append(app)
        }
        if item.hasRich { parts.append("RTF/HTML") }
        if item.pinned { parts.append(model.t("Pinned", "已固定")) }
        return parts.joined(separator: "  ·  ")
    }
}

private struct HeaderIconButton: View {
    let icon: String
    let tint: Color
    let active: Bool
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(active || hover ? (active ? Color.accentColor : Color.primary) : tint)
                .frame(width: 28, height: 28)
                .background(
                    Circle().fill(active ? Color.accentColor.opacity(0.14) : Color.primary.opacity(hover ? 0.08 : 0))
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
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.04))
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
            switch item.kind {
            case "image":
                imageContent
            case "files":
                filesContent
            default:
                textContent
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder private var imageContent: some View {
        if let image = model.image(item.id) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .padding(12)
                .shadow(color: Color.black.opacity(0.16), radius: 10, y: 4)
        } else {
            ProgressView()
                .controlSize(.small)
                .task(id: item.id) { model.loadImageIfNeeded(item.id) }
        }
    }

    @ViewBuilder private var textContent: some View {
        let text = item.text ?? ""
        if let color = parseHexColor(text) {
            VStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(nsColor: color))
                    .frame(width: 88, height: 88)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
                    )
                    .shadow(color: Color(nsColor: color).opacity(0.4), radius: 12, y: 5)
                Text(text.trimmingCharacters(in: .whitespacesAndNewlines))
                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                Spacer(minLength: 0)
            }
            .padding(.top, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let display = text.isEmpty ? model.t("(empty)", "（空文本）") : text
            let isShort = display.count < 420 && display.split(separator: "\n").count <= 8
            if isShort {
                VStack {
                    Spacer(minLength: 0)
                    Text(display)
                        .font(.system(size: 15, weight: .regular))
                        .lineSpacing(4)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 22)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 14)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    Text(display)
                        .font(.system(size: 13.5))
                        .lineSpacing(3)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                }
            }
        }
    }

    @ViewBuilder private var filesContent: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(item.filePaths.enumerated()), id: \.offset) { _, path in
                    HStack(spacing: 10) {
                        Image(nsImage: fileIcon(for: path))
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 32, height: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(URL(fileURLWithPath: path).lastPathComponent)
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(1)
                            Text(path)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.primary.opacity(0.045))
                    )
                }
            }
            .padding(10)
        }
    }
}

private struct PreviewStats: View {
    @EnvironmentObject var model: AppModel
    let item: EngineItem

    var body: some View {
        HStack(spacing: 8) {
            StatCell(icon: "clock", title: model.t("Last copied", "最近复制"), value: relativeTime(item.lastCopiedAt, model.lang))
            StatCell(icon: "clock.arrow.circlepath", title: model.t("First copied", "首次复制"), value: relativeTime(item.createdAt, model.lang))
            StatCell(icon: "square.on.square", title: model.t("Copies", "复制次数"), value: "×\(item.copyCount)")
            StatCell(icon: "internaldrive", title: model.t("Size", "大小"), value: humanSize(item.sizeBytes))
        }
    }
}

private struct StatCell: View {
    let icon: String
    let title: String
    let value: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.tertiary)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                Text(value)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.8)
        )
    }
}

private struct PreviewFooter: View {
    @EnvironmentObject var model: AppModel
    let item: EngineItem

    var body: some View {
        let hints: [(String, String, String)] = [
            ("↑↓", "Switch", "切换"),
            ("⌥P", "Pin", "固定"),
            ("⌥⌫", "Delete", "删除"),
            model.config.pasteAutomatically ? ("⌥⇧⏎", "Plain", "纯文本") : ("⌥⏎", "Paste", "粘贴"),
        ]
        ZStack(alignment: .top) {
            Color.primary.opacity(0.035)
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 1)
            HStack(spacing: 10) {
                HintStrip(hints: hints)
                Spacer(minLength: 6)
                Button {
                    model.copyItem(id: item.id, paste: false, plain: false, close: true)
                } label: {
                    HStack(spacing: 5) {
                        Text(model.t("Copy", "复制"))
                            .font(.system(size: 11.5, weight: .semibold))
                        KeyCap(text: "⏎", accent: true)
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 9)
                    .frame(height: 27)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.opacity(0.14)))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 1)
                    )
                }
                .buttonStyle(PressableButtonStyle())
            }
            .padding(.horizontal, 14)
            .frame(height: Metrics.footerHeight)
            .padding(.top, 1)
        }
        .frame(height: Metrics.footerHeight)
    }
}
