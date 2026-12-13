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
    static let shadowRadius: CGFloat = 20
}

enum GlassMaterial: Equatable {
    case clear, frosted

    func blur(dark: Bool) -> UIBlurEffect.Style {
        switch (self, dark) {
        case (.clear, true): return .systemThinMaterialDark
        case (.clear, false): return .systemThinMaterialLight
        case (.frosted, true): return .systemMaterialDark
        case (.frosted, false): return .systemMaterialLight
        }
    }

    func tint(_ style: WorkspaceStyle) -> Color {
        switch self {
        case .clear: return Color.white.opacity(style.dark ? 0.045 : 0.24)
        case .frosted: return style.panel.opacity(style.dark ? 0.32 : 0.42)
        }
    }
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
                    colors: style.dark ? [Color(hex: 0x242830), Color(hex: 0x090A0E)] : [.white, Color(hex: 0xD3D9E3)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [Color(hex: 0xC5D8F3).opacity(style.dark ? 0.16 : 0.54), .clear],
                    center: UnitPoint(x: 0.92, y: 0.06), startRadius: 12, endRadius: proxy.size.width * 0.8
                )
                RadialGradient(
                    colors: [Color(hex: 0xB4C7E4).opacity(style.dark ? 0.12 : 0.42), .clear],
                    center: UnitPoint(x: 0.02, y: 0.96), startRadius: 4, endRadius: proxy.size.width * 0.75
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
                shape.fill(material.tint(style))
            }
            if radius > 0 && !reduceTransparency {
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
                stops: [
                    .init(color: .white.opacity((style.dark ? 0.16 : 0.58) * strength), location: 0),
                    .init(color: .white.opacity((style.dark ? 0.035 : 0.15) * strength), location: 0.52),
                    .init(color: .clear, location: 1)
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ))
            .overlay {
                shape.strokeBorder(LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0.64 * strength), location: 0),
                        .init(color: .white.opacity(0.24 * strength), location: 0.28),
                        .init(color: (style.dark ? Color.white : .black).opacity(0.09 * strength), location: 0.66),
                        .init(color: (style.dark ? Color.white : .black).opacity(0.32 * strength), location: 1)
                    ],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ), lineWidth: 1)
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
            .overlay {
                if !reduceTransparency { GlassReflection(radius: radius, strength: selected ? 0.72 : 0.40) }
            }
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
