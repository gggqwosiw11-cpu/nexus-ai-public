import OSLog
import SwiftUI
import UIKit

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
    @State private var showingLaunch = true
    @State private var opening = false
    private static let logger = Logger(subsystem: "NexusAI", category: "Startup")
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let model {
                WorkspaceView(model: model)
            } else if let failure {
                VStack(spacing: 16) {
                    Image(systemName: "externaldrive.badge.exclamationmark").font(.title)
                    Text("Couldn’t open workspace").font(.headline)
                    Text(failure).foregroundStyle(.secondary)
                    Button("Try Again") { Task { await open() } }
                        .buttonStyle(.bordered)
                        .disabled(opening)
                }
                .padding()
                .preferredColorScheme(.dark)
            } else {
                Color.clear
            }
        }
        .allowsHitTesting(!showingLaunch)
        .accessibilityHidden(showingLaunch)
        .overlay {
            if showingLaunch {
                NexusLaunchView(reduceMotion: reduceMotion)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .task {
            guard showingLaunch else { return }
            let started = ProcessInfo.processInfo.systemUptime
            await open()
            guard !Task.isCancelled, model != nil || failure != nil else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                showingLaunch = false
            }
            if let model {
                let elapsed = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
                Self.logger.notice("Workspace ready in \(elapsed, privacy: .public) ms")
                try? await model.repository.cleanStartupOrphans()
            }
        }
    }

    private func open() async {
        guard !opening, model == nil else { return }
        opening = true
        defer { opening = false }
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
            let storage = try await WorkspaceRepository.open(directory: path, inMemory: testing)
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
            var providers: [any AIProvider] = [
                OpenAIProvider(transport: HTTPProviderTransport(checksOpenAIStreamBody: true)),
                AnthropicProvider(transport: transport), GeminiProvider(transport: transport)
            ]
            var credentialStore: any CredentialStore = credentials
            #if DEBUG
            let nativeTest = testing && ProcessInfo.processInfo.arguments.contains("--ui-testing-native-send")
            let fileTest = nativeTest && ProcessInfo.processInfo.arguments.contains("--ui-testing-staged-files")
            if nativeTest {
                providers = [UITestProvider(fileTest: fileTest)]
                credentialStore = UITestCredentials()
            }
            #endif
            model = try WorkspaceModel(
                repository: storage, credentials: credentialStore, providers: providers,
                chatGPT: ChatGPTSession(enabled: planEnabled, storage: credentials, service: OpenAIChatGPTAuthService()),
                chatGPTProvider: OpenAIProvider(transport: HTTPProviderTransport(planUsage: true, planDiagnostics: planDiagnostics),
                                               planUsage: true, planDiagnostics: planDiagnostics),
                planDiagnostics: planDiagnostics
            )
            #if DEBUG
            if fileTest, let model {
                try FileUITestFixture.stage(in: model, directory: path)
            }
            #endif
            failure = nil
        } catch is CancellationError {
            return
        } catch { failure = "Unlock your device if needed and try opening your local workspace again." }
    }

    #if DEBUG
    private func loadChatFixture(into storage: WorkspaceRepository) throws {
        let conversation = Conversation(title: "Streaming in Swift", provider: .openAI, model: "swift-fixture")
        let layoutFixture = ProcessInfo.processInfo.arguments.contains("--ui-testing-chat-layout")
        let userText = "Show me how to store a partial response in Swift."
            + (layoutFixture ? "\n\n" + String(repeating: "longword", count: 15) : "")
        let codeLine = layoutFixture ? "\n    // " + String(repeating: "longCode", count: 15) : ""
        let images: [StagedImage]
        if layoutFixture {
            let sample = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 66)).image {
                UIColor.systemIndigo.setFill()
                $0.fill(CGRect(x: 0, y: 0, width: 120, height: 66))
            }
            images = [try ImagePreparation.prepare(sample, name: "Layout sample")]
        } else {
            images = []
        }
        let user = Message(role: .user, text: userText, attachments: images.map(\.attachment))
        var answer = Message(
            role: .assistant,
            text: """
            ### Save each checkpoint
            Keep the draft in memory and persist a checkpoint periodically. On restart, you can reopen the last saved response.

            ```swift
            struct ReplyCheckpoint: Codable {
                var text: String
                var isComplete: Bool\(codeLine)
            }
            ```
            """,
            date: user.date.addingTimeInterval(1), provider: .openAI, model: "Swift example"
        )
        if layoutFixture {
            answer.status = .failed
            answer.generationError = "The provider rejected the image format."
        }
        try storage.saveTurn(conversation, user: user, assistant: answer, images: images)
        if ProcessInfo.processInfo.arguments.contains("--ui-testing-readability") {
            let photos = try [("Landscape sample", CGSize(width: 240, height: 120)),
                              ("Portrait sample", CGSize(width: 120, height: 180))].map { name, size in
                let photo = UIGraphicsImageRenderer(size: size).image { context in
                    UIColor.systemIndigo.setFill()
                    context.fill(CGRect(origin: .zero, size: size))
                }
                return try ImagePreparation.prepare(photo, name: name)
            }
            let prompt = Message(role: .user, text: "Реши", date: answer.date.addingTimeInterval(1),
                                 attachments: photos.map(\.attachment))
            let explanation = Message(role: .assistant, text: #"""
            ### Решение

            1. Рассмотрим выражение \(x_1^2 + \alpha\).
            2. Сравним с результатом **вычисления**.

            $$
            \frac{a_1}{b^2} + \sqrt{x} = \pi
            $$

            Затем проверим ответ.
            """#, date: prompt.date.addingTimeInterval(1))
            try storage.saveTurn(conversation, user: prompt, assistant: explanation, images: photos)
        }
        if ProcessInfo.processInfo.arguments.contains("--ui-testing-pie") {
            let body = """
            ```json
            {"type":"pie","data":{"labels":["Solar","Wind","Hydro"],"datasets":[{"label":"Energy mix","data":[45,30,25]}]}}
            ```
            """
            try storage.saveMessage(Message(role: .assistant, text: body, date: answer.date.addingTimeInterval(10)), in: conversation.id)
        }
        if ProcessInfo.processInfo.arguments.contains("--ui-testing-plot") {
            let body = """
            ```chart
            {"type":"cycle","title":"Pressure and volume","xLabel":"V (L)","yLabel":"p (kPa)","curvedCycle":true,"points":[[1,100],[1,600],[3,200],[3,100]],"labels":["1","2","3","4"]}
            ```
            """
            try storage.saveMessage(Message(role: .assistant, text: body, date: answer.date.addingTimeInterval(10)), in: conversation.id)
        }
        if ProcessInfo.processInfo.arguments.contains("--ui-testing-tall-replies") {
            for index in 1...4 {
                let body = (1...9).map { section in
                    """
                    ## Topic \(index).\(section)

                    \(String(repeating: "Long **explanation** with details and examples. ", count: 6))

                    | Section | Example |
                    | --- | --- |
                    | \(index) | Checkpoint \(index).\(section) |
                    """
                }.joined(separator: "\n\n")
                try storage.saveMessage(Message(role: .assistant, text: body, date: answer.date.addingTimeInterval(Double(index))), in: conversation.id)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--ui-testing-table-history") {
            let count = ProcessInfo.processInfo.arguments.contains("--ui-testing-deep-history") ? 400 : 64
            for index in 1...count {
                let date = user.date.addingTimeInterval(Double(index - count - 2))
                if count > 64 && index.isMultiple(of: 2) {
                    let reply = Message(role: .assistant, text: "**Earlier reply \(index)**\n\n" + String(repeating: "A longer response with *Markdown*. ", count: 8), date: date)
                    try storage.saveMessage(reply, in: conversation.id)
                    continue
                }
                try storage.saveMessage(Message(role: .user, text: "Earlier prompt \(index)", date: date), in: conversation.id)
            }
            let table = Message(role: .assistant, text: """
            | ID | Description | Count |
            | --- | --- | --- |
            | 01 | A long explanation with enough words to wrap across several lines on a compact phone. | 123 |
            | 02 | ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ | 456 |

            | Day | Name | Location | Time | Guests | Outcome |
            | --- | --- | --- | --- | --- | --- |
            | Monday | Emma | Central station | 17:00 | Nine | Final cell |
            """, date: answer.date.addingTimeInterval(1))
            try storage.saveMessage(table, in: conversation.id)
        }
        let modelName = ProcessInfo.processInfo.arguments.contains("--ui-testing-long-model")
            ? "Swift example with an intentionally long model name for compact composer layout"
            : "Swift example"
        try storage.save(ProviderSettings(catalog: [
            AIModel(provider: .openAI, id: "swift-fixture", name: modelName, summary: "Responses API", vision: true,
                    tools: ProcessInfo.processInfo.arguments.contains("--ui-testing-file-tools"))
        ]), for: .openAI)
        try storage.save(ProviderSettings(catalog: [
            AIModel(provider: .gemini, id: "gemini-fixture", name: "Gemini example",
                    summary: "Gemini Generate Content API", vision: true, contextLimit: 65536)
        ]), for: .gemini)
        var preferences = Preferences()
        preferences.lastConversationID = conversation.id
        if ProcessInfo.processInfo.arguments.contains("--ui-testing-loop") { preferences.autoScrollReply = true }
        if ProcessInfo.processInfo.arguments.contains("--ui-testing-light-chat") { preferences.appearance = .light }
        try storage.save(preferences)
    }
    #endif
}

#if DEBUG
@MainActor
private enum FileUITestFixture {
    static let filename = "Quarterly-report-2026-international-partners-reviewed-revision-03.csv"
    static let csv = "name,total\nCSV_BODY_ONLY,42"

    static func stage(in model: WorkspaceModel, directory: URL) throws {
        for (name, body) in [("Discard.md", "DISCARDED_BODY"), (filename, csv)] {
            let url = directory.appendingPathComponent(name)
            try Data(body.utf8).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            guard case .text(let file) = try MessageFilePreparation.prepare(url, sendOriginal: false) else {
                throw WorkspaceError.missingRecord
            }
            model.addTextFile(file)
        }
    }

    static func reply(to request: ChatRequest, emit: (GenerationEvent) -> Void) throws {
        guard let input = request.turns.last?.text, input.contains(filename), input.contains(csv),
              !input.contains("DISCARDED_BODY"), !input.contains("Discard.md") else {
            throw ProviderError.invalidResponse
        }
        let size = CGSize(width: 160, height: 80)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        guard let png = image.pngData() else { throw WorkspaceError.invalidImage }
        emit(.media(try GeneratedMedia(name: "Chart.png", mimeType: "image/png", data: png)))
        emit(.media(try GeneratedMedia(name: "Result.csv", mimeType: "text/csv", data: Data("total\n42".utf8))))
    }
}

private struct UITestCredentials: CredentialStore {
    func key(for provider: ProviderID) throws -> String? { provider == .openAI ? "fixture" : nil }
    func set(_ key: String, for provider: ProviderID) throws {}
    func remove(_ provider: ProviderID) throws {}
}

private struct UITestProvider: AIProvider {
    let id = ProviderID.openAI
    let fileTest: Bool

    func availableModels(_ key: String) async throws -> [AIModel] { [] }

    func sendMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        if fileTest {
            try FileUITestFixture.reply(to: request, emit: emit)
        } else if ProcessInfo.processInfo.arguments.contains("--ui-testing-long-stream") {
            let prompt = request.turns.last?.text ?? ""
            emit(.text("| Step | Details |\n| --- | --- |\n"))
            for index in 1...32 {
                try await Task.sleep(for: .milliseconds(65))
                emit(.text("| \(index) | Response \(prompt) row \(index) |\n"))
            }
        } else {
            emit(.text("Fixture native reply"))
        }
        emit(.completed)
    }

    func streamMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        try await sendMessage(request, key: key, emit: emit)
    }
}
#endif
