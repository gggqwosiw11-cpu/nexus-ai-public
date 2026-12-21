import SwiftUI

struct ModelSelector: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspaceStyle) private var style
    @State private var provider: ProviderID?
    @State private var showCustom: Bool?
    @State private var query = ""
    @State private var showProviderSettings = false
    @State private var showVPSSettings = false
    @State private var accountModels: [String] = []
    @State private var modelError: String?
    @State private var loadingModels = false

    private var vpsChoices: [String] {
        ["auto"] + (currentProvider == .gemini ? ["Fast", "Thinking", "Pro"] : accountModels)
    }

    private func loadVPSModels() async {
        guard currentProviderUsesVPS, currentProvider == .openAI, model.vpsConfigured else { return }
        loadingModels = true
        modelError = nil
        accountModels = []
        defer { loadingModels = false }
        do {
            guard let config = try VPSConnection.load() else { throw VPSFailure.setup }
            let names = try await VPSClient(config).modelNames()
            if !Task.isCancelled { accountModels = names }
        } catch {
            if !Task.isCancelled { modelError = error.localizedDescription }
        }
    }

    private var currentProvider: ProviderID { provider ?? model.draftProvider }
    private var selectingCustom: Bool { showCustom ?? (model.draftCustomProvider != nil) }
    private var currentProviderUsesVPS: Bool { model.usesVPS && currentProvider == model.draftProvider }
    private func key(_ option: AIModel) -> String {
        "\(option.provider.rawValue)/api/\(option.id)"
    }

    private var canChooseRoute: Bool { currentProvider == .openAI || currentProvider == .gemini }

    private var routeBinding: Binding<String> {
        Binding(get: {
            guard currentProvider == model.draftProvider else { return "" }
            if currentProviderUsesVPS { return "vps" }
            return model.draftHybridRoute == nil && !model.usesChatGPTPlan && !model.billingMismatch ? "api" : ""
        }, set: chooseRoute)
    }

    private func chooseRoute(_ route: String) {
        guard canChooseRoute, model.activeGeneration == nil else { return }
        if route == "vps" {
            guard !currentProviderUsesVPS else { return }
            model.selectModel(provider: currentProvider, id: "auto", route: .vps)
        } else if route == "api" {
            model.selectDirectModel(provider: currentProvider)
        }
    }

    private func providerTitle(_ provider: ProviderID) -> String {
        provider == .openAI ? "ChatGPT" : provider.name
    }

    private func favorite(_ option: AIModel) -> Bool {
        model.preferences.favoriteModels?.contains(key(option)) == true
    }

    private func choices(for provider: ProviderID) -> [AIModel] {
        let recent = model.conversations.filter { $0.provider == provider && $0.hybridRoute == nil }.prefix(10).map(\.model)
        return model.catalog(for: provider, openAIBilling: .apiKey).filter {
            matches($0.name) || matches($0.id) || matches(provider.name) || matches(providerTitle(provider))
        }.sorted { lhs, rhs in
            if favorite(lhs) != favorite(rhs) { return favorite(lhs) }
            return (recent.firstIndex(of: lhs.id) ?? Int.max) < (recent.firstIndex(of: rhs.id) ?? Int.max)
        }
    }

    var body: some View {
        GlassSheet(title: Text("Models")) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    GlassTextField(symbol: "magnifyingglass") {
                        TextField("Search all models", text: $query, prompt: Text("Search all models").foregroundColor(style.secondary))
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    if query.isEmpty {
                        GlassSegmentedControl(title: "Provider", selection: Binding(
                            get: { currentProvider }, set: { provider = $0; showCustom = false }
                        ), options: ProviderID.allCases.map { GlassChoice(id: $0, label: Text(providerTitle($0))) })
                        GlassActionRow(title: "Custom Providers", symbol: "server.rack") { showCustom = true }
                            .accessibilityAddTraits(selectingCustom ? .isSelected : [])
                        if selectingCustom { customModels } else { models }
                    } else {
                        let providers = ProviderID.allCases.filter { !choices(for: $0).isEmpty }
                        ForEach(providers) { provider in
                            HStack {
                                Text(providerTitle(provider)).workspaceFont(.subheadline, weight: .semibold)
                                Spacer()
                                Text("API")
                                    .workspaceFont(.caption).foregroundStyle(style.secondary)
                            }
                            ForEach(choices(for: provider)) { option in modelRow(option) }
                        }
                        if providers.isEmpty && !model.customProviders.contains(where: {
                            $0.enabled && (matches($0.name) || $0.models.contains { matches($0.id) })
                        }) { Text("No matching models").foregroundStyle(style.secondary) }
                        customModels
                    }
                }
                .padding(.horizontal, style.gutter)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .sheet(isPresented: $showProviderSettings) { SettingsView(model: model) }
        .sheet(isPresented: $showVPSSettings) { VPSSettingsView(model: model) }
        .workspaceErrors(model, enabled: !showProviderSettings && !showVPSSettings)
    }

    private var models: some View {
        VStack(alignment: .leading, spacing: 10) {
            if canChooseRoute {
                GlassSegmentedControl(title: "Route", selection: routeBinding, options: [
                    .init(id: "api", label: Text("API")),
                    .init(id: "vps", label: Text("VPS"))
                ])
                .disabled(model.activeGeneration != nil)
                .accessibilityIdentifier("modelRoute")
            }
            if currentProviderUsesVPS {
                if model.vpsConfigured {
                    GlassCard {
                        Label("\(providerTitle(currentProvider)) · VPS", systemImage: "server.rack")
                            .workspaceFont(.subheadline, weight: .medium)
                            .padding(.vertical, 12)
                    }
                    .accessibilityIdentifier("vpsRouteReady")
                } else {
                    GlassCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("\(providerTitle(currentProvider)) through your VPS")
                                .workspaceFont(.subheadline, weight: .semibold)
                            Text("Connect your VPS to send messages with your \(providerTitle(currentProvider)) account.")
                                .workspaceFont(.caption).foregroundStyle(style.secondary)
                            GlassButton(title: "Set up VPS", symbol: "server.rack") { showVPSSettings = true }
                                .accessibilityIdentifier("setupVPSFromModels")
                        }
                        .padding(.vertical, 10)
                    }
                }
                ForEach(vpsChoices, id: \.self) { option in
                    routeRow(option == "auto" ? String(localized: "Default model") : option,
                             detail: "\(providerTitle(currentProvider)) · VPS", symbol: "cpu",
                             selected: model.draftModel == option) {
                        model.selectModel(provider: currentProvider, id: option, route: .vps)
                        dismiss()
                    }
                    .disabled(model.activeGeneration != nil)
                    .accessibilityIdentifier("vps-model-\(option)")
                }
                if currentProvider == .openAI && model.vpsConfigured {
                    if loadingModels { ProgressView() }
                    if let modelError {
                        Text(modelError).workspaceFont(.footnote).foregroundStyle(style.secondary)
                        GlassButton(title: "Retry", symbol: "arrow.clockwise") { Task { await loadVPSModels() } }
                    }
                }
                Text("Available modes depend on your web subscription.")
                    .task(id: model.vpsConfigured && currentProvider == .openAI) { await loadVPSModels() }
                    .workspaceFont(.footnote).foregroundStyle(style.secondary)
            } else {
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
                ForEach(ExternalDestination.allCases.filter { $0.provider == currentProvider && currentProvider == .anthropic && matches($0.name) }) { destination in
                    routeRow(destination.name, detail: "Subscription / Official App", symbol: "arrow.up.right.square",
                             selected: model.draftHybridRoute == .official(destination)) {
                        model.selectModel(provider: destination.provider, id: destination.rawValue, route: .official(destination))
                        dismiss()
                    }
                    .accessibilityIdentifier("official-option-\(destination.rawValue)")
                }
                let choices = self.choices(for: currentProvider)
                if choices.isEmpty {
                    GlassCard {
                        VStack(alignment: .leading, spacing: 12) {
                            (query.isEmpty ? Text("No models available") : Text("No matching models"))
                                .workspaceFont(.subheadline).foregroundStyle(style.secondary)
                            if !model.connectedKeys.contains(currentProvider) {
                                GlassButton(title: "Provider settings", symbol: "gearshape") { showProviderSettings = true }
                            }
                        }
                        .padding(.vertical, 12)
                    }
                } else {
                    LazyVStack(spacing: 8) {
                        let generators = choices.filter(\.isImageGenerationModel)
                        if !generators.isEmpty {
                            Menu {
                                ForEach(generators) { option in
                                    Button(option.name) {
                                        model.selectDirectModel(provider: option.provider, id: option.id)
                                        dismiss()
                                    }
                                }
                            } label: {
                                Label("Create or edit images", systemImage: "photo.badge.plus")
                                    .workspaceFont(.subheadline, weight: .semibold)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            }
                            .disabled(model.activeGeneration != nil)
                        }
                        ForEach(choices) { model in modelRow(model) }
                    }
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
        let selected = model.draftHybridRoute == nil && !model.usesChatGPTPlan && !model.billingMismatch &&
            model.draftProvider == option.provider && model.draftModel == option.id
        return HStack(spacing: 4) {
            Button {
                model.selectDirectModel(provider: option.provider, id: option.id)
                dismiss()
            } label: {
                HStack(spacing: 8) {
                    ModelDetails(model: option)
                    Spacer(minLength: 0)
                    if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("model-option-\(option.id)")
            GlassIconButton(symbol: favorite(option) ? "star.fill" : "star",
                            label: favorite(option) ? "Remove from favorites" : "Add to favorites", quiet: true) {
                model.toggleFavorite(key(option))
            }
        }
        .padding(.leading, 16).padding(.trailing, 4).padding(.vertical, 12)
        .foregroundStyle(style.text)
        .background { GlassCardSurface(selected: selected) }
        .buttonStyle(GlassPress())
    }

    private var billingLabel: Text {
        return currentProviderUsesVPS ? Text("VPS") : Text("API")
    }

    private var customModels: some View {
        VStack(alignment: .leading, spacing: 10) {
            let available = model.customProviders.filter(\.enabled)
            if available.isEmpty && query.isEmpty {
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
        case .openAI: return Text("ChatGPT")
        case .anthropic: return Text("Claude")
        case .gemini: return Text("Gemini")
        }
    }

    private var selectedModel: Text {
        if model.usesVPS { return model.draftModel == "auto" ? Text("VPS") : Text("VPS · \(model.draftModel)") }
        if model.officialDestination != nil { return Text("Official App") }
        if let selected = model.model { return Text(verbatim: selected.name) }
        return Text("Select model")
    }

    private var billingLabel: Text {
        if model.usesVPS { return Text("VPS") }
        if model.officialDestination != nil { return Text("Subscription / Official App") }
        if case .custom = model.draftHybridRoute {
            return model.draftCustomProvider?.enabled == true ? Text("Custom API · API billing") : Text("Custom API unavailable")
        }
        switch model.draftProvider {
        case .openAI: return Text("ChatGPT · API")
        case .anthropic: return Text("Claude · API")
        case .gemini: return Text("Gemini · API")
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: style.metric(6)) {
                Text("\(providerName) · \(selectedModel)")
                    .workspaceFont(.body, weight: .medium)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("headerModelName")
                Image(systemName: "chevron.down")
                    .font(.system(size: style.textSize(10, minimum: 10), weight: .semibold))
                    .fixedSize()
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, style.metric(12))
            .padding(.vertical, style.metric(5))
            .background { GlassSurface(material: .clear, radius: 22, reflectionStrength: 0.62) }
            .frame(minHeight: style.control, alignment: .leading)
            .contentShape(GlassContour(radius: 22))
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
    @Environment(\.workspaceStyle) private var style

    var body: some View {
        Image(systemName: glyph)
            .font(.system(size: style.metric(16), weight: .medium))
            .foregroundStyle(style.text)
            .frame(width: style.metric(34), height: style.metric(34))
            .background { GlassCardSurface(radius: 11, selected: true) }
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
        if model.isImageGenerationModel { Label("Creates images", systemImage: "photo.badge.plus") }
        if model.vision { Label("Vision", systemImage: "photo") }
        if model.streaming { Label("Streaming", systemImage: "waveform") }
        if model.tools { Label("Tools", systemImage: "wrench") }
        if let limit = model.contextLimit { Text("\(limit.formatted()) context tokens") }
    }
}
