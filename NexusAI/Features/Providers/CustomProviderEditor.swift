import SwiftUI

struct CustomProviderEditor: View {
    @ObservedObject var model: WorkspaceModel
    let original: CustomProvider
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspaceStyle) private var style
    @State private var draft: CustomProvider
    @State private var key = ""
    @State private var headers: [Header] = []
    @State private var newModel = ""
    @State private var advanced = false
    @State private var busy = false
    @State private var showDelete = false
    @State private var confirmTest = false
    @State private var loaded = false
    @State private var error: String?
    @State private var test: CustomConnectionTest?
    @State private var testedDraft: CustomProvider?
    @State private var testedSecrets: CustomProviderSecrets?

    private struct Header: Identifiable, Equatable {
        var id = UUID()
        var name = ""
        var value = ""
    }

    init(model: WorkspaceModel, original: CustomProvider) {
        self.model = model
        self.original = original
        _draft = State(initialValue: original)
    }

    private var existing: Bool { model.customProviders.contains { $0.id == original.id } }
    private var currentTest: CustomConnectionTest? {
        guard testedDraft == draft, let secrets = try? pendingSecrets(), testedSecrets == secrets else { return nil }
        return test
    }

    var body: some View {
        GlassSettingsPage(title: existing ? Text("Edit Custom Provider") : Text("Add Custom Provider"),
                          scrollID: "customProviderSettingsContent") {
            Group {
                connection
                modelFields
                GlassSection(title: "Advanced") {
                    GlassToggle(title: "Custom headers and parameters", isOn: $advanced)
                    if advanced { advancedFields }
                }
                if let error { Text(error).workspaceFont(.footnote).foregroundStyle(style.errorText).accessibilityIdentifier("customProviderError") }
                GlassButton(title: "Save Provider", symbol: "checkmark") { save() }
                if existing {
                    GlassActionRow(title: "Delete Provider", symbol: "trash", wrapsTitle: true) { showDelete = true }
                        .foregroundStyle(style.errorText)
                }
            }
            .disabled(busy || !loaded)
        }
        .interactiveDismissDisabled(busy)
        .task { load() }
        .onChange(of: draft.baseURL) { _ in
            key = ""
            headers = []
        }
        .confirmationDialog("Delete this custom provider?", isPresented: $showDelete, titleVisibility: .visible) {
            Button("Delete Provider", role: .destructive) {
                do { try model.deleteCustomProvider(original.id); dismiss() }
                catch { self.error = error.localizedDescription }
            }
        } message: { Text("Saved conversations stay in your history.") }
        .confirmationDialog("Send a test request?", isPresented: $confirmTest, titleVisibility: .visible) {
            Button("Send Test Request") { runTest(generation: true) }
        } message: { Text("This sends a short prompt to the selected model and may incur API charges.") }
    }

    private var connection: some View {
        GlassSection(title: "Connection") {
            field("Provider Name", symbol: "server.rack") { TextField("Provider Name", text: $draft.name) }
            field("API Base URL", symbol: "link") {
                TextField("https://example.com/v1", text: $draft.baseURL).keyboardType(.URL)
                    .textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityLabel("API Base URL")
            }
            field("API Key", symbol: "key") {
                SecureField("API Key", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            GlassDivider()
            GlassSelector(title: "API Protocol", selection: $draft.apiProtocol,
                          options: CustomProtocol.allCases.map { GlassChoice(id: $0, label: Text($0.title)) })
            GlassDivider()
            GlassToggle(title: "Enabled", isOn: $draft.enabled)
            GlassDivider()
            GlassActionRow(title: "Test Connection", symbol: "checkmark.shield", wrapsTitle: true) { runTest(generation: false) }
            GlassDivider()
            GlassActionRow(title: "Test Default Model", symbol: "bolt", wrapsTitle: true) { confirmTest = true }
                .disabled(draft.defaultModel.isEmpty)
            if busy { ProgressView("Testing provider") }
            else if let result = currentTest {
                Text(result.succeeded ? "Connection verified" : "Last test failed")
                    .workspaceFont(.subheadline)
                Text(result.date.formatted(date: .abbreviated, time: .shortened))
                    .workspaceFont(.caption).foregroundStyle(style.secondary)
            } else { Text("Connection unverified").workspaceFont(.caption).foregroundStyle(style.secondary) }
        }
    }

    private var modelFields: some View {
        GlassSection(title: "Models") {
            field("Model ID", symbol: "tag") {
                TextField("Model ID", text: $newModel).textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            GlassActionRow(title: "Add Model", symbol: "plus", wrapsTitle: true) { addModel() }
                .disabled(newModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if !draft.models.isEmpty {
                GlassDivider()
                GlassSelector(title: "Default model", selection: $draft.defaultModel, options: draft.models.map {
                    GlassChoice(id: $0.id, label: Text($0.id))
                })
            }
            ForEach($draft.models) { $entry in
                VStack(alignment: .leading, spacing: 4) {
                    GlassDivider()
                    HStack {
                        Text(entry.id).workspaceFont(.subheadline).textSelection(.enabled)
                            .lineLimit(3).truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        GlassIconButton(symbol: "trash", label: "Remove model") { removeModel(entry.id) }
                    }
                    GlassToggle(title: "Supports images", isOn: $entry.vision)
                }
            }
        }
    }

    private var advancedFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach($headers) { $header in
                GlassDivider()
                field("Header name", symbol: "textformat") {
                    TextField("Header name", text: $header.name).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                field("Header value", symbol: "lock") { SecureField("Header value", text: $header.value) }
                GlassActionRow(title: "Remove Header", symbol: "minus.circle", wrapsTitle: true) { headers.removeAll { $0.id == header.id } }
            }
            GlassActionRow(title: "Add Header", symbol: "plus", wrapsTitle: true) { headers.append(Header()) }
            Text("Optional JSON request parameters").workspaceFont(.caption, weight: .medium)
            TextEditor(text: $draft.parameters).frame(minHeight: 88).scrollContentBackground(.hidden)
                .workspaceFont(.body, design: .monospaced).autocorrectionDisabled().textInputAutocapitalization(.never)
                .accessibilityLabel("Optional JSON request parameters")
            Text("Use this field for settings such as temperature. Enter credentials in the secure fields above.")
                .workspaceFont(.caption).foregroundStyle(style.secondary)
        }
    }

    private func field<Content: View>(_ label: LocalizedStringKey, symbol: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).workspaceFont(.caption, weight: .medium)
            GlassTextField(symbol: symbol, content: content)
        }
    }

    private func load() {
        guard !loaded else { return }
        defer { loaded = true }
        do {
            if let secrets = try model.savedCustomSecrets(original) {
                key = secrets.key
                headers = secrets.headers.sorted(by: { $0.key < $1.key }).map { Header(name: $0.key, value: $0.value) }
                testedSecrets = secrets
                testedDraft = original
                test = original.lastTest
            }
        } catch { self.error = error.localizedDescription }
    }

    private func pendingSecrets() throws -> CustomProviderSecrets {
        var values: [String: String] = [:]
        for header in headers {
            let name = header.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard values[name] == nil else { throw CustomProviderError.headers }
            values[name] = header.value
        }
        return try CustomProviderSecrets(key: key.trimmingCharacters(in: .whitespacesAndNewlines), headers: values).validated()
    }

    private func addModel() {
        let id = newModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.utf8.count <= 240, !id.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !draft.models.contains(where: { $0.id == id }) else { error = CustomProviderError.models.localizedDescription; return }
        draft.models.append(CustomModel(id: id))
        if draft.defaultModel.isEmpty { draft.defaultModel = id }
        newModel = ""
        error = nil
    }

    private func removeModel(_ id: String) {
        draft.models.removeAll { $0.id == id }
        if draft.defaultModel == id { draft.defaultModel = draft.models.first?.id ?? "" }
    }

    private func runTest(generation: Bool) {
        guard !busy else { return }
        let secrets: CustomProviderSecrets
        do { secrets = try pendingSecrets() }
        catch { self.error = error.localizedDescription; return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let discovered = try await model.testCustomProvider(draft, secrets: secrets, generation: generation)
                for option in discovered where !draft.models.contains(where: { $0.id == option.id }) {
                    draft.models.append(CustomModel(id: option.id))
                }
                if draft.defaultModel.isEmpty { draft.defaultModel = draft.models.first?.id ?? "" }
                test = CustomConnectionTest(date: Date(), succeeded: true)
            } catch {
                self.error = error.localizedDescription
                test = CustomConnectionTest(date: Date(), succeeded: false)
            }
            testedDraft = draft
            testedSecrets = secrets
        }
    }

    private func save() {
        do {
            let secrets = try pendingSecrets()
            var value = draft
            value.lastTest = currentTest
            try model.saveCustomProvider(value, secrets: secrets)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
