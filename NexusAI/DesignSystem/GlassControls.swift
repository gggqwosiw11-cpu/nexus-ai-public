import SwiftUI

extension View {
    func compactControlLabel() -> some View {
        lineLimit(1).minimumScaleFactor(0.82).truncationMode(.tail)
    }
}

struct GlassPress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .brightness(configuration.isPressed ? 0.12 : 0)
            .opacity(enabled ? 1 : 0.63)
            .animation(reduceMotion ? nil : GlassTokens.pressMotion, value: configuration.isPressed)
    }
}

struct GlassIconButton: View {
    let symbol: String
    let label: LocalizedStringKey
    var filled = false
    var quiet = false
    var visualDiameter: CGFloat? = nil
    var action: () -> Void
    @Environment(\.workspaceStyle) private var style

    var body: some View {
        let diameter = visualDiameter ?? style.controlDiameter
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: style.textSize(quiet ? 14 : 16, minimum: 12), weight: .semibold))
                .frame(width: diameter, height: diameter)
                .foregroundStyle(filled ? style.background : style.text)
                .background {
                    if filled { Circle().fill(style.text) }
                    else if !quiet { GlassCardSurface(radius: diameter / 2) }
                }
                .frame(width: style.control, height: style.control)
                .contentShape(Rectangle())
        }
        .buttonStyle(GlassPress())
        .accessibilityLabel(label)
    }
}

struct GlassButton: View {
    let title: LocalizedStringKey
    let symbol: String
    var prominent = false
    var action: () -> Void
    @Environment(\.workspaceStyle) private var style

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .workspaceFont(.subheadline, weight: .semibold)
                .compactControlLabel()
                .padding(.horizontal, max(8, style.metric(14)))
                .frame(minWidth: style.control, minHeight: style.control)
                .background {
                    if prominent { GlassContour(radius: style.controlRadius).fill(style.text) }
                    else { GlassCardSurface(radius: style.controlRadius) }
                }
                .foregroundStyle(prominent ? style.background : style.text)
                .contentShape(GlassContour(radius: style.controlRadius))
        }
        .buttonStyle(GlassPress())
    }
}

struct GlassTextField<Content: View>: View {
    var symbol: String? = nil
    @ViewBuilder var content: Content
    @Environment(\.workspaceStyle) private var style

    var body: some View {
        HStack(spacing: 10) {
            if let symbol { Image(systemName: symbol).foregroundStyle(style.secondary).accessibilityHidden(true) }
            content.textFieldStyle(.plain)
        }
        .workspaceFont(.subheadline)
        .padding(.horizontal, 13)
        .frame(minHeight: style.control)
        .background { GlassCardSurface(radius: style.controlRadius) }
    }
}

struct GlassToggle: View {
    let title: LocalizedStringKey
    @Binding var isOn: Bool
    @Environment(\.workspaceStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : GlassTokens.contentMotion) { isOn.toggle() }
        } label: {
            HStack(spacing: 12) {
                Text(title).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule().fill(isOn ? style.text : style.pressed)
                    Capsule().strokeBorder(style.text.opacity(isOn ? 0.12 : 0.22))
                    Circle()
                        .fill(isOn ? style.background : style.text)
                        .frame(width: 20, height: 20)
                        .padding(4)
                }
                .frame(width: 49, height: 28)
                .accessibilityHidden(true)
            }
            .frame(minHeight: style.control)
            .contentShape(Rectangle())
        }
        .buttonStyle(GlassPress())
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? Text("On") : Text("Off"))
    }
}

struct GlassChoice<Value: Hashable>: Identifiable {
    let id: Value
    let label: Text
}

/// Keep the value visible when a long title or Dynamic Type leaves no room beside it.
struct GlassValueLabel<Title: View, Value: View>: View {
    let title: Title
    let value: Value
    @Environment(\.workspaceStyle) private var style

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                title.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: style.metric(10))
                value.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: style.metric(3)) {
                title.multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                value.multilineTextAlignment(.trailing)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .lineLimit(3)
            .truncationMode(.middle)
            .padding(.vertical, style.metric(5))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct GlassSelector<Value: Hashable>: View {
    let title: LocalizedStringKey
    @Binding var selection: Value
    let options: [GlassChoice<Value>]
    @State private var expanded = false
    @Environment(\.workspaceStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            Button {
                setExpanded(!expanded)
            } label: {
                HStack(spacing: 12) {
                    GlassValueLabel(
                        title: Text(title),
                        value: (options.first(where: { $0.id == selection })?.label ?? Text(""))
                            .foregroundStyle(style.secondary)
                    )
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .workspaceFont(.caption2, weight: .semibold).foregroundStyle(style.secondary)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: style.control)
                .contentShape(Rectangle())
            }
            .buttonStyle(GlassPress())
            .accessibilityLabel(title)
            .accessibilityValue(options.first(where: { $0.id == selection })?.label ?? Text(""))
            if expanded {
                VStack(spacing: 0) {
                    ForEach(options) { option in
                        Button {
                            selection = option.id
                            setExpanded(false)
                        } label: {
                            HStack {
                                option.label.multilineTextAlignment(.leading)
                                    .lineLimit(3).truncationMode(.middle)
                                Spacer()
                                if option.id == selection { Image(systemName: "checkmark").accessibilityHidden(true) }
                            }
                            .frame(minHeight: style.control)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(GlassPress())
                        .accessibilityAddTraits(option.id == selection ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 12)
                .background { GlassCardSurface(radius: style.controlRadius) }
                .padding(.bottom, 8)
                .transition(reduceMotion ? .identity : .opacity)
            }
        }
        .workspaceFont(.subheadline)
    }

    private func setExpanded(_ value: Bool) {
        withAnimation(reduceMotion ? nil : GlassTokens.contentMotion) { expanded = value }
    }
}

struct GlassSegmentedControl<Value: Hashable>: View {
    let title: LocalizedStringKey
    @Binding var selection: Value
    let options: [GlassChoice<Value>]
    @Environment(\.workspaceStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 3) { buttons(idealWidth: true) }
            VStack(spacing: 3) { buttons(idealWidth: false) }
        }
        .padding(4)
        .background { GlassSurface(material: .clear, radius: style.cardRadius) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    @ViewBuilder private func buttons(idealWidth: Bool) -> some View {
        ForEach(options) { option in
            Button {
                withAnimation(reduceMotion ? nil : GlassTokens.contentMotion) { selection = option.id }
            } label: {
                option.label.workspaceFont(.subheadline, weight: .semibold)
                    .compactControlLabel()
                    .padding(.horizontal, 9)
                    .fixedSize(horizontal: idealWidth, vertical: false)
                    .frame(maxWidth: .infinity, minHeight: style.control)
                    .foregroundStyle(option.id == selection ? style.background : style.text)
                    .background {
                        if option.id == selection {
                            GlassContour(radius: style.controlRadius).fill(style.text)
                        }
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(GlassPress())
            .accessibilityAddTraits(option.id == selection ? .isSelected : [])
        }
    }
}

struct GlassNavigationBar<Leading: View, Trailing: View>: View {
    let title: Text
    var titleLines = 1
    @Environment(\.workspaceStyle) private var style
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            leading.frame(minWidth: style.control, alignment: .leading)
            title
                .workspaceFont(.headline, weight: .semibold)
                .lineLimit(titleLines)
                .minimumScaleFactor(0.82)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, titleLines > 1 ? 4 : 0)
                .accessibilityAddTraits(.isHeader)
            trailing.frame(minWidth: style.control, alignment: .trailing)
        }
        .padding(5)
        .background { GlassSurface(material: .clear, radius: style.panelRadius) }
    }
}

struct GlassSheet<Content: View>: View {
    let title: Text
    var dismissLabel: LocalizedStringKey = "Done"
    var fixedNavigation = false
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspaceStyle) private var style

    var body: some View {
        transparentPresentation(
            ZStack {
                // On iOS 16.4+ the clear presentation lets the blur sample the actual chat.
                if #unavailable(iOS 16.4) { GlassBackground() }
                GlassSurface(material: .frosted, radius: 0).ignoresSafeArea()
                if fixedNavigation {
                    VStack(spacing: 0) {
                        navigation
                        content
                    }
                } else {
                    content.safeAreaInset(edge: .top, spacing: 0) { navigation }
                }
            }
            .foregroundStyle(style.text)
            .tint(style.text)
            .environment(\.colorScheme, style.dark ? .dark : .light)
        )
    }

    private var navigation: some View {
        GlassNavigationBar(title: title, titleLines: fixedNavigation ? 2 : 1) {
            GlassIconButton(symbol: "xmark", label: dismissLabel) { dismiss() }
        } trailing: {
            Color.clear.frame(width: style.control, height: 1).accessibilityHidden(true)
        }
        .frame(maxWidth: fixedNavigation ? GlassSettingsMetrics.contentWidth : .infinity)
        .padding(.horizontal, style.gutter)
        .padding(.top, 14)
        .padding(.bottom, 9)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func transparentPresentation<Body: View>(_ body: Body) -> some View {
        if #available(iOS 16.4, *) {
            body.presentationBackground(.clear)
        } else {
            body
        }
    }
}

private enum GlassSettingsMetrics {
    static let contentWidth: CGFloat = 560
}

/// Keeps Settings forms and their scroll viewport aligned under the same glass navigation.
struct GlassSettingsPage<Content: View>: View {
    let title: Text
    let scrollID: String
    var spacing: CGFloat = 21
    @ViewBuilder var content: Content
    @Environment(\.workspaceStyle) private var style

    var body: some View {
        GlassSheet(title: title, fixedNavigation: true) {
            ScrollView {
                VStack(alignment: .leading, spacing: style.metric(spacing)) { content }
                    .frame(maxWidth: GlassSettingsMetrics.contentWidth)
                    .padding(.horizontal, style.gutter)
                    .workspaceFont(.subheadline)
                    .padding(.top, style.metric(9))
                    .padding(.bottom, style.metric(25))
                    .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .accessibilityIdentifier(scrollID)
        }
    }
}

struct GlassSection<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var content: Content
    @Environment(\.workspaceStyle) private var style

    var body: some View {
        VStack(alignment: .leading, spacing: style.metric(7)) {
            Text(title)
                .tracking(0.4)
                .workspaceFont(.caption, weight: .semibold)
                .foregroundStyle(style.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, style.metric(14))
                .accessibilityAddTraits(.isHeader)
            GlassCard { content }
        }
    }
}

struct GlassContextMenu<Content: View>: View {
    let title: Text
    @ViewBuilder var content: Content
    @Environment(\.workspaceStyle) private var style

    var body: some View {
        GlassSheet(title: title, dismissLabel: "Cancel") {
            ScrollView {
                GlassPanel(material: .clear, radius: style.cardRadius) {
                    VStack(alignment: .leading, spacing: 0) { content }
                        .padding(.horizontal, 14)
                }
                .padding(.horizontal, style.gutter)
                .padding(.vertical, 12)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct GlassActionRow: View {
    let title: LocalizedStringKey
    let symbol: String
    var destructive = false
    var wrapsTitle = false
    let action: () -> Void
    @Environment(\.workspaceStyle) private var style

    var body: some View {
        Button(role: destructive ? .destructive : nil, action: action) {
            HStack(spacing: 11) {
                Image(systemName: symbol).frame(width: 21).accessibilityHidden(true)
                if wrapsTitle {
                    Text(title).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, style.metric(4))
                        .layoutPriority(1)
                } else {
                    Text(title).compactControlLabel().layoutPriority(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").workspaceFont(.caption2, weight: .semibold).accessibilityHidden(true)
            }
            .workspaceFont(.subheadline, weight: .medium)
            .foregroundStyle(destructive ? style.errorText : style.text)
            .frame(minHeight: style.control)
            .contentShape(Rectangle())
        }
        .buttonStyle(GlassPress())
    }
}
