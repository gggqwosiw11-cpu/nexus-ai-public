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
