import AppKit
import SwiftUI

/// 原生 macOS 轻量平面键帽徽章，用于底部状态栏与设置页快捷键说明。
struct KeyCap: View {
    let text: String
    var prominent: Bool = false

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium, design: .rounded))
            .foregroundStyle(prominent ? Color.primary : Color.secondary)
            .padding(.horizontal, 5)
            .frame(minWidth: 19, minHeight: 17)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.primary.opacity(prominent ? 0.10 : 0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5)
            )
    }
}

/// 轻量按压缩放按钮样式。
struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.72 : 1.0)
    }
}
