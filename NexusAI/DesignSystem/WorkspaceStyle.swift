import SwiftUI

struct WorkspaceStyle {
    var dark: Bool
    var scale: CGFloat = 1
    func metric(_ value: CGFloat) -> CGFloat { value * scale }
    func textSize(_ points: CGFloat, minimum: CGFloat) -> CGFloat { max(metric(points), minimum) }
    var gutter: CGFloat { metric(GlassTokens.gutter) }
    var control: CGFloat { max(44, metric(GlassTokens.control)) }
    var controlDiameter: CGFloat { max(28, metric(GlassTokens.control)) }
    var controlRadius: CGFloat { metric(GlassTokens.controlRadius) }
    var panelRadius: CGFloat { metric(GlassTokens.panelRadius) }
    var cardRadius: CGFloat { metric(GlassTokens.cardRadius) }
    var background: Color { Color(hex: dark ? 0x080808 : 0xF9F9FA) }
    var panel: Color { Color(hex: dark ? 0x111114 : 0xFFFFFF) }
    var drawer: Color { Color(hex: dark ? 0x121216 : 0xF4F4F6) }
    var elevated: Color { Color(hex: dark ? 0x1D1D22 : 0xF1F1F4) }
    var text: Color { Color(hex: dark ? 0xF5F5F7 : 0x16161A) }
    var secondary: Color { Color(hex: dark ? 0xACACB5 : 0x595961) }
    var linkText: Color { Color(hex: dark ? 0xAFCBFF : 0x174A91) }
    var errorText: Color { Color(hex: dark ? 0xFFAAA5 : 0x942F27) }
    var composerActions: Color { text.opacity(dark ? 0.065 : 0.055) }
    var pressed: Color { Color(hex: dark ? 0x242429 : 0xE5E5EA) }
}

private struct WorkspaceFont: ViewModifier {
    @Environment(\.workspaceStyle) private var style
    @ScaledMetric private var points: CGFloat
    @ScaledMetric private var minimumPoints: CGFloat
    private let weight: Font.Weight
    private let design: Font.Design

    init(_ textStyle: Font.TextStyle, weight: Font.Weight, design: Font.Design) {
        let sizes: (standard: CGFloat, minimum: CGFloat)
        switch textStyle {
        case .largeTitle: sizes = (34, 20)
        case .title: sizes = (28, 19)
        case .title2: sizes = (22, 17)
        case .title3: sizes = (20, 15)
        case .callout: sizes = (16, 13)
        case .subheadline: sizes = (15, 13)
        case .footnote: sizes = (13, 12)
        case .caption: sizes = (12, 11)
        case .caption2: sizes = (11, 11)
        default: sizes = (17, 14)
        }
        _points = ScaledMetric(wrappedValue: sizes.standard, relativeTo: textStyle)
        _minimumPoints = ScaledMetric(wrappedValue: sizes.minimum, relativeTo: textStyle)
        self.weight = weight
        self.design = design
    }

    func body(content: Content) -> some View {
        content.font(.system(size: style.textSize(points, minimum: minimumPoints), weight: weight, design: design))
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
