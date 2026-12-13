import SwiftUI
import UIKit

struct HandoffPresentation: Identifiable {
    let conversationID: UUID
    let session: PendingHandoff
    var id: UUID { session.id }
}

enum HandoffError: LocalizedError {
    case alreadyPending, noLongerPending, invalidResponse

    var errorDescription: String? {
        switch self {
        case .alreadyPending: return "Finish or cancel the pending official app session first."
        case .noLongerPending: return "This official app session is no longer pending."
        case .invalidResponse: return "Enter a response of up to 1 MB and a model name of up to 240 bytes."
        }
    }
}

extension ExternalDestination {
    var website: URL? {
        switch self {
        case .claudeChat: return URL(string: "https://claude.ai/")!
        case .claudeCode: return URL(string: "https://claude.ai/code")!
        case .gemini: return nil
        }
    }

    func appURL(prompt: String) -> URL? {
        switch self {
        case .claudeChat: return website
        case .gemini: return nil
        case .claudeCode:
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
            guard let query = prompt.addingPercentEncoding(withAllowedCharacters: allowed), query.utf8.count <= 8000 else { return nil }
            return URL(string: "claude://code/new?q=" + query)
        }
    }

    @MainActor
    func openOfficial(
        prompt: String, canOpen: (URL) -> Bool,
        open: (URL, Bool) async -> Bool
    ) async -> Bool {
        guard let website else { return false }
        if let app = appURL(prompt: prompt), self != .claudeCode || canOpen(app) {
            if await open(app, self != .claudeCode) { return true }
        }
        return await open(website, false)
    }
}

struct ExternalHandoffView: View {
    @ObservedObject var model: WorkspaceModel
    let presentation: HandoffPresentation
    @Environment(\.workspaceStyle) private var style
    @State private var response = ""
    @State private var actualModel = ""
    @State private var copied = false
    @State private var opening = false
    @State private var failure: String?
    @State private var confirmCancel = false

    private var session: PendingHandoff { presentation.session }

    var body: some View {
        GlassSheet(title: Text(session.destination.name)) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        ProviderBadge(provider: session.destination.provider)
                        Text("Subscription / Official App").workspaceFont(.subheadline, weight: .semibold)
                    }
                    Text("Submit the prompt in the official app or website. Return here to import the response.")
                        .workspaceFont(.subheadline).foregroundStyle(style.secondary)
                    GlassSection(title: "Original prompt") {
                        Text(session.prompt).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        GlassActionRow(title: copied ? "Prompt copied" : "Copy Prompt", symbol: "doc.on.doc") {
                            UIPasteboard.general.setItems([["public.utf8-plain-text": session.prompt]],
                                options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(600)])
                            copied = true
                        }
                        GlassActionRow(title: "Open Official App", symbol: "arrow.up.right.square") { open(appFirst: true) }
                            .disabled(opening)
                        GlassActionRow(title: "Open Website", symbol: "safari") { open(appFirst: false) }
                            .disabled(opening)
                    }
                    GlassSection(title: "Import Response") {
                        TextEditor(text: $response).frame(minHeight: 112).scrollContentBackground(.hidden)
                            .accessibilityLabel("Response to import")
                        PasteButton(payloadType: String.self) { items in
                            if let text = items.first { response = text }
                        }
                        GlassTextField(symbol: "tag") { TextField("Model name (optional)", text: $actualModel) }
                        GlassButton(title: "Confirm Import", symbol: "checkmark") { finish(response: response) }
                            .disabled(response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if let failure { Text(failure).workspaceFont(.footnote).foregroundStyle(style.errorText) }
                    GlassActionRow(title: "Return to Nexus AI", symbol: "arrow.uturn.backward") { model.displayedHandoff = nil }
                    GlassActionRow(title: "Cancel Session", symbol: "xmark.circle") { confirmCancel = true }
                }
                .padding(.horizontal, style.gutter).padding(.vertical, 12)
            }.scrollDismissesKeyboard(.interactively)
        }
        .confirmationDialog("Cancel this official app session?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Cancel Session", role: .destructive) { finish(response: nil) }
            Button("Keep Session", role: .cancel) {}
        }
    }

    private func open(appFirst: Bool) {
        opening = true
        failure = nil
        Task {
            defer { opening = false }
            let app = UIApplication.shared
            let accepted: Bool
            if appFirst {
                accepted = await session.destination.openOfficial(prompt: session.prompt, canOpen: { app.canOpenURL($0) }) { url, universalOnly in
                    await app.open(url, options: universalOnly ? [.universalLinksOnly: true] : [:])
                }
            } else if let site = session.destination.website { accepted = await app.open(site) }
            else { accepted = false }
            if !accepted { failure = "Could not open the official destination. Copy the prompt and try the provider website from your browser." }
        }
    }

    private func finish(response: String?) {
        do { try model.finishHandoff(presentation, response: response, model: actualModel) }
        catch { failure = error.localizedDescription }
    }
}
