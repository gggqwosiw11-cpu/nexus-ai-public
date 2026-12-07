import SwiftUI

struct WorkspaceStyle {
    var dark: Bool
    var scale: CGFloat = 1
    func metric(_ value: CGFloat) -> CGFloat { value * scale }
    var gutter: CGFloat { metric(GlassTokens.gutter) }
    var control: CGFloat { max(44, metric(GlassTokens.control)) }
    var controlRadius: CGFloat { metric(GlassTokens.controlRadius) }
    var panelRadius: CGFloat { metric(GlassTokens.panelRadius) }
    var cardRadius: CGFloat { metric(GlassTokens.cardRadius) }
    var background: Color { Color(hex: dark ? 0x080808 : 0xF9F9FA) }
    var panel: Color { Color(hex: dark ? 0x111114 : 0xFFFFFF) }
    var drawer: Color { Color(hex: dark ? 0x121216 : 0xF4F4F6) }
    var elevated: Color { Color(hex: dark ? 0x1D1D22 : 0xF1F1F4) }
    var text: Color { Color(hex: dark ? 0xF5F5F7 : 0x16161A) }
    var secondary: Color { Color(hex: dark ? 0xACACB5 : 0x595961) }
    var pressed: Color { Color(hex: dark ? 0x242429 : 0xE5E5EA) }
}

private struct WorkspaceFont: ViewModifier {
    @Environment(\.workspaceStyle) private var style
    @ScaledMetric private var points: CGFloat
    private let weight: Font.Weight
    private let design: Font.Design

    init(_ textStyle: Font.TextStyle, weight: Font.Weight, design: Font.Design) {
        let size: CGFloat
        switch textStyle {
        case .largeTitle: size = 34
        case .title: size = 28
        case .title2: size = 22
        case .title3: size = 20
        case .callout: size = 16
        case .subheadline: size = 15
        case .footnote: size = 13
        case .caption: size = 12
        case .caption2: size = 11
        default: size = 17
        }
        _points = ScaledMetric(wrappedValue: size, relativeTo: textStyle)
        self.weight = weight
        self.design = design
    }

    func body(content: Content) -> some View {
        content.font(.system(size: style.metric(points), weight: weight, design: design))
    }
}

extension View {
    func workspaceFont(_ textStyle: Font.TextStyle, weight: Font.Weight? = nil,
                       design: Font.Design = .default) -> some View {
        modifier(WorkspaceFont(textStyle, weight: weight ?? (textStyle == .headline ? .semibold : .regular), design: design))
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 255) / 255,
            green: Double((hex >> 8) & 255) / 255,
            blue: Double(hex & 255) / 255
        )
    }
}

private struct WorkspaceStyleKey: EnvironmentKey {
    static let defaultValue = WorkspaceStyle(dark: true)
}

extension EnvironmentValues {
    var workspaceStyle: WorkspaceStyle {
        get { self[WorkspaceStyleKey.self] }
        set { self[WorkspaceStyleKey.self] = newValue }
    }
}

struct NexusMark: View {
    let size: CGFloat

    var body: some View {
        ZStack {
            Diamond().strokeBorder(.secondary, lineWidth: size * 0.042)
                .offset(x: size * 0.15, y: -size * 0.07)
            Diamond().strokeBorder(.primary, lineWidth: size * 0.042)
                .offset(x: -size * 0.13, y: size * 0.07)
        }
            .frame(width: size * 0.80, height: size * 0.80)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

private struct Diamond: InsettableShape {
    var insetAmount: CGFloat = 0
    func path(in rect: CGRect) -> Path {
        let rect = rect.insetBy(dx: insetAmount, dy: insetAmount)
        return Path { path in
            path.addLines([
                CGPoint(x: rect.midX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.midY),
                CGPoint(x: rect.midX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.midY)
            ])
            path.closeSubpath()
        }
    }
    func inset(by amount: CGFloat) -> Diamond { Diamond(insetAmount: insetAmount + amount) }
}
