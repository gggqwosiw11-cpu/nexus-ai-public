import XCTest
import Security
@testable import NexusAI

final class HybridProviderTests: XCTestCase {
    @MainActor
    func testVPSConnectionImportValidatesContentAndSize() throws {
        let config = VPSConnection(endpoint: "https://192.0.2.10:8443",
                                   fingerprint: String(repeating: "a", count: 64),
                                   token: String(repeating: "b", count: 64))
        let encoded = try JSONEncoder().encode(config)
        let fromFile = try VPSConnection.decodeImport(encoded)
        let fromPastedText = try VPSConnection.decodeImport(Data(String(decoding: encoded, as: UTF8.self).utf8))
        XCTAssertEqual(fromFile.endpoint, config.endpoint)
        XCTAssertEqual(fromPastedText.fingerprint, config.fingerprint)
        XCTAssertThrowsError(try VPSConnection.decodeImport(Data("not JSON".utf8)))
        var oversized = encoded
        oversized.append(Data(repeating: 32, count: VPSConnection.maxImportBytes))
        XCTAssertThrowsError(try VPSConnection.decodeImport(oversized))
        var insecure = config
        insecure.endpoint = "http://192.0.2.10:8443"
        XCTAssertThrowsError(try VPSConnection.decodeImport(JSONEncoder().encode(insecure)))
    }

    func testVPSUsesHTTPSAndResumesWithoutResending() async throws {
        var config = VPSConnection(endpoint: "http://example.org", fingerprint: String(repeating: "a", count: 64),
                                   token: String(repeating: "fixture-", count: 5))
        XCTAssertNil(config.baseURL)
        config.endpoint = "https://example.org:8443"
        let transport = HybridTransport()
        transport.reply = ["status": "done", "text": "Result"]
        let client = VPSClient(config, transport: transport)
        for provider in [ProviderID.openAI, .gemini] {
            let chat = Conversation(title: "Private", provider: provider, model: "auto", hybridRoute: .vps)
            let id = UUID()
            let turn = ChatRequest.Turn(role: .user, text: "Hello", images: [])
            let reply = try await client.run(id: id, conversation: chat, turn: turn) { _ in }
            XCTAssertEqual(reply, "Result")
            let put = try XCTUnwrap(transport.requests.last)
            XCTAssertEqual(put.httpMethod, "PUT")
            XCTAssertEqual(put.url?.path, "/v1/jobs/" + id.uuidString)
            XCTAssertEqual(put.value(forHTTPHeaderField: "Authorization"), "Bearer " + config.token)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(put.httpBody)) as? JSONObject)
            XCTAssertEqual(body["service"] as? String, provider.rawValue)
            XCTAssertEqual(body["thread"] as? String, chat.id.uuidString)
            _ = try await client.run(id: id, conversation: chat, turn: nil) { _ in }
            XCTAssertEqual(transport.requests.last?.url, put.url)
            XCTAssertEqual(transport.requests.last?.httpMethod, "GET")
            XCTAssertNil(transport.requests.last?.httpBody)
        }
        XCTAssertEqual(transport.requests.count, 4)
    }

    func testVPSDocumentsUseSeparateBase64FieldAndEnforceLimits() async throws {
        let config = VPSConnection(endpoint: "https://192.0.2.10:8443",
                                   fingerprint: String(repeating: "a", count: 64),
                                   token: String(repeating: "fixture-", count: 5))
        let transport = HybridTransport()
        transport.reply = ["status": "done", "text": "Result"]
        let client = VPSClient(config, transport: transport)
        let bytes = Data("a,b".utf8)
        let doc = try VPSDocument(name: "report.CSV", data: bytes)
        XCTAssertThrowsError(try VPSDocument(name: "../report.csv", data: bytes))
        XCTAssertThrowsError(try VPSDocument(name: "report.zip", data: bytes))
        XCTAssertThrowsError(try VPSDocument(name: "report.pdf", data: Data()))
        XCTAssertThrowsError(try VPSDocument(name: "report.pdf", data: Data(count: VPSDocument.maximumBytes + 1)))
        XCTAssertTrue(VPSDocument.fits(Array(repeating: doc, count: 8), images: []))
        XCTAssertFalse(VPSDocument.fits(Array(repeating: doc, count: 8), images: [Data([1])]))
        let large = try VPSDocument(name: "report.pdf", data: Data(count: VPSDocument.maximumBytes))
        XCTAssertFalse(VPSDocument.fits([large, large], images: [Data([1])]))
        let chat = Conversation(title: "Private", provider: .openAI, model: "auto", hybridRoute: .vps)
        let turn = ChatRequest.Turn(role: .user, text: "", images: [Data([1])])
        _ = try await client.run(id: UUID(), conversation: chat, turn: turn, documents: [doc]) { _ in }
        let request = try XCTUnwrap(transport.requests.last)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? JSONObject)
        XCTAssertEqual(body["files"] as? [[String: String]], [["name": "report.CSV", "data": bytes.base64EncodedString()]])
        XCTAssertEqual(body["images"] as? [String], ["AQ=="])
    }

    func testCustomKeychainRoundTripUsesDeviceOnlyProtection() throws {
        let store = KeychainCredentials()
        let id = UUID()
        defer { try? store.removeCustomSecrets(id) }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "io.github.gggqwosiw11cpu.nexusai.providers",
            kSecAttrAccount as String: "custom-provider-" + id.uuidString,
            kSecAttrSynchronizable as String: false
        ]
        var probe = query
        probe[kSecValueData as String] = Data([0])
        let status = SecItemAdd(probe as CFDictionary, nil)
        if status == errSecMissingEntitlement { throw XCTSkip("The unsigned test host has no Keychain entitlement.") }
        XCTAssertEqual(status, errSecSuccess)
        try store.removeCustomSecrets(id)
        try store.saveCustomSecrets(fixtureSecrets, id: id)
        XCTAssertEqual(try store.customSecrets(id), fixtureSecrets)
        var attributes = query
        attributes[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(attributes as CFDictionary, &result), errSecSuccess)
        let metadata = try XCTUnwrap(result as? [String: Any])
        XCTAssertEqual(metadata[kSecAttrAccessible as String] as? String, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        try store.removeCustomSecrets(id)
        XCTAssertNil(try store.customSecrets(id))
    }
    @MainActor
    func testHandoffRestoresAndImportsExactlyOnceWithoutAPI() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = try WorkspaceRepository(directory: directory)
        let workspace = try WorkspaceModel(repository: repository, credentials: HybridNativeCredentials(), providers: [])
        workspace.selectModel(provider: .anthropic, id: ExternalDestination.claudeChat.rawValue, route: .official(.claudeChat))
        workspace.draft = "Prompt on this phone"
        workspace.send()
        let pending = try XCTUnwrap(workspace.displayedHandoff)
        XCTAssertNil(workspace.activeGeneration)
        XCTAssertEqual(try repository.messages(in: pending.conversationID).map(\.role), [.user])

        let reopened = try WorkspaceRepository(directory: directory)
        let restored = try WorkspaceModel(repository: reopened, credentials: HybridNativeCredentials(), providers: [])
        let restoredHandoff = try XCTUnwrap(restored.pendingHandoff)
        XCTAssertEqual(restoredHandoff.id, pending.id)
        XCTAssertEqual(restoredHandoff.session.prompt, "Prompt on this phone")
        try restored.finishHandoff(restoredHandoff, response: "Copied reply", model: "Claude Test")
        XCTAssertThrowsError(try restored.finishHandoff(restoredHandoff, response: "Duplicate", model: ""))
        let messages = try reopened.messages(in: pending.conversationID)
        XCTAssertEqual(messages.map(\.text), ["Prompt on this phone", "Copied reply"])
        XCTAssertEqual(messages.last?.hybridRoute, .official(.claudeChat))
        XCTAssertEqual(messages.last?.model, "Claude Test")
        XCTAssertNil(restored.pendingHandoff)

        restored.draft = "Keep this prompt"
        restored.send()
        try restored.finishHandoff(XCTUnwrap(restored.pendingHandoff), response: nil, model: "")
        XCTAssertNil(restored.pendingHandoff)
        XCTAssertEqual(restored.messages.map(\.text), ["Prompt on this phone", "Copied reply", "Keep this prompt"])
    }

    @MainActor
    func testOfficialAppOpeningAndClaudeCodeEncoding() async throws {
        let text = "C++ & Swift? #caf� ??"
        let url = try XCTUnwrap(ExternalDestination.claudeCode.appURL(prompt: text))
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, text)
        XCTAssertTrue(url.absoluteString.contains("C%2B%2B"))
        for destination in [ExternalDestination.claudeChat, .claudeCode] {
            var opens: [(URL, Bool)] = []
            let success = await destination.openOfficial(prompt: text, canOpen: { _ in true }) { url, universalOnly in
                opens.append((url, universalOnly))
                return true
            }
            XCTAssertTrue(success)
            XCTAssertEqual(opens.count, 1)
            XCTAssertEqual(opens.first?.1, destination != .claudeCode)
            opens.removeAll()
            let fallback = await destination.openOfficial(prompt: text, canOpen: { _ in false }) { url, universalOnly in
                opens.append((url, universalOnly))
                return !universalOnly
            }
            XCTAssertTrue(fallback)
            XCTAssertEqual(opens.last?.0, destination.website)
            XCTAssertEqual(opens.count, destination == .claudeCode ? 1 : 2)
        }
    }

    @MainActor
    func testCustomProviderPersistsSelectsStreamsAndDeletesCredentials() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = try WorkspaceRepository(directory: directory)
        let credentials = HybridKeychainFixture()
        let transport = HybridTransport()
        let workspace = try WorkspaceModel(repository: repository, credentials: HybridNativeCredentials(), providers: [],
                                           customCredentials: credentials, customTransport: transport)
        var config = fixtureProvider()
        try workspace.saveCustomProvider(config, secrets: fixtureSecrets)
        let original = try XCTUnwrap(repository.customProviders().first)
        let oldCredential = try XCTUnwrap(original.credentialID)
        XCTAssertEqual(credentials.stored[oldCredential], fixtureSecrets)
        let catalog = try await workspace.testCustomProvider(original, secrets: fixtureSecrets, generation: false)
        XCTAssertEqual(catalog.map(\.id), ["model-one", "model-two"])
        XCTAssertEqual(transport.requests.last?.url?.absoluteString, "https://example.com/v1/models")

        let reopened = try WorkspaceRepository(directory: directory)
        let restored = try WorkspaceModel(repository: reopened, credentials: HybridNativeCredentials(), providers: [],
                                         customCredentials: credentials, customTransport: transport)
        XCTAssertEqual(restored.customProviders, [original])
        restored.selectModel(provider: .openAI, id: "model-two", route: .custom(config.id), name: config.name)
        restored.draft = "Stream a fixture"
        XCTAssertTrue(restored.canSend)
        restored.send()
        for _ in 0..<100 {
            if restored.activeGeneration == nil { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(restored.messages.last?.text, "Streaming works")
        XCTAssertEqual(restored.messages.last?.status, .complete)
        XCTAssertEqual(restored.messages.last?.hybridRoute, .custom(config.id))
        XCTAssertEqual(restored.messages.last?.providerName, config.name)
        let request = try XCTUnwrap(transport.requests.last)
        XCTAssertEqual(request.url?.absoluteString, "https://example.com/v1/chat/completions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-key")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Provider-Token"), "fixture-header-secret")
        XCTAssertEqual(try decode(XCTUnwrap(request.httpBody))["model"] as? String, "model-two")
        let archive = String(decoding: try reopened.export(), as: UTF8.self)
        XCTAssertFalse(archive.contains("fixture-key"))
        XCTAssertFalse(archive.contains("fixture-header-secret"))

        config.baseURL = "https://new.example.com/api"
        try restored.saveCustomProvider(config, secrets: .init(key: "replacement-test-key"))
        XCTAssertNil(credentials.stored[oldCredential])
        try restored.toggleCustomProvider(config.id)
        restored.draft = "Disabled"
        XCTAssertFalse(restored.canSend)
        try restored.deleteCustomProvider(config.id)
        XCTAssertTrue(credentials.stored.isEmpty)
        XCTAssertTrue(try reopened.customProviders().isEmpty)
        XCTAssertEqual(restored.messages.last?.providerName, config.name)
    }

    @MainActor
    func testCustomImageRequestAndValidation() async throws {
        var config = fixtureProvider()
        let adapter = CustomChatProvider(configuration: config, headers: [:], transport: HybridTransport())
        let input = ChatRequest(model: CustomModel(id: "model-one", vision: false).choice, instructions: "Be brief.",
                                turns: [.init(role: .user, text: "Describe", images: [Data([1, 2])])], maximumOutput: 512)
        for streaming in [false, true] {
            let urlRequest = try adapter.completionRequest(input, key: "fixture-key", streaming: streaming)
            let body = try decode(XCTUnwrap(urlRequest.httpBody))
            let messages = try XCTUnwrap(body["messages"] as? [JSONObject])
            let content = try XCTUnwrap(messages.last?["content"] as? [JSONObject])
            XCTAssertEqual(content.map { $0["type"] as? String }, ["text", "image_url"])
            XCTAssertEqual((content.last?["image_url"] as? JSONObject)?["url"] as? String, "data:image/jpeg;base64,AQI=")
            XCTAssertEqual(body["stream"] as? Bool, streaming)
            XCTAssertEqual(body["temperature"] as? Double, 0.3)
        }
        for base in ["http://example.com/v1", "https://user:pass@example.com/v1", "https://example.com/v1?q=secret"] {
            config.baseURL = base
            XCTAssertThrowsError(try config.validated())
        }
        config.baseURL = "https://example.com/v1"
        config.parameters = #"{"stream":false}"#
        XCTAssertThrowsError(try config.validated())
        XCTAssertThrowsError(try CustomProviderSecrets(key: "fixture-key", headers: ["AUTHORIZATION": "secret"]).validated())
        XCTAssertThrowsError(try CustomProviderSecrets(key: "fixture-key", headers: ["X-Value": "first\r\nsecond"]).validated())
    }

    @MainActor
    func testCustomConnectionReportsUnavailableDiscoveryAndNetworkErrors() async throws {
        for error in [ProviderError.unauthorized, .disconnected, .rejected(404)] {
            let transport = HybridTransport()
            transport.failure = error
            let adapter = CustomChatProvider(configuration: fixtureProvider(), headers: [:], transport: transport)
            do {
                _ = try await adapter.availableModels("fixture-key")
                XCTFail("Expected connection failure")
            } catch let failure {
                if error == .rejected(404) { XCTAssertTrue(failure is CustomProviderError) }
                else { XCTAssertEqual(failure as? ProviderError, error) }
            }
        }
    }

    private var fixtureSecrets: CustomProviderSecrets {
        .init(key: "fixture-key", headers: ["X-Provider-Token": "fixture-header-secret"])
    }

    private func fixtureProvider() -> CustomProvider {
        CustomProvider(name: "Example", baseURL: "https://example.com/v1/", models: [.init(id: "model-one", vision: true), .init(id: "model-two")],
                       defaultModel: "model-one", parameters: #"{"temperature":0.3}"#)
    }
}

private struct HybridNativeCredentials: CredentialStore {
    func key(for provider: ProviderID) throws -> String? { nil }
    func set(_ key: String, for provider: ProviderID) throws { XCTFail("Unexpected built-in credential write") }
    func remove(_ provider: ProviderID) throws {}
}

private final class HybridKeychainFixture: CustomCredentialStore {
    var stored: [UUID: CustomProviderSecrets] = [:]
    func customSecrets(_ id: UUID) throws -> CustomProviderSecrets? { stored[id] }
    func saveCustomSecrets(_ secrets: CustomProviderSecrets, id: UUID) throws { stored[id] = secrets }
    func removeCustomSecrets(_ id: UUID) throws { stored[id] = nil }
}

private final class HybridTransport: ProviderTransport {
    var requests: [URLRequest] = []
    var reply: JSONObject?
    var failure: ProviderError?

    func json(_ request: URLRequest) async throws -> JSONObject {
        requests.append(request)
        if let failure { throw failure }
        if let reply { return reply }
        return ["data": [["id": "model-one"], ["id": "model-two"]]]
    }

    func events(_ request: URLRequest, consume: @MainActor (ServerEvent) throws -> Bool) async throws {
        requests.append(request)
        let data = [#"{"choices":[{"index":0,"delta":{"content":"Streaming "}}]}"#,
                    #"{"choices":[{"index":0,"delta":{"content":"works"}}]}"#, "[DONE]"]
        for item in data {
            if try await consume(ServerEvent(name: nil, data: item)) { return }
        }
        throw ProviderError.interrupted
    }
}
