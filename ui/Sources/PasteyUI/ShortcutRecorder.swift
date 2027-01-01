import AppKit
import Carbon.HIToolbox
import SwiftUI

extension ShortcutAction {
    func title(_ lang: UiLang) -> String {
        switch self {
        case .history: return tr(lang, "Toggle clipboard history", "打开 / 关闭剪贴板历史")
        case .screenshot: return tr(lang, "Quick screenshot", "快捷截图")
        }
    }
}

/// 原生 macOS 风格行内快捷键录制按钮：点击即原地录制，支持一键清除停用与 Esc 取消，无需弹出模态窗口。
struct InlineShortcutRecorder: View {
    @EnvironmentObject var model: AppModel
    let action: ShortcutAction
    @Binding var activeRecording: ShortcutAction?

    @State private var monitor: Any?

    private var isRecording: Bool {
        activeRecording == action
    }

    private var rawValue: String {
        model.config[keyPath: action.keyPath]
    }

    private var isConflict: Bool {
        !isRecording && !rawValue.isEmpty && model.activeShortcut(action) == nil
    }

    private var displayLabel: String {
        if isRecording {
            return model.t("Type Shortcut…", "按下快捷键…")
        }
        if let active = model.activeShortcut(action) {
            return active.label
        }
        if rawValue.isEmpty {
            return model.t("Record Shortcut", "点击录制")
        }
        if let parsed = Shortcut(rawValue) {
            return "\(parsed.label) · \(model.t("In Use", "已占用"))"
        }
        return model.t("Unavailable", "不可用")
    }

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if isRecording {
                    stopRecording()
                } else {
                    startRecording()
                }
            } label: {
                Text(displayLabel)
                    .font(.system(size: 12, weight: .medium, design: (isRecording || isConflict) ? .default : .monospaced))
                    .foregroundStyle(
                        isRecording
                            ? Color.accentColor
                            : (isConflict ? Color.orange : (rawValue.isEmpty ? Color.secondary : Color.primary))
                    )
                    .padding(.horizontal, 10)
                    .frame(minWidth: 108, minHeight: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isRecording ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                isRecording ? Color.accentColor : Color(nsColor: .separatorColor),
                                lineWidth: isRecording ? 1.5 : 0.8
                            )
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(action.title(model.lang))
            .accessibilityValue(displayLabel)

            if !rawValue.isEmpty && !isRecording {
                Button {
                    save("")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help(model.t("Disable shortcut", "停用此快捷键"))
                .accessibilityLabel(model.t("Disable shortcut", "停用此快捷键"))
            }
        }
        .onChange(of: activeRecording) { _, current in
            if current != action {
                teardownMonitor()
            }
        }
        .onDisappear {
            if isRecording {
                stopRecording()
            } else {
                teardownMonitor()
            }
        }
    }

    private func startRecording() {
        activeRecording = action
        model.recordShortcut = { shortcut in
            save(shortcut.serialized)
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard activeRecording == action else { return event }
            if event.keyCode == kVK_Escape {
                stopRecording()
                return nil
            }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let hasCommandMod = !flags.intersection([.command, .control, .option]).isEmpty
            // 录制态下按无修饰退格键直接清除快捷键。
            if !hasCommandMod && (event.keyCode == kVK_Delete || event.keyCode == kVK_ForwardDelete) {
                save("")
                return nil
            }
            if !event.isARepeat {
                if let shortcut = Shortcut(event: event) {
                    save(shortcut.serialized)
                } else {
                    model.setNotice(
                        model.t("Include ⌘, ⌃ or ⌥ in global shortcuts", "全局快捷键请包含 ⌘、⌃ 或 ⌥"),
                        kind: .warning,
                        duration: 3
                    )
                }
            }
            return nil
        }
    }

    private func stopRecording() {
        teardownMonitor()
        if activeRecording == action {
            activeRecording = nil
        }
    }

    private func teardownMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        if activeRecording == action || activeRecording == nil {
            model.recordShortcut = nil
        }
    }

    private func save(_ value: String) {
        if let err = model.setShortcut(action, to: value) {
            model.setNotice(err, kind: .warning, duration: 3.5)
        } else {
            stopRecording()
        }
    }
}
