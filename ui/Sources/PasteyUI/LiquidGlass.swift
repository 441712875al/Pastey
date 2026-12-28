import AppKit
import SwiftUI

/// Native Liquid Glass surface on macOS 26+, with a layered frosted fallback
/// for older systems so the panel keeps the same translucent look.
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

/// Embeds an AppKit NSGlassEffectView as a window background on macOS 26+.
struct GlassEffectBacking: NSViewRepresentable {
    let cornerRadius: CGFloat
    var tint: NSColor? = nil
    var clear = false
    var interactive = false

    func makeNSView(context: Context) -> NSView {
        if #available(macOS 26.0, *) {
            let view = NSGlassEffectView()
            view.cornerRadius = cornerRadius
            view.style = clear ? .clear : .regular
            view.tintColor = tint
            if #available(macOS 27.0, *) {
                view.effectIsInteractive = interactive
            }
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
            if #available(macOS 27.0, *) {
                view.effectIsInteractive = interactive
            }
        }
    }
}
