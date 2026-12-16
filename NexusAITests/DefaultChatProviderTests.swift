import XCTest
@testable import NexusAI

final class DefaultChatProviderTests: XCTestCase {
    @MainActor
    func testDefaultVPSAppliesOnlyToNewChatsAndSurvivesRestart() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = try WorkspaceRepository(directory: directory)
        var preferences = Preferences()
        preferences.provider = .gemini
        preferences.model = "gemini-fixture"
        try repository.save(preferences)
        try repository.save(ProviderSettings(catalog: [
            AIModel(provider: .gemini, id: "gemini-fixture", name: "Gemini Fixture", summary: "", vision: true)
        ]), for: .gemini)
        let existing = Conversation(title: "Existing", provider: .gemini, model: "gemini-fixture")
        try repository.save(existing)
        let workspace = try WorkspaceModel(repository: repository, credentials: DefaultRouteNoCredentials(), providers: [])
        workspace.open(existing)
        workspace.setDefaultChatProvider(.chatGPTVPS)
        XCTAssertEqual(workspace.activeConversation, existing)
        XCTAssertEqual(workspace.draftProvider, .gemini)
        XCTAssertEqual(workspace.draftModel, "gemini-fixture")
        XCTAssertNil(workspace.draftHybridRoute)
        XCTAssertEqual(try repository.preferences().defaultChatProvider, .chatGPTVPS)
        XCTAssertEqual(try repository.preferences().provider, .gemini)
        XCTAssertEqual(try repository.preferences().model, "gemini-fixture")
        workspace.newConversation()
        XCTAssertTrue(workspace.usesVPS)
        XCTAssertEqual(workspace.draftProvider, .openAI)
        XCTAssertEqual(workspace.draftModel, "auto")
        XCTAssertTrue(workspace.canAttachVPSDocuments)
        XCTAssertFalse(workspace.usesChatGPTPlan)
        workspace.draft = "Do not switch to a paid API route"
        XCTAssertEqual(workspace.canSend, workspace.vpsConfigured)
        workspace.checkpoint()
        let reopened = try WorkspaceRepository(directory: directory)
        let restored = try WorkspaceModel(repository: reopened, credentials: DefaultRouteNoCredentials(), providers: [])
        XCTAssertTrue(restored.usesVPS)
        XCTAssertEqual(restored.draft, "Do not switch to a paid API route")
        restored.open(existing)
        XCTAssertFalse(restored.usesVPS)
        XCTAssertEqual(restored.draftProvider, .gemini)
    }

    @MainActor
    func testChangingDefaultDoesNotOverrideUnsentRouteAndNativeSelectionRestoresNormalChat() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = try WorkspaceRepository(directory: directory, inMemory: true)
        let workspace = try WorkspaceModel(repository: repository, credentials: DefaultRouteNoCredentials(), providers: [])
        workspace.selectModel(provider: .gemini, id: "auto", route: .vps)
        workspace.draft = "Keep this"
        workspace.setDefaultChatProvider(.chatGPTVPS)
        XCTAssertEqual(workspace.draftProvider, .gemini)
        XCTAssertEqual(workspace.draft, "Keep this")
        workspace.setDefaultChatProvider(.native(.anthropic))
        XCTAssertEqual(workspace.draftProvider, .gemini)
        workspace.newConversation()
        XCTAssertEqual(workspace.draftProvider, .anthropic)
        XCTAssertFalse(workspace.usesVPS)
        XCTAssertNil(workspace.draftHybridRoute)
        XCTAssertNil(try repository.preferences().defaultHybridRoute)
    }

    @MainActor
    func testExplicitDirectRoutingAfterVPSUsesOnlySelectedProviderAndPersists() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = try WorkspaceRepository(directory: directory)
        let openAI = DirectRouteFixture(.openAI)
        let gemini = DirectRouteFixture(.gemini)
        let credentials = DirectRouteKeyFixture()
        let workspace = try WorkspaceModel(repository: repository, credentials: credentials, providers: [openAI, gemini])
        try await seedTestCatalogs(repository: repository, providers: [openAI, gemini])
        // Load the seeded catalogs as a new launch would.
        workspace.setDefaultChatProvider(.chatGPTVPS)
        let model = try WorkspaceModel(repository: repository, credentials: credentials, providers: [openAI, gemini])
        XCTAssertTrue(model.usesVPS)
        model.draft = "A normal text question"
        model.selectDirectModel(provider: .openAI)
        XCTAssertFalse(model.usesVPS)
        XCTAssertEqual(model.draftModel, "chat-fixture")
        XCTAssertTrue(model.canSend)
        model.send()
        for _ in 0..<100 where model.activeGeneration != nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(openAI.keys, ["openai-fixture-key"])
        XCTAssertTrue(gemini.keys.isEmpty)
        let chat = try XCTUnwrap(model.activeConversation)
        XCTAssertNil(chat.hybridRoute)

        model.selectModel(provider: .gemini, id: "auto", route: .vps)
        XCTAssertTrue(model.usesVPS)
        XCTAssertEqual(try repository.conversations().first?.hybridRoute, .vps)
        XCTAssertEqual(try repository.conversations().first?.provider, .gemini)
        model.selectDirectModel(provider: .gemini)
        model.draft = "Another normal question"
        XCTAssertTrue(model.canSend)
        model.send()
        for _ in 0..<100 where model.activeGeneration != nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(openAI.keys.count, 1)
        XCTAssertEqual(gemini.keys, ["gemini-fixture-key"])
        XCTAssertEqual(model.messages.last?.provider, .gemini)
        XCTAssertNil(model.messages.last?.hybridRoute)

        let restored = try WorkspaceModel(repository: WorkspaceRepository(directory: directory), credentials: credentials, providers: [openAI, gemini])
        XCTAssertEqual(restored.activeConversation?.id, chat.id)
        XCTAssertEqual(restored.draftProvider, .gemini)
        XCTAssertFalse(restored.usesVPS)
        restored.newConversation()
        XCTAssertTrue(restored.usesVPS)
        XCTAssertEqual(restored.draftProvider, .openAI)
    }

    @MainActor
    private func seedTestCatalogs(repository: WorkspaceRepository, providers: [DirectRouteFixture]) async throws {
        for provider in providers {
            let catalog = try await provider.availableModels("")
            try repository.save(ProviderSettings(catalog: catalog), for: provider.id)
        }
    }

    func testLegacyPreferenceJSONStillSelectsItsNativeDefault() throws {
        var preferences = Preferences()
        preferences.provider = .anthropic
        let original = try JSONEncoder().encode(preferences)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        legacy.removeValue(forKey: "defaultHybridRoute")
        let decoded = try JSONDecoder().decode(Preferences.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(decoded.defaultChatProvider, .native(.anthropic))
    }
}

private struct DefaultRouteNoCredentials: CredentialStore {
    func key(for provider: ProviderID) throws -> String? { nil }
    func set(_ key: String, for provider: ProviderID) throws { XCTFail("Selecting the default must not change credentials") }
    func remove(_ provider: ProviderID) throws { XCTFail("Selecting the default must not change credentials") }
}


private struct DirectRouteKeyFixture: CredentialStore {
    func key(for provider: ProviderID) throws -> String? {
        switch provider {
        case .openAI: return "openai-fixture-key"
        case .gemini: return "gemini-fixture-key"
        case .anthropic: return nil
        }
    }
    func set(_ key: String, for provider: ProviderID) throws { XCTFail("Direct routing must not change credentials") }
    func remove(_ provider: ProviderID) throws { XCTFail("Direct routing must not change credentials") }
}

@MainActor
private final class DirectRouteFixture: AIProvider {
    let id: ProviderID
    private(set) var keys: [String] = []

    init(_ id: ProviderID) { self.id = id }

    func availableModels(_ key: String) async throws -> [AIModel] {
        let chat = AIModel(provider: id, id: "chat-fixture", name: "Chat Fixture", summary: "", vision: false)
        guard id == .openAI else { return [chat] }
        let image = AIModel(provider: id, id: "gpt-image-1", name: "Image Fixture", summary: "", vision: true)
        return [image, chat]
    }

    func sendMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        try await streamMessage(request, key: key, emit: emit)
    }

    func streamMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        keys.append(key)
        XCTAssertEqual(request.model.id, "chat-fixture")
        emit(.text("Direct fixture reply"))
    }
}
