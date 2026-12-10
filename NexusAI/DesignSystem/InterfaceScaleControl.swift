import SwiftUI

struct InterfaceScaleControl: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.workspaceStyle) private var style

    private var percent: Int { model.preferences.effectiveInterfaceScale }

    var body: some View {
        VStack(alignment: .leading, spacing: style.metric(3)) {
            HStack {
                Text("Interface Scale").workspaceFont(.subheadline, weight: .semibold)
                Spacer(minLength: 4)
                Text("\(percent)%").workspaceFont(.footnote).monospacedDigit()
                    .accessibilityIdentifier("interfaceScaleValue")
            }
            HStack(spacing: style.metric(4)) {
                GlassIconButton(symbol: "minus", label: "Decrease interface scale", quiet: true) {
                    model.setInterfaceScale(percent - InterfaceScale.step)
                }
                .disabled(percent == InterfaceScale.minimum)
                .accessibilityIdentifier("decreaseInterfaceScale")
                Slider(value: Binding(get: { Double(percent) }, set: { model.setInterfaceScale(Int($0.rounded())) }),
                       in: Double(InterfaceScale.minimum)...Double(InterfaceScale.maximum), step: Double(InterfaceScale.step))
                    .frame(minHeight: 44)
                    .accessibilityLabel("Interface Scale")
                    .accessibilityValue(Text("\(percent)%"))
                    .accessibilityIdentifier("interfaceScaleSlider")
                GlassIconButton(symbol: "plus", label: "Increase interface scale", quiet: true) {
                    model.setInterfaceScale(percent + InterfaceScale.step)
                }
                .disabled(percent == InterfaceScale.maximum)
                .accessibilityIdentifier("increaseInterfaceScale")
            }
        }
    }
}
