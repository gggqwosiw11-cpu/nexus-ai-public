import SwiftUI
import UniformTypeIdentifiers

struct VPSSettingsView: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.workspaceStyle) private var style
    @State private var importing = false
    @State private var config: VPSConnection?
    @State private var busy = false
    @State private var error: String?
    @State private var saved = false
    @State private var removing = false

    var body: some View {
        GlassSettingsPage(title: Text("VPS"), scrollID: "vpsSettingsContent") {
                Group {
                    GlassSection(title: "ChatGPT and Gemini") {
                        Text(model.vpsConfigured ? "VPS configured" : "Import the private connection file from your server.")
                            .workspaceFont(.subheadline)
                            .foregroundStyle(style.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, style.metric(8))
                        GlassDivider()
                        GlassActionRow(title: "Import connection file", symbol: "folder", wrapsTitle: true) { importing = true }
                        GlassDivider()
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: style.metric(8)) {
                                pasteHint.fixedSize(horizontal: true, vertical: false)
                                pasteConnection
                            }
                            VStack(alignment: .leading, spacing: style.metric(5)) {
                                pasteHint
                                pasteConnection
                            }
                        }
                        .padding(.vertical, style.metric(8))
                    }
                    if let connection = config {
                        GlassSection(title: "HTTPS address") {
                            GlassTextField(symbol: "lock") {
                                TextField("https://server:port", text: Binding(
                                    get: { config?.endpoint ?? "" },
                                    set: { config?.endpoint = $0; saved = false; error = nil }
                                )).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            }
                            .padding(.vertical, style.metric(7))
                            GlassDivider()
                            VStack(alignment: .leading, spacing: style.metric(4)) {
                                Text("Certificate SHA-256").workspaceFont(.caption, weight: .semibold)
                                Text(verbatim: connection.fingerprint)
                                    .workspaceFont(.caption, design: .monospaced).textSelection(.enabled)
                                    .foregroundStyle(style.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("vpsCertificateFingerprint")
                            }
                            .padding(.vertical, style.metric(8))
                        }
                        GlassButton(title: "Test and save", symbol: "checkmark", prominent: true) {
                            save(connection)
                        }
                        .disabled(connection.baseURL == nil)
                    }
                    if busy { ProgressView("Checking the HTTPS certificate and relay health…") }
                    if saved {
                        GlassSection(title: "Connection test passed") {
                            VStack(alignment: .leading, spacing: style.metric(4)) {
                                Text("VPS reachable · HTTPS certificate verified")
                                Text("Relay health and connection token verified")
                                Text("Job API and provider sign-in not tested")
                            }
                            .workspaceFont(.caption)
                            .foregroundStyle(style.secondary)
                            .padding(.vertical, style.metric(8))
                            .accessibilityIdentifier("vpsConnectionDiagnostics")
                        }
                    }
                    if let error { Text(error).workspaceFont(.subheadline).foregroundStyle(style.errorText) }
                    Text("Nexus sends messages and supported attachments over HTTPS to your VPS. Model access depends on the provider set up there. API keys stay on this device.")
                        .workspaceFont(.footnote).foregroundStyle(style.secondary)
                    if model.vpsConfigured {
                        GlassActionRow(title: "Disconnect VPS", symbol: "trash", destructive: true, wrapsTitle: true) { removing = true }
                    }
                }
                .disabled(busy || model.activeGeneration != nil)
        }
        .onAppear { config = try? VPSConnection.load() }
        .confirmationDialog("Remove this connection from your iPhone?", isPresented: $removing) {
            Button("Disconnect", role: .destructive) { save(nil) }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let reader = try FileHandle(forReadingFrom: url)
                defer { try? reader.close() }
                try importConnection(reader.read(upToCount: VPSConnection.maxImportBytes + 1) ?? Data())
            } catch { showImportError() }
        }
    }

    private var pasteHint: some View {
        Text("Or copy the configuration as text:").workspaceFont(.caption)
            .foregroundStyle(style.secondary)
    }

    private var pasteConnection: some View {
        PasteButton(payloadType: String.self) { values in
            guard let text = values.first else { return }
            do { try importConnection(Data(text.utf8)) }
            catch { showImportError() }
        }
        .accessibilityLabel("Paste VPS connection")
        .accessibilityIdentifier("pasteVPSConnection")
    }

    private func importConnection(_ data: Data) throws {
        config = try VPSConnection.decodeImport(data)
        error = nil
        saved = false
    }

    private func showImportError() {
        error = "Choose or paste a valid Nexus VPS connection JSON."
    }

    private func save(_ entry: VPSConnection?) {
        busy = true
        error = nil
        saved = false
        Task {
            defer { busy = false }
            do {
                try await model.configureVPS(entry)
                config = entry
                saved = entry != nil
            } catch { self.error = error.localizedDescription }
        }
    }
}
