import SwiftUI

/// Liquid Glass on iPadOS 26+, with a frosted-material fallback on older versions.
/// Settings > Glass picks Clear (most see-through), Regular, or Solid (no glass: the cheapest
/// on battery). Battery Saver makes it Solid.
extension View {
    func glassBackground<S: Shape>(_ shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(FolioGlass(shape: shape, tint: tint, interactive: interactive, bar: false))
    }

    /// Glass for the editor's floating bars.
    func clearGlass<S: Shape>(_ shape: S) -> some View {
        modifier(FolioGlass(shape: shape, tint: nil, interactive: false, bar: true))
    }
}

private struct FolioGlass<S: Shape>: ViewModifier {
    @ObservedObject private var power = Power.shared
    let shape: S
    let tint: Color?
    let interactive: Bool
    /// The editor's bars (sit over white paper, so they get a light shade to keep icons readable).
    let bar: Bool

    func body(content: Content) -> some View {
        let style = power.effectiveGlass
        if style == .solid {
            content.background {
                ZStack {
                    shape.fill(Color(.secondarySystemBackground))
                    if let tint { shape.fill(tint.opacity(0.9)) }
                    shape.stroke(Color.primary.opacity(0.12), lineWidth: 0.5)
                }
                .compositingGroup()
                .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
            }
        } else if #available(iOS 26.0, *) {
            content.glassEffect(makeGlass(style: style), in: shape)
        } else {
            content.background {
                ZStack {
                    shape.fill(bar || style == .clear ? Material.ultraThinMaterial : Material.regularMaterial)
                    if let tint { shape.fill(tint.opacity(0.85)) }
                    shape.stroke(Color.primary.opacity(bar ? 0.14 : 0.08), lineWidth: 0.5)
                }
            }
            .shadow(color: .black.opacity(bar ? 0.08 : 0.12), radius: bar ? 8 : 10, x: 0, y: bar ? 3 : 4)
        }
    }

    @available(iOS 26.0, *)
    private func makeGlass(style: GlassStyle) -> Glass {
        var g: Glass = style == .clear ? .clear : .regular
        if let tint {
            g = g.tint(tint)
        } else if bar && style == .clear {
            // A faint white so dark icons stay readable on busy pages.
            g = g.tint(Color.white.opacity(0.12))
        }
        // Only buttons that ask for it react to touch; plain bars stay still.
        if interactive { g = g.interactive() }
        return g
    }
}

/// Groups glass shapes so they blend and morph together on iPadOS 26+.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat
    var content: Content
    @ObservedObject private var power = Power.shared

    init(spacing: CGFloat = 12, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        if #available(iOS 26.0, *), power.effectiveGlass != .solid {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}
