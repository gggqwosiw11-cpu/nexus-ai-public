import SwiftUI

struct ModelSelector: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspaceStyle) private var style
    @State private var provider: ProviderID?
    @State private var showCustom: Bool?
    @State private var query = ""
    @State private var showProviderSettings = false

    private var currentProvider: ProviderID { provider ?? model.draftProvider }
    private var selectingCustom: Bool { showCustom ?? (model.draftCustomProvider != nil) }
    private var selectingChatGPTPlan: Bool { currentProvider == .openAI && model.openAIBilling == .chatGPTPlan }
    private var choices: [AIModel] {
        let all = model.catalog(for: currentProvider)
        return query.isEmpty ? all : all.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        GlassSheet(title: Text("Models")) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    GlassSegmentedControl(title: "Provider", selection: Binding(
                        get: { currentProvider }, set: { provider = $0; showCustom = false }
                    ), options: ProviderID.allCases.map { GlassChoice(id: $0, label: Text($0.name)) })
                    GlassActionRow(title: "Custom Providers", symbol: "server.rack") { showCustom = true }
                        .accessibilityAddTraits(selectingCustom ? .isSelected : [])
                    GlassTextField(symbol: "magnifyingglass") {
                        TextField("Search models", text: $query, prompt: Text("Search models").foregroundColor(style.secondary))
                            .autocorrectionDisabled()
                    }
                    if selectingCustom { customModels } else { models }
                }
                .padding(.horizontal, style.gutter)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .sheet(isPresented: $showProviderSettings) { SettingsView(model: model) }
        .workspaceErrors(model, enabled: !showProviderSettings)
    }

    private var models: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    providerHeading.fixedSize()
                    Spacer(minLength: 4)
                    billingLabel.workspaceFont(.caption).foregroundStyle(style.secondary).fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    providerHeading
                    billingLabel.workspaceFont(.caption).foregroundStyle(style.secondary).compactControlLabel()
                }
            }
            .padding(.horizontal, 4)
            ForEach(ExternalDestination.allCases.filter { $0.provider == currentProvider && matches($0.name) }) { destination in
                routeRow(destination.name, detail: "Subscription / Official App", symbol: "arrow.up.right.square",
                         selected: model.draftHybridRoute == .official(destination)) {
                    model.selectModel(provider: destination.provider, id: destination.rawValue, route: .official(destination))
                    dismiss()
                }
                .accessibilityIdentifier("official-option-\(destination.rawValue)")
            }
            if choices.isEmpty {
                GlassCard {
                    VStack(alignment: .leading, spacing: 12) {
                        (query.isEmpty ? Text("No models available") : Text("No matching models"))
                            .workspaceFont(.subheadline).foregroundStyle(style.secondary)
                        if selectingChatGPTPlan || !model.connectedKeys.contains(currentProvider) {
                            GlassButton(title: "Provider settings", symbol: "gearshape") { showProviderSettings = true }
                        }
                    }
                    .padding(.vertical, 12)
                }
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(choices) { model in modelRow(model) }
                }
            }
        }
    }

    private var providerHeading: some View {
        HStack(spacing: 8) {
            ProviderBadge(provider: currentProvider)
            Text(currentProvider == .gemini ? "Google Gemini" : currentProvider.name)
                .workspaceFont(.subheadline, weight: .semibold)
                .compactControlLabel()
        }
    }

    private func modelRow(_ option: AIModel) -> some View {
        let selected = model.draftHybridRoute == nil && !model.billingMismatch && model.draftProvider == currentProvider && model.draftModel == option.id
        return Button {
            model.selectModel(provider: currentProvider, id: option.id)
            dismiss()
        } label: {
            HStack(alignment: .top, spacing: 9) {
                ModelDetails(model: option)
                Spacer(minLength: 4)
                if selected { Image(systemName: "checkmark.circle.fill").accessibilityHidden(true) }
            }
            .padding(13)
            .foregroundStyle(style.text)
            .background { GlassCardSurface(selected: selected) }
            .contentShape(GlassContour(radius: style.cardRadius))
        }
        .buttonStyle(GlassPress())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("model-option-\(option.id)")
    }

    private var billingLabel: Text {
        if selectingChatGPTPlan { return Text("ChatGPT plan") }
        return Text("Native API")
    }

    private var customModels: some View {
        VStack(alignment: .leading, spacing: 10) {
            let available = model.customProviders.filter(\.enabled)
            if available.isEmpty {
                GlassButton(title: "Provider settings", symbol: "gearshape") { showProviderSettings = true }
            }
            ForEach(available) { provider in
                let choices = provider.models.filter { matches($0.id) || matches(provider.name) }
                if !choices.isEmpty {
                    Text(provider.name).workspaceFont(.subheadline, weight: .semibold).padding(.top, 6)
                    ForEach(choices.sorted { lhs, rhs in
                        if lhs.id == provider.defaultModel { return rhs.id != provider.defaultModel }
                        if rhs.id == provider.defaultModel { return false }
                        return lhs.id.localizedStandardCompare(rhs.id) == .orderedAscending
                    }) { option in
                        routeRow(option.id, detail: option.id == provider.defaultModel ? "Custom API · Default model" : "Custom API",
                                 symbol: "server.rack", selected: model.draftHybridRoute == .custom(provider.id) && model.draftModel == option.id) {
                            model.selectModel(provider: .openAI, id: option.id, route: .custom(provider.id), name: provider.name)
                            dismiss()
                        }
                    }
                }
            }
        }
    }

    private func matches(_ text: String) -> Bool { query.isEmpty || text.localizedCaseInsensitiveContains(query) }

    private func routeRow(_ name: String, detail: LocalizedStringKey, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: symbol).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).workspaceFont(.subheadline, weight: .semibold).compactControlLabel()
                    Text(detail).workspaceFont(.caption).foregroundStyle(style.secondary).compactControlLabel()
                }
                Spacer()
                if selected { Image(systemName: "checkmark.circle.fill").accessibilityHidden(true) }
            }
            .padding(13).frame(minHeight: 44)
            .background { GlassCardSurface(selected: selected) }
            .contentShape(GlassContour(radius: style.cardRadius))
        }
        .buttonStyle(GlassPress())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct HeaderModelSelector: View {
    @ObservedObject var model: WorkspaceModel
    let action: () -> Void
    @Environment(\.workspaceStyle) private var style

    private var providerName: Text {
        if model.draftCustomProvider != nil { return Text(verbatim: model.draftProviderName) }
        switch model.draftProvider {
        case .openAI: return Text("OpenAI")
        case .anthropic: return Text("Claude")
        case .gemini: return Text("Gemini")
        }
    }

    private var selectedModel: Text {
        if model.officialDestination != nil { return Text("Official App") }
        if let selected = model.model { return Text(verbatim: selected.name) }
        return Text("Select model")
    }

    private var billingLabel: Text {
        if model.officialDestination != nil { return Text("Subscription / Official App") }
        if case .custom = model.draftHybridRoute {
            return model.draftCustomProvider?.enabled == true ? Text("Custom API · API billing") : Text("Custom API unavailable")
        }
        if model.billingMismatch {
            return model.usesChatGPTPlan ? Text("ChatGPT plan · select an API model")
                : Text("OpenAI API key · select a plan model")
        }
        if model.usesChatGPTPlan {
            return model.canUseChatGPTPlan ? Text("Using ChatGPT plan") : Text("ChatGPT plan unavailable")
        }
        switch model.draftProvider {
        case .openAI: return Text("OpenAI API key · API billing")
        case .anthropic: return Text("Anthropic API key")
        case .gemini: return Text("Gemini API key")
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: style.metric(6)) {
                ProviderBadge(provider: model.draftProvider, custom: model.draftCustomProvider != nil, compact: true)
                    .fixedSize()
                Text("\(providerName) · \(selectedModel)")
                    .workspaceFont(.footnote, weight: .semibold)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("headerModelName")
                Image(systemName: "chevron.down")
                    .font(.system(size: style.textSize(10, minimum: 10), weight: .semibold))
                    .fixedSize()
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, style.metric(9))
            .frame(minHeight: 44)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(GlassContour(radius: style.controlRadius))
            .background { GlassCardSurface(radius: style.controlRadius, selected: true) }
        }
        .buttonStyle(GlassPress())
        .accessibilityIdentifier("modelSelector")
        .accessibilityLabel(Text("\(Text(verbatim: model.draftProviderName)), \(selectedModel)"))
        .accessibilityHint(billingLabel)
        .disabled(model.activeGeneration != nil)
    }
}

struct ProviderBadge: View {
    let provider: ProviderID
    var custom = false
    var compact = false
    @Environment(\.workspaceStyle) private var style

    var body: some View {
        Image(systemName: glyph)
            .font(.system(size: compact ? style.textSize(14, minimum: 11) : style.metric(16), weight: .medium))
            .foregroundStyle(style.text)
            .frame(width: compact ? nil : style.metric(34), height: compact ? nil : style.metric(34))
            .background { if !compact { GlassCardSurface(radius: 11, selected: true) } }
            .accessibilityHidden(true)
    }

    private var glyph: String {
        if custom { return "server.rack" }
        switch provider {
        case .openAI: return "circle.hexagongrid"
        case .anthropic: return "asterisk"
        case .gemini: return "sparkle"
        }
    }
}

struct ModelDetails: View {
    let model: AIModel
    @Environment(\.workspaceStyle) private var style

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.name).workspaceFont(.subheadline, weight: .semibold).compactControlLabel()
            Text(model.summary).workspaceFont(.caption).foregroundStyle(style.secondary).lineLimit(3)
            ViewThatFits(in: .horizontal) {
                HStack { capabilities }
                VStack(alignment: .leading) { capabilities }
            }
            .workspaceFont(.caption2, design: .monospaced)
            .foregroundStyle(style.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var capabilities: some View {
        if model.vision { Label("Vision", systemImage: "photo") }
        if model.streaming { Label("Streaming", systemImage: "waveform") }
        if model.tools { Label("Tools", systemImage: "wrench") }
        if let limit = model.contextLimit { Text("\(limit.formatted()) context tokens") }
    }
}
