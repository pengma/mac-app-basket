import SwiftUI
import AppKit

struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode
    var state: NSVisualEffectView.State = .active
    var appearanceName: NSAppearance.Name? = nil

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        configure(view)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        configure(nsView)
    }

    private func configure(_ view: NSVisualEffectView) {
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        if let appearanceName {
            view.appearance = NSAppearance(named: appearanceName)
        } else {
            view.appearance = nil
        }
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
    var appearanceName: NSAppearance.Name? = nil

    var body: some View {
        if #available(macOS 26.0, *) {
            LiquidGlassNSView(
                cornerRadius: cornerRadius,
                style: style,
                tintColor: tintColor,
                isInteractive: isInteractive,
                appearanceName: appearanceName
            )
        } else {
            ZStack {
                VisualEffectView(
                    material: style == .regular ? .hudWindow : .popover,
                    blendingMode: .withinWindow,
                    appearanceName: appearanceName
                )
                Color.white.opacity(style == .regular ? 0.14 : 0.10)
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.white.opacity(0.24), lineWidth: 0.9)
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
    var appearanceName: NSAppearance.Name?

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
        if let appearanceName {
            view.appearance = NSAppearance(named: appearanceName)
        } else {
            view.appearance = nil
        }
        if #available(macOS 27.0, *) {
            view.effectIsInteractive = isInteractive
        }
    }
}
