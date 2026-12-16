import SwiftUI

struct InterfaceScaleControl: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.workspaceStyle) private var style

    private var percent: Int { model.preferences.effectiveInterfaceScale }

    var body: some View {
        VStack(alignment: .leading, spacing: style.metric(5)) {
            GlassValueLabel(
                title: Text("Interface Scale").workspaceFont(.subheadline, weight: .semibold),
                value: Text("\(percent)%").workspaceFont(.subheadline, weight: .medium)
                    .monospacedDigit()
                    .foregroundStyle(style.secondary)
                    .accessibilityIdentifier("interfaceScaleValue")
            )
            HStack(spacing: style.metric(6)) {
                GlassIconButton(symbol: "minus", label: "Decrease interface scale", quiet: false) {
                    model.setInterfaceScale(percent - InterfaceScale.step)
                }
                .disabled(percent == InterfaceScale.minimum)
                .accessibilityIdentifier("decreaseInterfaceScale")
                Slider(value: Binding(get: { Double(percent) }, set: { model.setInterfaceScale(Int($0.rounded())) }),
                       in: Double(InterfaceScale.minimum)...Double(InterfaceScale.maximum), step: Double(InterfaceScale.step))
                    .frame(minHeight: style.control)
                    .accessibilityLabel("Interface Scale")
                    .accessibilityValue(Text("\(percent)%"))
                    .accessibilityIdentifier("interfaceScaleSlider")
                GlassIconButton(symbol: "plus", label: "Increase interface scale", quiet: false) {
                    model.setInterfaceScale(percent + InterfaceScale.step)
                }
                .disabled(percent == InterfaceScale.maximum)
                .accessibilityIdentifier("increaseInterfaceScale")
            }
        }
    }
}
