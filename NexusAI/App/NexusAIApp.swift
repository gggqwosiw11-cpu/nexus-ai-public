import SwiftUI

@main
struct NexusAIApp: App {
    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-testing-largest-text") {
                WorkspaceRoot().dynamicTypeSize(.accessibility5)
            } else {
                WorkspaceRoot()
            }
            #else
            WorkspaceRoot()
            #endif
        }
    }
}

private struct WorkspaceRoot: View {
    @State private var model: WorkspaceModel?
    @State private var failure: String?

    var body: some View {
        Group {
            if let model {
                WorkspaceView(model: model)
            } else if let failure {
                VStack(spacing: 16) {
                    Image(systemName: "externaldrive.badge.exclamationmark").font(.title)
                    Text("Couldn’t open workspace").font(.headline)
                    Text(failure).foregroundStyle(.secondary)
                    Button("Try Again", action: open).buttonStyle(.bordered)
                }
                .padding()
                .preferredColorScheme(.dark)
            } else {
                ProgressView().task { open() }
            }
        }
    }

    private func open() {
        failure = nil
        do {
            let applicationSupport = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            )
            #if DEBUG
            let testing = ProcessInfo.processInfo.arguments.contains("--ui-testing")
            #else
            let testing = false
            #endif
            let path = testing
                ? FileManager.default.temporaryDirectory.appendingPathComponent("NexusUITests-" + UUID().uuidString)
                : applicationSupport.appendingPathComponent("NexusAI")
            let storage = try WorkspaceRepository(directory: path, inMemory: testing)
            #if DEBUG
            if testing, ProcessInfo.processInfo.arguments.contains("--ui-testing-chat") {
                try loadChatFixture(into: storage)
            }
            if testing, ProcessInfo.processInfo.arguments.contains("--ui-testing-long-history") {
                for index in 1...24 {
                    try storage.save(Conversation(title: "Fixture session \(index)", provider: .openAI, model: "fixture",
                                                  modified: Date().addingTimeInterval(-Double(25 - index))))
                }
            }
            #endif
            let transport = HTTPProviderTransport()
            let credentials = KeychainCredentials()
            #if NEXUS_CHATGPT_PLAN_VERIFICATION
            let planEnabled = !testing
            let planDiagnostics = PlanDiagnostics()
            #else
            let planEnabled = false
            let planDiagnostics: PlanDiagnostics? = nil
            #endif
            model = try WorkspaceModel(
                repository: storage, credentials: credentials,
                providers: [OpenAIProvider(transport: HTTPProviderTransport(checksOpenAIStreamBody: true)),
                            AnthropicProvider(transport: transport), GeminiProvider(transport: transport)],
                chatGPT: ChatGPTSession(enabled: planEnabled, storage: credentials, service: OpenAIChatGPTAuthService()),
                chatGPTProvider: OpenAIProvider(transport: HTTPProviderTransport(planUsage: true, planDiagnostics: planDiagnostics),
                                               planUsage: true, planDiagnostics: planDiagnostics),
                planDiagnostics: planDiagnostics
            )
        } catch { failure = "Unlock your device if needed and try opening your local workspace again." }
    }

    #if DEBUG
    private func loadChatFixture(into storage: WorkspaceRepository) throws {
        let conversation = Conversation(title: "Streaming in Swift", provider: .openAI, model: "swift-fixture")
        let user = Message(role: .user, text: "Show me how to store a partial response in Swift.")
        let answer = Message(
            role: .assistant,
            text: """
            ### Save each checkpoint
            Keep the draft in memory and persist a checkpoint periodically. On restart, you can reopen the last saved response.

            ```swift
            struct ReplyCheckpoint: Codable {
                var text: String
                var isComplete: Bool
            }
            ```
            """,
            date: user.date.addingTimeInterval(1), provider: .openAI, model: "Swift example"
        )
        try storage.saveTurn(conversation, user: user, assistant: answer, images: [])
        try storage.save(ProviderSettings(catalog: [
            AIModel(provider: .openAI, id: "swift-fixture", name: "Swift example", summary: "Responses API", vision: true)
        ]), for: .openAI)
        try storage.save(ProviderSettings(catalog: [
            AIModel(provider: .gemini, id: "gemini-fixture", name: "Gemini example",
                    summary: "Gemini Generate Content API", vision: true, contextLimit: 65536)
        ]), for: .gemini)
        var preferences = Preferences()
        preferences.lastConversationID = conversation.id
        try storage.save(preferences)
    }
    #endif
}
