import SwiftUI
import UIKit

enum GlassTokens {
    static let gutter: CGFloat = 18
    static let control: CGFloat = 44
    static let controlRadius: CGFloat = 15
    static let cardRadius: CGFloat = 22
    static let panelRadius: CGFloat = 30
    // Keep motion short and predictable so controls feel responsive without
    // adding latency to the native keyboard, sheet, or loading transitions.
    static let pressMotion = Animation.spring(response: 0.20, dampingFraction: 0.78)
    static let panelMotion = Animation.spring(response: 0.30, dampingFraction: 0.88)
    static let drawerMotion = Animation.spring(response: 0.36, dampingFraction: 0.90)
    static let contentMotion = Animation.easeInOut(duration: 0.22)
    // Compatibility alias for existing glass components during incremental UI work.
    static let shadowRadius: CGFloat = 20
}

enum GlassMaterial: Equatable {
    case clear, frosted

    func blur(dark: Bool) -> UIBlurEffect.Style {
        switch (self, dark) {
        case (.clear, true): return .systemUltraThinMaterialDark
        case (.clear, false): return .systemUltraThinMaterialLight
        case (.frosted, true): return .systemThickMaterialDark
        case (.frosted, false): return .systemThickMaterialLight
        }
    }

    var tint: Double { self == .clear ? 0.12 : 0.20 }
}

struct GlassContour: InsettableShape {
    var radius: CGFloat
    var insetAmount: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: max(0, radius - insetAmount), style: .continuous)
            .path(in: rect.insetBy(dx: insetAmount, dy: insetAmount))
    }

    func inset(by amount: CGFloat) -> GlassContour {
        GlassContour(radius: radius, insetAmount: insetAmount + amount)
    }
}

struct UIVisualEffectViewRepresentable: UIViewRepresentable {
    let style: UIBlurEffect.Style
    let radius: CGFloat

    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView(effect: UIBlurEffect(style: style))
        view.isUserInteractionEnabled = false
        view.layer.cornerCurve = .continuous
        view.clipsToBounds = true
        context.coordinator.style = style
        return view
    }

    func updateUIView(_ view: UIVisualEffectView, context: Context) {
        if context.coordinator.style != style {
            view.effect = UIBlurEffect(style: style)
            context.coordinator.style = style
        }
        view.layer.cornerRadius = radius
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator { var style: UIBlurEffect.Style? }
}

struct GlassBackground: View {
    @Environment(\.workspaceStyle) private var style

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                style.background
                LinearGradient(
                    colors: style.dark ? [Color(hex: 0x242529), Color(hex: 0x0B0B0D)] : [.white, Color(hex: 0xDADBE0)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [.white.opacity(style.dark ? 0.19 : 0.85), .clear],
                    center: UnitPoint(x: 0.89, y: 0.18), startRadius: 12, endRadius: proxy.size.width * 0.8
                )
                RadialGradient(
                    colors: [.white.opacity(style.dark ? 0.09 : 0.75), .clear],
                    center: UnitPoint(x: 0.07, y: 0.84), startRadius: 4, endRadius: proxy.size.width * 0.75
                )
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct GlassSurface: View {
    let material: GlassMaterial
    let radius: CGFloat
    var reflectionStrength: Double? = nil
    @Environment(\.workspaceStyle) private var style
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = GlassContour(radius: radius)
        ZStack {
            if reduceTransparency {
                shape.fill(material == .frosted ? style.drawer : style.elevated)
            } else {
                UIVisualEffectViewRepresentable(style: material.blur(dark: style.dark), radius: radius)
                shape.fill(style.background.opacity(material.tint))
            }
            if radius > 0 {
                GlassReflection(radius: radius, strength: reflectionStrength ?? (material == .clear ? 1 : 0.73))
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

struct GlassReflection: View {
    let radius: CGFloat
    var strength = 1.0
    @Environment(\.workspaceStyle) private var style

    var body: some View {
        let shape = GlassContour(radius: radius)
        shape
            .fill(LinearGradient(
                colors: [.white.opacity((style.dark ? 0.10 : 0.45) * strength), .clear],
                startPoint: .topLeading, endPoint: UnitPoint(x: 0.78, y: 0.76)
            ))
            .overlay {
                shape.strokeBorder(LinearGradient(
                    colors: [.white.opacity(0.35 * strength), .white.opacity(0.08 * strength),
                             (style.dark ? Color.white : .black).opacity(0.17 * strength)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ), lineWidth: 1)
            }
            .overlay {
                shape.inset(by: 1).strokeBorder(.white.opacity(0.055 * strength), lineWidth: 1)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct GlassPanel<Content: View>: View {
    var material: GlassMaterial = .frosted
    var radius: CGFloat? = nil
    @ViewBuilder var content: Content
    @Environment(\.workspaceStyle) private var style

    var body: some View {
        let radius = radius ?? style.panelRadius
        content
            .background {
                ZStack {
                    GlassContour(radius: radius)
                        .fill(.black.opacity(style.dark ? 0.20 : 0.07))
                        .blur(radius: style.metric(GlassTokens.shadowRadius))
                        .offset(y: 9)
                    GlassSurface(material: material, radius: radius)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}

struct GlassCardSurface: View {
    var radius: CGFloat? = nil
    var selected = false
    @Environment(\.workspaceStyle) private var style
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let radius = radius ?? style.cardRadius
        GlassContour(radius: radius)
            .fill(reduceTransparency ? (selected ? style.pressed : style.elevated) :
                (style.dark ? Color.white.opacity(selected ? 0.14 : 0.04) :
                    .white.opacity(selected ? 0.72 : 0.32)))
            .overlay { GlassReflection(radius: radius, strength: selected ? 0.72 : 0.46) }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

struct GlassCard<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.workspaceStyle) private var style
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(.horizontal, style.metric(14))
            .padding(.vertical, style.metric(5))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { GlassCardSurface() }
    }
}
