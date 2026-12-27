import AppKit
import SwiftUI

struct EditorActions {
    let save: () -> Void
    let pin: () -> Void
    let copy: () -> Void
    let cancel: () -> Void
}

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
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.35), radius: 10, y: 3)

            EditorToolbar(model: model, actions: actions)
                .frame(height: 44)
        }
        .padding(12)
        .frame(width: windowWidth, height: windowHeight, alignment: .center)
        .background(WindowSurface(material: material, role: .editor))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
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
        HStack(spacing: 4) {
            ForEach(EditorTool.allCases) { tool in
                EditorToolButton(tool: tool, model: model, selected: model.tool == tool) {
                    model.selectTool(tool)
                }
            }

            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(width: 1, height: 22)
                .padding(.horizontal, 4)

            Button {
                showStyle.toggle()
            } label: {
                StyleButtonLabel(model: model)
            }
            .buttonStyle(PressableButtonStyle())
            .help(model.t("Color and stroke", "颜色与粗细"))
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
                help: model.t("Save to file (⌘S)", "保存到文件 (⌘S)"),
                enabled: true
            ) {
                model.commitEditingText()
                actions.save()
            }

            Button {
                model.commitEditingText()
                actions.pin()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 11, weight: .semibold))
                    Text(model.t("Pin", "贴图"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .fixedSize()
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.10))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                )
            }
            .buttonStyle(PressableButtonStyle())
            .help(model.t("Pin on top of all windows", "钉在最顶层"))

            EditorIconButton(
                icon: "xmark",
                help: model.t("Cancel (Esc)", "取消 (Esc)"),
                enabled: true
            ) {
                model.commitEditingText()
                actions.cancel()
            }

            Button {
                model.commitEditingText()
                actions.copy()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                    Text(model.t("Done", "完成"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .fixedSize()
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.accentColor)
                )
            }
            .buttonStyle(PressableButtonStyle())
            .help(model.t("Copy and finish (⏎)", "复制并完成 (⏎)"))
            .padding(.leading, 2)
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.065))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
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
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(selected ? Color.white : Color.white.opacity(0.78))
                .frame(width: 32, height: 32)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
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
            ZStack {
                Circle()
                    .strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5)
                    .frame(width: 16, height: 16)
                Circle()
                    .fill(Color(nsColor: model.color))
                    .frame(width: 10, height: 10)
            }
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.55))
        }
        .frame(width: 32, height: 32)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.white.opacity(hover ? 0.10 : 0.0))
        )
        .onHover { hover = $0 }
    }
}

private struct EditorStylePopover: View {
    @ObservedObject var model: EditorModel

    private let columns = Array(repeating: GridItem(.fixed(30), spacing: 8), count: 4)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.t("Color", "颜色"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(EditorPalette.colors.indices, id: \.self) { index in
                    Button {
                        model.selectColor(index)
                    } label: {
                        ZStack {
                            Circle()
                                .fill(Color(nsColor: EditorPalette.colors[index]))
                                .frame(width: 22, height: 22)
                                .overlay(
                                    Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8)
                                )
                            if model.colorIndex == index {
                                Circle()
                                    .strokeBorder(Color.white, lineWidth: 2)
                                    .frame(width: 29, height: 29)
                            }
                        }
                        .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                }
            }

            Rectangle()
                .fill(Color.white.opacity(0.10))
                .frame(height: 1)

            Text(model.t("Stroke & text size", "粗细与字号"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach(EditorPalette.lineWidths.indices, id: \.self) { index in
                    let labels = model.lang == .zh ? ["细", "中", "粗"] : ["Thin", "Medium", "Bold"]
                    Button {
                        model.selectLineWidth(index)
                    } label: {
                        VStack(spacing: 5) {
                            ZStack {
                                Capsule()
                                    .fill(Color.white)
                                    .frame(width: 20, height: [1.5, 3.0, 5.0][index])
                            }
                            .frame(width: 30, height: 14)
                            Text(labels[index])
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .frame(width: 48, height: 40)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(model.lineWidthIndex == index ? Color.accentColor.opacity(0.85) : Color.white.opacity(0.06))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            Text(model.t("Shortcuts: 1–6 tools · ⌘Z undo · ⌘S save · ⏎ done", "快捷键：1–6 切换工具 · ⌘Z 撤销 · ⌘S 保存 · ⏎ 完成"))
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 202)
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
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.white.opacity(enabled ? 0.82 : 0.30))
                .frame(width: 32, height: 32)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(enabled && hover ? 0.10 : 0.0))
                )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hover = $0 }
        .help(help)
    }
}
