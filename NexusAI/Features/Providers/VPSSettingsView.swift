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
        GlassSheet(title: Text("VPS")) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    GlassSection(title: "ChatGPT and Gemini") {
                        Text(model.vpsConfigured ? "VPS configured" : "Import the private connection file from your server.")
                            .workspaceFont(.subheadline)
                        GlassActionRow(title: "Import connection file", symbol: "folder") { importing = true }
                    }
                    if let connection = config {
                        GlassSection(title: "HTTPS address") {
                            GlassTextField(symbol: "lock") {
                                TextField("https://server:port", text: Binding(
                                    get: { config?.endpoint ?? "" },
                                    set: { config?.endpoint = $0; saved = false }
                                )).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            }
                            Text("Certificate SHA-256").workspaceFont(.caption)
                            Text(verbatim: connection.fingerprint)
                                .workspaceFont(.caption, design: .monospaced).textSelection(.enabled)
                        }
                        GlassButton(title: "Test and save", symbol: "checkmark", prominent: true) {
                            save(connection)
                        }
                        .disabled(connection.baseURL == nil)
                    }
                    if busy { ProgressView() }
                    if saved { Text("Server verified").foregroundStyle(style.secondary) }
                    if let error { Text(error).foregroundStyle(style.errorText) }
                    Text("Sign in to each website on the server. VPS sends your new message and attachments to that browser. API keys stay on this device.")
                        .workspaceFont(.footnote).foregroundStyle(style.secondary)
                    if model.vpsConfigured {
                        GlassActionRow(title: "Disconnect VPS", symbol: "trash", destructive: true) { removing = true }
                    }
                }
                .disabled(busy || model.activeGeneration != nil)
                .padding(style.gutter)
            }
        }
        .onAppear { config = try? VPSConnection.load() }
        .confirmationDialog("Remove this connection from your iPhone?", isPresented: $removing) {
            Button("Disconnect", role: .destructive) { save(nil) }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let reader = try FileHandle(forReadingFrom: url)
                defer { try? reader.close() }
                let data = try reader.read(upToCount: 4097) ?? Data()
                guard data.count <= 4096 else { throw VPSFailure.setup }
                let entry = try JSONDecoder().decode(VPSConnection.self, from: data)
                guard entry.baseURL != nil else { throw VPSFailure.setup }
                config = entry
                error = nil
                saved = false
            } catch { self.error = "Choose a valid Nexus VPS connection file." }
        }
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
