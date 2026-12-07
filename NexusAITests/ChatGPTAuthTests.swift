import XCTest
import Network
@testable import NexusAI

final class ChatGPTAuthTests: XCTestCase {
    func testLoopbackAcceptsOnlyMatchingStateAndIssuedClient() throws {
        let fresh = ChatGPTAuthorizationAttempt(state: "expected", nonce: "nonce", verifier: "verifier", issuedClient: nil)
        let returning = ChatGPTAuthorizationAttempt(state: "expected", nonce: "nonce", verifier: "verifier", issuedClient: "oaiapp_fixture")
        XCTAssertEqual(
            try fresh.callback(target: "/auth/callback?state=expected&code=fake&client_id=oaiapp_fixture").client,
            "oaiapp_fixture"
        )
        XCTAssertEqual(try returning.callback(target: "/auth/callback?state=expected&code=fake").code, "fake")
        for target in [
            "/auth/callback?state=stale&code=fake&client_id=oaiapp_fixture",
            "/auth/callback?state=expected&state=other&code=fake&client_id=oaiapp_fixture",
            "/auth/callback?state=expected&code=fake&client_id=oaiapp_other",
            "/callback?state=expected&code=fake&client_id=oaiapp_fixture",
            "/auth/callback?state=expected&code=fake&client_id=dynamic_agent_client"
        ] {
            XCTAssertThrowsError(try returning.callback(target: target)) { XCTAssertEqual($0 as? ChatGPTPlanError, .invalidCallback) }
        }
        XCTAssertThrowsError(try fresh.callback(target: "/auth/callback?state=expected&error=access_denied")) {
            XCTAssertEqual($0 as? ChatGPTPlanError, .declined)
        }
        let url = try fresh.authorizationURL(hostID: "urn:uuid:fixture", requestConsent: false)
        let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(query.first { $0.name == "redirect_uri" }?.value, ChatGPTAuthorizationAttempt.redirect)
        XCTAssertEqual(query.first { $0.name == "code_challenge_method" }?.value, "S256")
        XCTAssertNotEqual(query.first { $0.name == "code_challenge" }?.value, fresh.verifier)
        XCTAssertNil(query.first { $0.name == "code_verifier" })
    }

    @MainActor
    func testListenerRejectsWrongStateBeforeAcceptingCallback() async throws {
        let attempt = ChatGPTAuthorizationAttempt(state: "expected", nonce: "nonce", verifier: "verifier", issuedClient: nil)
        let browser = ChatGPTLoopback(attempt: attempt) { _ in
            let rejected = await Self.callbackHTTP("/auth/callback?state=wrong&code=fake&client_id=oaiapp_fixture")
            XCTAssertTrue(rejected.hasPrefix("HTTP/1.1 400"))
            _ = await Self.callbackHTTP("/auth/callback?state=expected&code=fake&client_id=oaiapp_fixture")
            return true
        }
        let code = try await browser.authorize(attempt.authorizationURL(hostID: "urn:uuid:fixture", requestConsent: false))
        XCTAssertEqual(code.code, "fake")
        XCTAssertEqual(code.client, "oaiapp_fixture")
    }

    private static func callbackHTTP(_ target: String) async -> String {
        await withCheckedContinuation { continuation in
            let port = NWEndpoint.Port(integerLiteral: ChatGPTAuthorizationAttempt.callbackPort)
            let connection = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
            let contents = Data("GET \(target) HTTP/1.1\r\nHost: 127.0.0.1:\(port.rawValue)\r\nConnection: close\r\n\r\n".utf8)
            connection.start(queue: .global())
            connection.send(content: contents, completion: .contentProcessed { error in
                if error != nil {
                    connection.cancel()
                    continuation.resume(returning: "")
                    return
                }
                connection.receive(minimumIncompleteLength: 12, maximumLength: 1024) { data, _, _, _ in
                    connection.cancel()
                    continuation.resume(returning: String(decoding: data ?? Data(), as: UTF8.self))
                }
            })
        }
    }

    @MainActor
    func testConsentAndVerificationGateNeverReturnBearer() async throws {
        let storage = MemoryChatGPTStorage()
        let service = FixtureChatGPTAuth()
        service.result = tokens(scope: "openid profile email")
        var browserOpens = 0
        let launch: (ChatGPTAuthorizationAttempt, URL) async throws -> ChatGPTCode = { _, _ in
            browserOpens += 1
            return ChatGPTCode(code: "fixture-code", client: "oaiapp_fixture")
        }
        let gated = ChatGPTSession(enabled: false, storage: storage, service: service, openBrowser: launch)
        do {
            try await gated.signIn(requestConsent: false)
            XCTFail("Verification gate opened the browser")
        } catch { XCTAssertEqual(error as? ChatGPTPlanError, .verificationRequired) }
        XCTAssertEqual(browserOpens, 0)
        let verified = ChatGPTSession(enabled: true, storage: storage, service: service, openBrowser: launch)
        try await verified.signIn(requestConsent: false)
        XCTAssertEqual(verified.connection, .consentRequired)
        do {
            _ = try await verified.accessToken()
            XCTFail("Identity-only grant returned a bearer")
        } catch { XCTAssertEqual(error as? ChatGPTPlanError, .scopeMissing) }
        service.result = tokens()
        try await verified.signIn(requestConsent: true)
        XCTAssertEqual(service.signInClients, [nil, "oaiapp_fixture"])
        let bearer = try await verified.accessToken()
        XCTAssertEqual(bearer, "fixture-access")
    }

    @MainActor
    func testRefreshIsSharedAndDisconnectUsesRotatedToken() async throws {
        let storage = MemoryChatGPTStorage()
        let service = FixtureChatGPTAuth()
        service.result = tokens(refresh: "fixture-rotated", scope: nil)
        storage.saved = ChatGPTRegistration(
            client: "oaiapp_fixture", identity: .init(subject: "fixture-owner", email: nil),
            grant: ChatGPTGrant(access: "old-access", refresh: "old-refresh", expires: Date(), scopes: planScopes)
        )
        let session = ChatGPTSession(enabled: true, storage: storage, service: service)
        async let first = session.accessToken()
        async let second = session.accessToken()
        let results = try await [first, second]
        XCTAssertEqual(results, ["fixture-access", "fixture-access"])
        XCTAssertEqual(service.refreshes, ["old-refresh"])
        XCTAssertEqual(storage.saved?.grant?.refresh, "fixture-rotated")
        try await session.disconnect()
        XCTAssertEqual(service.revocations, ["fixture-rotated"])
        XCTAssertEqual(session.connection, .signedOut)
        XCTAssertNil(storage.saved?.grant)
        XCTAssertEqual(storage.saved?.client, "oaiapp_fixture")
    }

    @MainActor
    func testRevocationFailureStillClearsLocalGrant() async throws {
        let storage = MemoryChatGPTStorage()
        storage.saved = ChatGPTRegistration(
            client: "oaiapp_fixture", identity: .init(subject: "fixture-owner", email: nil),
            grant: ChatGPTGrant(access: "old-access", refresh: "old-refresh", expires: Date(), scopes: planScopes)
        )
        let service = FixtureChatGPTAuth()
        service.revokeFails = true
        let session = ChatGPTSession(enabled: true, storage: storage, service: service)
        do {
            try await session.disconnect()
            XCTFail("Remote failure should be reported")
        } catch { XCTAssertEqual(error as? ChatGPTPlanError, .revocationUnconfirmed) }
        XCTAssertEqual(service.revocations.count, 2)
        XCTAssertNil(storage.saved?.grant)
    }

    private let planScopes: Set<String> = ["resource.invoke", "chatgpt.tokens.use.direct"]

    @MainActor
    func testPlanLimitDoesNotInvokePaidAdapterAndKeepsBillingInHistory() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = try WorkspaceRepository(directory: directory, inMemory: true)
        let legacy = Conversation(title: "Legacy OpenAI", provider: .openAI, model: "fixture-paid")
        try repository.save(legacy)
        var preferences = Preferences()
        preferences.openAIBilling = .chatGPTPlan
        preferences.lastConversationID = legacy.id
        try repository.save(preferences)
        let storage = MemoryChatGPTStorage()
        storage.saved = ChatGPTRegistration(
            client: "oaiapp_fixture", identity: .init(subject: "fixture-owner", email: nil),
            grant: ChatGPTGrant(access: "fixture-access", refresh: "fixture-refresh",
                                expires: Date().addingTimeInterval(3600), scopes: planScopes)
        )
        let session = ChatGPTSession(enabled: true, storage: storage, service: FixtureChatGPTAuth())
        let paid = RoutingFixtureProvider(plan: false)
        let plan = RoutingFixtureProvider(plan: true)
        let model = try WorkspaceModel(
            repository: repository, credentials: PaidKeyFixture(), providers: [paid], chatGPT: session, chatGPTProvider: plan
        )
        XCTAssertEqual(model.draftOpenAIBilling, .apiKey)
        XCTAssertTrue(model.billingMismatch)
        model.draft = "Do not bill the old route"
        model.send()
        XCTAssertEqual(paid.requests, 0)
        XCTAssertEqual(plan.requests, 0)
        await model.refreshChatGPTModels()
        model.selectModel(provider: .openAI, id: "fixture-plan")
        XCTAssertTrue(model.canSend)
        model.send()
        for _ in 0..<100 {
            if model.activeGeneration == nil { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(paid.requests, 0)
        XCTAssertEqual(plan.requests, 1)
        XCTAssertTrue(model.showManageUsageOnError)
        let assistant = try XCTUnwrap(try repository.messages(in: legacy.id).last)
        XCTAssertEqual(assistant.text, "Partial fixture")
        XCTAssertEqual(assistant.status, .failed)
        XCTAssertEqual(assistant.openAIBilling, .chatGPTPlan)
        let archive = try repository.export()
        let text = String(decoding: archive, as: UTF8.self)
        XCTAssertFalse(text.contains("fixture-access"))
        XCTAssertFalse(text.contains("fixture-refresh"))
        XCTAssertTrue(text.contains("chatGPTPlan"))
    }

    private func tokens(refresh: String = "fixture-refresh", scope: String? = "resource.invoke chatgpt.tokens.use.direct") -> ChatGPTTokens {
        ChatGPTTokens(accessToken: "fixture-access", refreshToken: refresh, idToken: "fixture-id",
                      expiresIn: 3600, scope: scope, tokenType: "Bearer")
    }
}

private struct PaidKeyFixture: CredentialStore {
    func key(for provider: ProviderID) throws -> String? { "paid-key-fixture" }
    func set(_ key: String, for provider: ProviderID) throws {}
    func remove(_ provider: ProviderID) throws {}
}

@MainActor
private final class RoutingFixtureProvider: AIProvider {
    let id = ProviderID.openAI
    let plan: Bool
    private(set) var requests = 0

    init(plan: Bool) { self.plan = plan }

    func availableModels(_ key: String) async throws -> [AIModel] {
        plan ? [.init(provider: id, id: "fixture-plan", name: "Plan", summary: "", vision: false)] : []
    }

    func sendMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        requests += 1
        XCTFail("Plan request used a nonstreaming adapter")
    }

    func streamMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        requests += 1
        XCTAssertTrue(plan)
        XCTAssertEqual(key, "fixture-access")
        emit(.text("Partial fixture"))
        throw ChatGPTPlanError.usageLimit
    }
}

private final class MemoryChatGPTStorage: ChatGPTSessionStorage {
    var saved: ChatGPTRegistration?
    func hostID() throws -> String { "urn:uuid:fixture" }
    func registration() throws -> ChatGPTRegistration? { saved }
    func save(_ registration: ChatGPTRegistration) throws { saved = registration }
}

@MainActor
private final class FixtureChatGPTAuth: ChatGPTAuthService {
    var result: ChatGPTTokens?
    var signInClients: [String?] = []
    var refreshes: [String] = []
    var revocations: [String] = []
    var revokeFails = false

    func exchange(_ code: ChatGPTCode, attempt: ChatGPTAuthorizationAttempt) async throws -> ChatGPTTokens {
        signInClients.append(attempt.issuedClient)
        return try XCTUnwrap(result)
    }

    func identity(_ token: String, client: String, nonce: String) async throws -> ChatGPTIdentity {
        ChatGPTIdentity(subject: "fixture-owner", email: nil)
    }

    func refresh(token: String, client: String) async throws -> ChatGPTTokens {
        refreshes.append(token)
        try await Task.sleep(nanoseconds: 50_000_000)
        return try XCTUnwrap(result)
    }

    func revoke(token: String, client: String) async throws {
        revocations.append(token)
        if revokeFails { throw ChatGPTPlanError.authService(503) }
    }
}
