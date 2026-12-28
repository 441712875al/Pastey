import AppKit
import SwiftUI

/// macOS 26 及以上使用原生液态玻璃，早期系统使用磨砂材质。
struct GlassBackdrop<S: InsettableShape>: View {
    enum Style { case regular, clear }

    let shape: S
    var style: Style = .regular
    var tint: Color? = nil
    var interactive: Bool = false
    var fallbackFill: Color = Color.primary.opacity(0.06)
    var fallbackStroke: Color = Color.primary.opacity(0.10)
    var fallbackShadow: Color = .clear

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @available(macOS 26.0, *)
    private var resolvedGlass: Glass {
        var glass: Glass = style == .clear ? .clear : .regular
        if interactive { glass = glass.interactive() }
        if let tint { glass = glass.tint(tint) }
        return glass
    }

    @ViewBuilder var body: some View {
        if #available(macOS 26.0, *) {
            if reduceTransparency {
                shape.fill(fallbackFill)
                    .overlay(shape.strokeBorder(fallbackStroke, lineWidth: 1))
            } else {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .glassEffect(resolvedGlass, in: shape)
            }
        } else {
            shape.fill(.ultraThinMaterial)
                .overlay(shape.fill(fallbackFill))
                .overlay(
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.42), fallbackStroke],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
                )
                .shadow(color: fallbackShadow, radius: 8, y: 3)
        }
    }
}

/// 在 macOS 26 及以上用 NSGlassEffectView 绘制窗口背景。
struct GlassEffectBacking: NSViewRepresentable {
    let cornerRadius: CGFloat
    var tint: NSColor? = nil
    var clear = false

    func makeNSView(context: Context) -> NSView {
        if #available(macOS 26.0, *) {
            let view = NSGlassEffectView()
            view.cornerRadius = cornerRadius
            view.style = clear ? .clear : .regular
            view.tintColor = tint
            let content = NSView()
            content.wantsLayer = true
            content.layer?.backgroundColor = NSColor.clear.cgColor
            view.contentView = content
            return view
        }
        return NSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if #available(macOS 26.0, *), let view = nsView as? NSGlassEffectView {
            view.cornerRadius = cornerRadius
            view.style = clear ? .clear : .regular
            view.tintColor = tint
        }
    }
}
