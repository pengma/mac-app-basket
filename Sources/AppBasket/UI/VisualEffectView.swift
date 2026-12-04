import SwiftUI
import AppKit

struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode
    var state: NSVisualEffectView.State = .active

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
    }
}

/// Native macOS 26/27 Liquid Glass surface with graceful fallback for macOS 14–15.
struct LiquidGlassSurface: View {
    enum Style {
        case regular
        case clear
    }

    var cornerRadius: CGFloat = 16
    var style: Style = .regular
    var tintColor: NSColor? = nil
    var isInteractive: Bool = false

    var body: some View {
        if #available(macOS 26.0, *) {
            LiquidGlassNSView(
                cornerRadius: cornerRadius,
                style: style,
                tintColor: tintColor,
                isInteractive: isInteractive
            )
        } else {
            ZStack {
                VisualEffectView(
                    material: style == .regular ? .hudWindow : .popover,
                    blendingMode: .withinWindow
                )
                Color.white.opacity(style == .regular ? 0.16 : 0.12)
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.white.opacity(0.28), lineWidth: 0.9)
            )
        }
    }
}

@available(macOS 26.0, *)
private struct LiquidGlassNSView: NSViewRepresentable {
    var cornerRadius: CGFloat
    var style: LiquidGlassSurface.Style
    var tintColor: NSColor?
    var isInteractive: Bool

    func makeNSView(context: Context) -> NSGlassEffectView {
        let view = NSGlassEffectView()
        configure(view)
        return view
    }

    func updateNSView(_ nsView: NSGlassEffectView, context: Context) {
        configure(nsView)
    }

    private func configure(_ view: NSGlassEffectView) {
        view.cornerRadius = cornerRadius
        view.style = (style == .regular) ? .regular : .clear
        view.tintColor = tintColor
        if #available(macOS 27.0, *) {
            view.effectIsInteractive = isInteractive
        }
    }
}
