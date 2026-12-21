import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw WorkspaceError.invalidArchive }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct SettingsView: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.workspaceStyle) private var style
    @State private var document: BackupDocument?
    @State private var exporting = false
    @State private var importing = false
    @State private var clearHistory = false
    @State private var provider: ProviderID?
    @State private var custom: CustomProvider?
    @State private var showLicenses = false
    @State private var showVPSSettings = false
    @State private var storageBytes: Int64?

    var body: some View {
        GlassSettingsPage(title: Text("Settings"), scrollID: "settingsContent") {
            appearanceSection
            generalSection
            providerSection
            vpsSection
            GlassSection(title: "Chat defaults") { GenerationControls(settings: binding(\.chat)) }
            storageSection
            aboutSection
        }
        .sheet(item: $provider) { ProviderSettingsView(provider: $0, model: model) }
        .sheet(item: $custom) { CustomProviderEditor(model: model, original: $0) }
        .sheet(isPresented: $showVPSSettings) { VPSSettingsView(model: model) }
        .sheet(isPresented: $showLicenses) { licensesSheet }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: "Nexus Workspace") {
            if case .failure(let error) = $0 { model.report(error) }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let file = try result.get()
                let scoped = file.startAccessingSecurityScopedResource()
                defer { if scoped { file.stopAccessingSecurityScopedResource() } }
                let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= WorkspaceRepository.maximumArchiveSize else { throw WorkspaceError.fileTooLarge }
                model.importArchive(try Data(contentsOf: file, options: .mappedIfSafe))
            } catch { model.report(error) }
        }
        .confirmationDialog("Clear all conversation history?", isPresented: $clearHistory, titleVisibility: .visible) {
            Button("Clear history", role: .destructive) { model.clearHistory() }
        }
        .task(id: model.conversations.map(\.modified)) {
            let directory = model.repository.directory
            storageBytes = await Task.detached(priority: .utility) { Self.diskUsage(in: directory) }.value
        }
        .workspaceErrors(model, enabled: provider == nil && custom == nil && !showLicenses && !showVPSSettings)
    }

    private var appearanceSection: some View {
        GlassSection(title: "Appearance") {
            GlassSelector(title: "Appearance", selection: binding(\.appearance), options: [
                .init(id: .dark, label: Text("Dark")), .init(id: .light, label: Text("Light")), .init(id: .system, label: Text("System"))
            ])
            GlassDivider()
            InterfaceScaleControl(model: model).padding(.vertical, style.metric(8))
        }
    }

    private var generalSection: some View {
        GlassSection(title: "General") {
            GlassSelector(title: "Language", selection: binding(\.language), options: [
                .init(id: "system", label: Text("System")), .init(id: "en", label: Text("English")), .init(id: "es", label: Text("Español"))
            ])
            GlassDivider()
            GlassToggle(title: "Haptics", isOn: binding(\.haptics)).workspaceFont(.subheadline)
            GlassDivider()
            GlassSelector(title: "Default provider", selection: defaultProvider, options: defaultProviderChoices)
                .accessibilityIdentifier("defaultChatProvider")
            GlassDivider()
            if model.preferences.defaultChatProvider == .chatGPTVPS {
                detail("Default model", value: String(localized: "Automatic (VPS)"))
                if !model.vpsConfigured {
                    Text("Connect Personal VPS before sending from this route.")
                        .workspaceFont(.caption)
                        .foregroundStyle(style.secondary)
                        .padding(.bottom, style.metric(6))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                GlassSelector(title: "Default model", selection: defaultModel, options: modelChoices)
            }
        }
    }

    private var providerSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            GlassSection(title: "Providers") {
                ForEach(ProviderID.allCases) { choice in
                    Button { provider = choice } label: {
                        HStack(spacing: style.metric(10)) {
                            ProviderBadge(provider: choice).frame(width: style.metric(32))
                            GlassValueLabel(
                                title: Text(choice.name).workspaceFont(.subheadline, weight: .semibold),
                                value: providerStatus(choice).workspaceFont(.caption).foregroundStyle(style.secondary)
                            )
                            Image(systemName: "chevron.right").workspaceFont(.caption2, weight: .semibold)
                                .frame(width: style.metric(12))
                                .foregroundStyle(style.secondary).accessibilityHidden(true)
                        }
                        .frame(minHeight: style.control)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(GlassPress())
                    .accessibilityIdentifier("provider-\(choice.rawValue)")
                    if choice != ProviderID.allCases.last { GlassDivider() }
                }
                GlassDivider()
                ForEach(model.customProviders) { value in
                    Button { custom = value } label: {
                        HStack(spacing: style.metric(10)) {
                            Image(systemName: "server.rack")
                                .frame(width: style.metric(32)).accessibilityHidden(true)
                            GlassValueLabel(
                                title: Text(value.name).workspaceFont(.subheadline, weight: .semibold),
                                value: customStatus(value).workspaceFont(.caption).foregroundStyle(style.secondary)
                            )
                            Image(systemName: "chevron.right").workspaceFont(.caption2, weight: .semibold)
                                .frame(width: style.metric(12))
                                .foregroundStyle(style.secondary).accessibilityHidden(true)
                        }.frame(minHeight: style.control).contentShape(Rectangle())
                    }.buttonStyle(GlassPress())
                    GlassDivider()
                }
                GlassActionRow(title: "Add Custom Provider", symbol: "plus", wrapsTitle: true) { custom = CustomProvider() }
            }
            Text("API usage is billed separately by each provider.")
                .workspaceFont(.caption).foregroundStyle(style.secondary).padding(.horizontal, style.metric(14))
        }
    }

    private var vpsSection: some View {
        GlassSection(title: "Personal VPS") {
            Text(model.vpsConfigured ? "VPS configured · Test connection" : "Connect your own VPS to use ChatGPT and Gemini through your web accounts.")
                .workspaceFont(.subheadline)
                .foregroundStyle(style.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, style.metric(8))
                .frame(maxWidth: .infinity, alignment: .leading)
            GlassDivider()
            GlassActionRow(title: model.vpsConfigured ? "VPS connection" : "Set up VPS", symbol: "server.rack", wrapsTitle: true) {
                showVPSSettings = true
            }
            .accessibilityIdentifier("openVPSSettings")
        }
    }

    private func customStatus(_ value: CustomProvider) -> Text {
        if !value.enabled { return Text("Disabled") }
        guard let test = value.lastTest else { return Text("Unverified") }
        return test.succeeded ? Text("Verified") : Text("Test failed")
    }

    private var storageSection: some View {
        GlassSection(title: "Storage") {
            detail("Database", value: "Core Data / SQLite")
            GlassDivider()
            detail("Conversations", value: model.conversations.count.formatted())
            GlassDivider()
            detail("Storage usage", value: storageBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—")
            GlassDivider()
            GlassActionRow(title: "Export workspace", symbol: "square.and.arrow.up", wrapsTitle: true) {
                do { document = BackupDocument(data: try model.repository.export()); exporting = true }
                catch { model.report(error) }
            }
            GlassDivider()
            GlassActionRow(title: "Import workspace", symbol: "square.and.arrow.down", wrapsTitle: true) { importing = true }
            GlassDivider()
            GlassActionRow(title: "Clear history", symbol: "trash", destructive: true, wrapsTitle: true) { clearHistory = true }
                .disabled(model.activeGeneration != nil)
        }
    }

    private var aboutSection: some View {
        GlassSection(title: "About") {
            detail("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
            GlassDivider()
            detail("Build", value: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1")
            GlassDivider()
            GlassActionRow(title: "Credits and licenses", symbol: "doc.text", wrapsTitle: true) { showLicenses = true }
        }
    }

    private var licensesSheet: some View {
        GlassSettingsPage(title: Text("Credits and licenses"), scrollID: "licensesSettingsContent") {
            GlassCard {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Nexus AI").workspaceFont(.headline)
                    Text("Workspace references: Google Antigravity and OpenCode.")
                    Text(licenseText).textSelection(.enabled).workspaceFont(.footnote)
                }
                .padding(.vertical, 12)
            }
        }
    }

    private var licenseText: String {
        guard let url = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt"),
              let content = try? String(contentsOf: url, encoding: .utf8) else { return "SwiftStreamingMarkdown · MIT" }
        return content
    }

    private var defaultProviderChoices: [GlassChoice<DefaultChatProvider>] {
        ProviderID.allCases.map { GlassChoice(id: .native($0), label: Text($0.name)) }
            + [GlassChoice(id: .chatGPTVPS, label: Text("ChatGPT · VPS"))]
    }

    private var defaultProvider: Binding<DefaultChatProvider> {
        Binding(get: { model.preferences.defaultChatProvider }, set: model.setDefaultChatProvider)
    }

    private var defaultModel: Binding<String> {
        Binding(get: { model.preferences.model }, set: model.setDefaultChatModel)
    }

    private var modelChoices: [GlassChoice<String>] {
        let models = model.catalog(for: model.preferences.provider)
        var choices = [GlassChoice(id: "", label: Text("First available"))]
        let selected = model.preferences.model
        if !selected.isEmpty && !models.contains(where: { $0.id == selected }) {
            choices.append(GlassChoice(id: selected, label: Text(selected)))
        }
        return choices + models.map { GlassChoice(id: $0.id, label: Text($0.name)) }
    }

    private func binding<Value>(_ key: WritableKeyPath<Preferences, Value>) -> Binding<Value> {
        Binding(get: { model.preferences[keyPath: key] }, set: { value in
            var updated = model.preferences
            updated[keyPath: key] = value
            model.updatePreferences(updated)
        })
    }

    private func detail(_ title: LocalizedStringKey, value: String) -> some View {
        GlassValueLabel(title: Text(title), value: Text(value).monospacedDigit().foregroundStyle(style.secondary))
            .workspaceFont(.subheadline)
            .frame(minHeight: style.control)
            .accessibilityElement(children: .combine)
    }

    private func providerStatus(_ provider: ProviderID) -> Text {
        return model.connectedKeys.contains(provider) ? Text("Configured") : Text("No API key")
    }

    private nonisolated static func diskUsage(in directory: URL) -> Int64? {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys) else { return nil }
        return files.compactMap { path -> Int64? in
            guard let url = path as? URL,
                  let properties = try? url.resourceValues(forKeys: Set(keys)), properties.isRegularFile == true else { return nil }
            return Int64(properties.totalFileAllocatedSize ?? properties.fileSize ?? 0)
        }.reduce(0, +)
    }
}

private struct ProviderSettingsView: View {
    let provider: ProviderID
    @ObservedObject var model: WorkspaceModel
    @Environment(\.workspaceStyle) private var style
    @State private var key = ""
    @State private var remove = false

    var body: some View {
        GlassSettingsPage(title: Text(provider.name), scrollID: "providerSettingsContent") {
            connectionSection
            modelsSection
        }
        .confirmationDialog("Remove this API key?", isPresented: $remove, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { model.removeCredential(provider) }
        }
        .workspaceErrors(model)
    }

    private var connectionSection: some View {
        GlassSection(title: provider == .openAI ? "API key · API billing" : "Connection") {
            HStack(spacing: style.metric(10)) {
                ProviderBadge(provider: provider)
                if model.checkingProviders.contains(provider) {
                    ProgressView().controlSize(.small)
                    Text("Testing connection…")
                } else if let date = model.providerSettings[provider]?.lastConnected, model.connectedKeys.contains(provider) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Last successful test")
                        Text(date, style: .relative).workspaceFont(.caption).foregroundStyle(style.secondary)
                    }
                } else if model.connectedKeys.contains(provider) {
                    Text("API key configured")
                } else {
                    Text("No API key")
                }
            }
            .workspaceFont(.subheadline, weight: .semibold)
            .padding(.vertical, style.metric(8))
            GlassTextField(symbol: "key") {
                SecureField("API key", text: $key, prompt: Text("API key").foregroundColor(style.secondary))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .privacySensitive()
            }
            GlassButton(title: "Save and test", symbol: "arrow.right", prominent: true) {
                let candidate = key
                key = ""
                Task { await model.connect(provider, newKey: candidate) }
            }
            .padding(.vertical, 10)
            .disabled(model.checkingProviders.contains(provider) || key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if model.connectedKeys.contains(provider) {
                GlassDivider()
                GlassActionRow(title: "Test connection and refresh models", symbol: "arrow.clockwise", wrapsTitle: true) {
                    Task { await model.connect(provider) }
                }
                .disabled(model.checkingProviders.contains(provider))
                GlassDivider()
                GlassActionRow(title: "Disconnect", symbol: "trash", destructive: true, wrapsTitle: true) { remove = true }
                    .disabled(model.checkingProviders.contains(provider))
            }
        }
    }

    private var modelsSection: some View {
        GlassSection(title: "Available models") {
            let models = model.catalog(for: provider)
            if models.isEmpty {
                Text("Connect to discover models.").workspaceFont(.subheadline).foregroundStyle(style.secondary)
                    .padding(.vertical, 13)
            }
            ForEach(models) { item in
                ModelDetails(model: item).padding(.vertical, 11)
                if item.id != models.last?.id { GlassDivider() }
            }
        }
    }
}

struct ConversationSettingsSheet: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.workspaceStyle) private var style
    @State private var preview: SystemPromptPreset?
    @State private var editing: SystemPromptPreset?
    @State private var pendingDelete: SystemPromptPreset?

    var body: some View {
        GlassSheet(title: Text("Chat settings")) {
            ScrollView {
                VStack(spacing: 14) {
                    autoScrollSection
                    GlassSection(title: "System Prompt") {
                        if let preset = editing {
                            editor(preset)
                        } else {
                            presetList
                        }
                    }
                    GlassSection(title: "Camera") {
                        GlassToggle(title: "Auto-send photos", isOn: Binding(
                            get: { model.preferences.autoSendPhotos == true },
                            set: { model.setAutoSendPhotos($0) }
                        ))
                        Text("Automatically send a photo to the current chat immediately after capture.")
                            .workspaceFont(.footnote).foregroundStyle(style.secondary)
                            .padding(.bottom, 8)
                    }
                    DisclosureGroup("Generation options") {
                        GenerationControls(settings: Binding(
                            get: { model.conversationSettings },
                            set: { model.updateConversationSettings($0) }
                        ), planUsage: model.usesChatGPTPlan)
                    }
                    .workspaceFont(.subheadline)
                }
                .padding(.horizontal, style.gutter)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .confirmationDialog("Delete this preset?", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        ), titleVisibility: .visible, presenting: pendingDelete) { preset in
            Button("Delete", role: .destructive) {
                model.saveSystemPromptPresets((model.preferences.customSystemPrompts ?? []).filter { $0.id != preset.id })
                preview = nil
                pendingDelete = nil
            }
        }
        .workspaceErrors(model)
    }

    private var autoScrollSection: some View {
        GlassSection(title: "Auto-scroll response") {
            GlassToggle(title: "Enable auto-scroll", isOn: Binding(
                get: { model.preferences.autoScrollReply == true },
                set: { binding(\.autoScrollReply).wrappedValue = $0 }
            ))
            .workspaceFont(.subheadline)
            .accessibilityIdentifier("autoScrollReply")

            if model.preferences.autoScrollReply == true {
                GlassDivider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Scroll speed").workspaceFont(.subheadline)
                        Spacer()
                        Text("\(model.preferences.effectiveScrollSpeed) pt/s")
                            .workspaceFont(.subheadline).monospacedDigit().foregroundStyle(style.secondary)
                    }
                    Slider(value: Binding(
                        get: { Double(model.preferences.effectiveScrollSpeed) },
                        set: { binding(\.autoScrollSpeed).wrappedValue = Int(($0 / 6).rounded()) * 6 }
                    ), in: 12...72, step: 6)
                    .accessibilityLabel("Scroll speed")
                    .accessibilityIdentifier("autoScrollSpeed")
                }
                GlassDivider()
                Stepper(value: Binding(
                    get: { model.preferences.effectiveScrollPasses },
                    set: { binding(\.autoScrollPasses).wrappedValue = $0 }
                ), in: 0...99) {
                    HStack {
                        Text("Passes").workspaceFont(.subheadline)
                        Spacer()
                        Text(model.preferences.effectiveScrollPasses == 0 ? String(localized: "Unlimited") : "\(model.preferences.effectiveScrollPasses)")
                            .workspaceFont(.subheadline).monospacedDigit().foregroundStyle(style.secondary)
                    }
                }
                .accessibilityIdentifier("autoScrollPasses")
                Text("Wait 5 seconds at the end of each pass.")
                    .workspaceFont(.footnote).foregroundStyle(style.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func binding<Value>(_ key: WritableKeyPath<Preferences, Value>) -> Binding<Value> {
        Binding(get: { model.preferences[keyPath: key] }, set: { value in
            var updated = model.preferences
            updated[keyPath: key] = value
            model.updatePreferences(updated)
        })
    }

    private var presetList: some View {
        let selected = model.systemPromptPresets.first { $0.id == model.conversationSettings.systemPromptPresetID }
        return VStack(alignment: .leading, spacing: 4) {
            GlassActionRow(title: "Default", symbol: selected == nil ? "checkmark.circle.fill" : "circle") {
                model.setSystemPromptPreset(nil)
                preview = nil
            }
            .accessibilityAddTraits(selected == nil ? .isSelected : [])
            ForEach(model.systemPromptPresets) { preset in
                GlassActionRow(title: LocalizedStringKey(preset.name),
                               symbol: selected?.id == preset.id ? "checkmark.circle.fill" : "text.alignleft") {
                    preview = preview == preset ? nil : preset
                }
                .accessibilityAddTraits(selected?.id == preset.id ? .isSelected : [])
                if preview == preset {
                    Text(preset.prompt)
                        .workspaceFont(.footnote).foregroundStyle(style.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    GlassButton(title: "Use preset", symbol: "checkmark", prominent: true) {
                        model.setSystemPromptPreset(preset.id)
                        preview = nil
                    }
                    if !SystemPromptPreset.builtIn.contains(where: { $0.id == preset.id }) {
                        GlassActionRow(title: "Edit preset", symbol: "pencil") { editing = preset }
                        GlassActionRow(title: "Delete preset", symbol: "trash", destructive: true) { pendingDelete = preset }
                    }
                }
            }
            GlassActionRow(title: "New custom preset", symbol: "plus") {
                editing = SystemPromptPreset(name: "", prompt: "")
            }
            if model.usesVPS && model.draftProvider == .gemini {
                Text("VPS includes instructions in each web message. They are visible in the website history.")
                    .workspaceFont(.footnote).foregroundStyle(style.secondary)
            } else if model.officialDestination != nil {
                Text("Official apps manage their own instructions. This preset applies to API requests.")
                    .workspaceFont(.footnote).foregroundStyle(style.secondary)
            }
        }
    }

    private func editor(_ preset: SystemPromptPreset) -> some View {
        let name = preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = preset.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 8) {
            GlassTextField(symbol: "pencil") {
                TextField("Preset name", text: Binding(get: { editing?.name ?? "" }, set: { editing?.name = $0 }))
            }
            GlassTextField(symbol: "text.alignleft") {
                TextField("System prompt", text: Binding(get: { editing?.prompt ?? "" }, set: { editing?.prompt = $0 }), axis: .vertical)
                    .lineLimit(3...8).padding(.vertical, 8)
            }
            GlassButton(title: "Save preset", symbol: "checkmark", prominent: true) {
                var presets = model.preferences.customSystemPrompts ?? []
                let updated = SystemPromptPreset(id: preset.id, name: name, prompt: prompt)
                if let index = presets.firstIndex(where: { $0.id == preset.id }) { presets[index] = updated }
                else { presets.append(updated) }
                model.saveSystemPromptPresets(presets)
                preview = updated
                editing = nil
            }
            .disabled(name.isEmpty || prompt.isEmpty)
            GlassActionRow(title: "Cancel", symbol: "xmark") { editing = nil }
        }
    }
}

private struct GenerationControls: View {
    @Binding var settings: GenerationSettings
    var planUsage = false
    @Environment(\.workspaceStyle) private var style

    var body: some View {
        GlassTextField(symbol: "text.alignleft") {
            TextField("System instructions", text: $settings.instructions,
                      prompt: Text("System instructions").foregroundColor(style.secondary), axis: .vertical)
                .lineLimit(2...7)
                .padding(.vertical, 10)
        }
        .padding(.vertical, 7)
        GlassDivider()
        if planUsage {
            Text("ChatGPT plan responses always stream. The plan determines the output limit.")
                .workspaceFont(.footnote).foregroundStyle(style.secondary).padding(.vertical, 9)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack { outputLabel.fixedSize(horizontal: true, vertical: false); Spacer(); outputControls }
                VStack(alignment: .leading, spacing: 4) { outputLabel; outputControls }
            }
            .padding(.vertical, 4)
            GlassDivider()
            GlassToggle(title: "Stream responses", isOn: $settings.streaming)
                .workspaceFont(.subheadline)
        }
    }

    private var outputLabel: some View {
        Text("Maximum output tokens").workspaceFont(.subheadline)
    }

    private var outputControls: some View {
        HStack(spacing: 5) {
            GlassIconButton(symbol: "minus", label: "Decrease maximum output") {
                settings.maximumOutput = max(256, settings.maximumOutput - 256)
            }
            .disabled(settings.maximumOutput <= 256)
            Text(settings.maximumOutput.formatted()).workspaceFont(.caption).monospacedDigit()
                .frame(minWidth: 42)
                .accessibilityLabel(Text("Maximum output: \(settings.maximumOutput)"))
            GlassIconButton(symbol: "plus", label: "Increase maximum output") {
                settings.maximumOutput = min(32768, settings.maximumOutput + 256)
            }
            .disabled(settings.maximumOutput >= 32768)
        }
    }
}

struct GlassDivider: View {
    @Environment(\.workspaceStyle) private var style
    var body: some View {
        Rectangle().fill(style.text.opacity(0.10)).frame(height: 1)
            .accessibilityHidden(true)
    }
}

extension View {
    func workspaceErrors(_ model: WorkspaceModel, enabled: Bool = true) -> some View {
        modifier(WorkspaceErrorAlert(model: model, enabled: enabled))
    }
}

struct ChatGPTManageUsageLink: View {
    static let address = URL(string: "https://chatgpt.com/settings/usage")
    var body: some View {
        if let address = Self.address { Link("Manage usage", destination: address).underline() }
    }
}

private struct WorkspaceErrorAlert: ViewModifier {
    @ObservedObject var model: WorkspaceModel
    let enabled: Bool
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content.alert("Nexus AI", isPresented: Binding(
            get: { enabled && model.errorMessage != nil },
            set: { if enabled && !$0 { model.errorMessage = nil } }
        )) {
            if model.showManageUsageOnError, let address = ChatGPTManageUsageLink.address {
                Button("Manage usage") { openURL(address) }
            }
            if let diagnostics = model.planErrorDiagnostics {
                Button("Copy diagnostics") {
                    UIPasteboard.general.setItems([["public.utf8-plain-text": diagnostics]],
                        options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(600)])
                }
            }
            Button("OK") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }
}
