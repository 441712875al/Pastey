import AppKit
import SwiftUI

struct EditorActions {
    let save: () -> Void
    let pin: () -> Void
    let copy: () -> Void
    let cancel: () -> Void
}

/// 截图标注窗口视图：采用贴合 macOS 原生截图 HUD 浮动工具条的紧凑深色视觉风格。
struct ScreenshotEditorView: View {
    @ObservedObject var model: EditorModel
    let actions: EditorActions
    let material: WindowMaterial

    var body: some View {
        VStack(spacing: 10) {
            EditorCanvasRepresentable(model: model)
                .frame(width: model.displaySize.width, height: model.displaySize.height)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                )
                .shadow(color: Color.black.opacity(0.28), radius: 8, y: 2)

            EditorToolbar(model: model, actions: actions)
                .frame(height: 44)
        }
        .padding(12)
        .frame(width: windowWidth, height: windowHeight, alignment: .center)
        .background(WindowSurface(material: material, role: .editor))
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
        )
        .environment(\.colorScheme, .dark)
    }

    var windowWidth: CGFloat { max(model.displaySize.width + 24, 512) }
    var windowHeight: CGFloat { model.displaySize.height + 12 + 10 + 44 + 12 }
}

private struct EditorToolbar: View {
    @ObservedObject var model: EditorModel
    let actions: EditorActions
    @State private var showStyle = false

    var body: some View {
        HStack(spacing: 3) {
            HStack(spacing: 2) {
                ForEach(EditorTool.allCases) { tool in
                    EditorToolButton(tool: tool, model: model, selected: model.tool == tool) {
                        model.selectTool(tool)
                    }
                }
            }

            Divider()
                .frame(height: 18)
                .padding(.horizontal, 5)

            Button {
                showStyle.toggle()
            } label: {
                StyleButtonLabel(model: model)
            }
            .buttonStyle(PressableButtonStyle())
            .help(model.t("Color & Stroke", "颜色与线条粗细"))
            .popover(isPresented: $showStyle, arrowEdge: .bottom) {
                EditorStylePopover(model: model)
            }

            EditorIconButton(
                icon: "arrow.uturn.backward",
                help: model.t("Undo (⌘Z)", "撤销 (⌘Z)"),
                enabled: model.canUndo || model.isEditingText
            ) {
                model.undo()
            }

            Spacer(minLength: 8)

            EditorIconButton(
                icon: "square.and.arrow.down",
                help: model.t("Save as PNG (⌘S)", "保存为 PNG (⌘S)"),
                enabled: true
            ) {
                model.commitEditingText()
                actions.save()
            }

            Button {
                model.commitEditingText()
                actions.pin()
            } label: {
                Label(model.t("Pin", "贴图"), systemImage: "pin")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .help(model.t("Pin on top of windows", "贴在所有窗口上方"))

            Button {
                model.commitEditingText()
                actions.cancel()
            } label: {
                Text(model.t("Cancel", "取消"))
                    .font(.system(size: 12, weight: .regular))
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .help(model.t("Cancel (Esc)", "取消 (Esc)"))

            Button {
                model.commitEditingText()
                actions.copy()
            } label: {
                Label(model.t("Done", "完成"), systemImage: "checkmark")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .help(model.t("Copy to clipboard (⏎)", "复制到剪贴板 (⏎)"))
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.black.opacity(0.24))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
        )
    }
}

private struct EditorToolButton: View {
    let tool: EditorTool
    @ObservedObject var model: EditorModel
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: tool.icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(selected ? Color.white : Color.white.opacity(0.80))
                .frame(width: 30, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(selected ? Color.accentColor : Color.white.opacity(hover ? 0.10 : 0.0))
                )
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(tool.title(model.lang))
    }
}

private struct StyleButtonLabel: View {
    @ObservedObject var model: EditorModel
    @State private var hover = false

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(Color(nsColor: model.color))
                .frame(width: 13, height: 13)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.85), lineWidth: 1.2))
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.6))
        }
        .padding(.horizontal, 6)
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.white.opacity(hover ? 0.10 : 0.0))
        )
        .onHover { hover = $0 }
    }
}

private struct EditorStylePopover: View {
    @ObservedObject var model: EditorModel

    private let columns = Array(repeating: GridItem(.fixed(28), spacing: 8), count: 4)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.t("Color", "标注颜色"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(EditorPalette.colors.indices, id: \.self) { index in
                    Button {
                        model.selectColor(index)
                    } label: {
                        ZStack {
                            Circle()
                                .fill(Color(nsColor: EditorPalette.colors[index]))
                                .frame(width: 20, height: 20)
                                .overlay(
                                    Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.8)
                                )
                            if model.colorIndex == index {
                                Circle()
                                    .strokeBorder(Color.white, lineWidth: 1.8)
                                    .frame(width: 26, height: 26)
                            }
                        }
                        .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()

            Text(model.t("Stroke & Text Size", "线条与字号"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Picker(
                "",
                selection: Binding(
                    get: { model.lineWidthIndex },
                    set: { model.selectLineWidth($0) }
                )
            ) {
                Text(model.t("Thin", "细")).tag(0)
                Text(model.t("Medium", "中")).tag(1)
                Text(model.t("Bold", "粗")).tag(2)
            }
            .labelsHidden()
            .pickerStyle(.segmented)

            Text(model.t("1–6 tools · ⌘Z undo · ⌘S save · ⏎ done", "1–6 切工具 · ⌘Z 撤销 · ⌘S 保存 · ⏎ 完成"))
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(width: 196)
        .environment(\.colorScheme, .dark)
    }
}

private struct EditorIconButton: View {
    let icon: String
    let help: String
    let enabled: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.white.opacity(enabled ? 0.85 : 0.30))
                .frame(width: 30, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white.opacity(enabled && hover ? 0.10 : 0.0))
                )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hover = $0 }
        .help(help)
    }
}
