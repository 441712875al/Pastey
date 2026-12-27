import AppKit
import Carbon.HIToolbox
import SwiftUI

extension ShortcutAction {
    func title(_ lang: UiLang) -> String {
        switch self {
        case .history: return tr(lang, "Toggle clipboard history", "打开或关闭剪贴板历史")
        case .screenshot: return tr(lang, "Quick screenshot", "快捷截图")
        }
    }
}

struct ShortcutRecorder: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var monitor: Any?
    @State private var error: String?

    let action: ShortcutAction

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(action.title(model.lang), systemImage: "keyboard")
                .font(.title3.weight(.semibold))
            VStack(spacing: 8) {
                Text(model.t("Press a key combination", "请按下要使用的快捷键"))
                    .font(.headline)
                Text(model.t("Include ⌘, ⌃ or ⌥. Press Esc to cancel.", "请包含 ⌘、⌃ 或 ⌥。按 Esc 取消。"))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 84)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(model.t("Disable shortcut", "停用快捷键")) { save("") }
                Spacer()
                Button(model.t("Cancel", "取消")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 408)
        .onAppear {
            model.recordShortcut = { save($0.serialized) }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                if event.keyCode == kVK_Escape {
                    dismiss()
                } else if !event.isARepeat {
                    if let shortcut = Shortcut(event: event) {
                        save(shortcut.serialized)
                    } else {
                        error = model.t("Use a letter, number or supported key with ⌘, ⌃ or ⌥.", "请搭配 ⌘、⌃ 或 ⌥ 使用字母、数字或受支持的按键。")
                    }
                }
                return nil
            }
        }
        .onDisappear {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            model.recordShortcut = nil
        }
    }

    private func save(_ value: String) {
        error = model.setShortcut(action, to: value)
        if error == nil { dismiss() }
    }
}
