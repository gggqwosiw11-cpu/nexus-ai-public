import Foundation

struct ChatGPTRegistration: Codable {
    var client: String
    var identity: ChatGPTIdentity
    var grant: ChatGPTGrant?
    var confirmed = false
    var reauthorizationRequired: Bool? = nil
}

struct ChatGPTGrant: Codable {
    let access: String
    let refresh: String?
    let expires: Date
    let scopes: Set<String>

    var allowsPlan: Bool {
        scopes.isSuperset(of: ["resource.invoke", "chatgpt.tokens.use.direct"])
    }
}

protocol ChatGPTSessionStorage {
    func hostID() throws -> String
    func registration() throws -> ChatGPTRegistration?
    func save(_ registration: ChatGPTRegistration) throws
}

extension KeychainCredentials: ChatGPTSessionStorage {
    func hostID() throws -> String {
        let account = "chatgpt-installation"
        if let data = try data(account: account), let value = String(data: data, encoding: .utf8) { return value }
        let value = "urn:uuid:" + UUID().uuidString.lowercased()
        try set(Data(value.utf8), account: account)
        return value
    }

    func registration() throws -> ChatGPTRegistration? {
        guard let data = try data(account: "chatgpt-registration") else { return nil }
        return try JSONDecoder().decode(ChatGPTRegistration.self, from: data)
    }

    func save(_ registration: ChatGPTRegistration) throws {
        try set(JSONEncoder().encode(registration), account: "chatgpt-registration")
    }
}

enum ChatGPTConnection: Equatable {
    case verificationRequired, signedOut, consentRequired, connected
}

@MainActor
final class ChatGPTSession {
    private let enabled: Bool
    private let storage: ChatGPTSessionStorage
    private let service: ChatGPTAuthService
    private let openBrowser: (ChatGPTAuthorizationAttempt, URL) async throws -> ChatGPTCode
    private var refreshTask: Task<String, Error>?
    private var disconnecting = false
    private var pendingIssuedClient: String?
    private(set) var registration: ChatGPTRegistration?

    init(
        enabled: Bool, storage: ChatGPTSessionStorage, service: ChatGPTAuthService,
        openBrowser: ((ChatGPTAuthorizationAttempt, URL) async throws -> ChatGPTCode)? = nil
    ) {
        self.enabled = enabled
        self.storage = storage
        self.service = service
        self.openBrowser = openBrowser ?? { attempt, url in try await ChatGPTLoopback(attempt: attempt).authorize(url) }
        registration = try? storage.registration()
    }

    var connection: ChatGPTConnection {
        if !enabled { return .verificationRequired }
        guard let grant = registration?.grant else { return .signedOut }
        if registration?.reauthorizationRequired == true { return .signedOut }
        return grant.allowsPlan ? .connected : .consentRequired
    }

    var accountLabel: String? { registration?.grant == nil ? nil : registration?.identity.email }

    func signIn(requestConsent: Bool) async throws {
        guard enabled else { throw ChatGPTPlanError.verificationRequired }
        if let refreshTask { _ = try? await refreshTask.value }
        let previous = registration
        let attempt = try ChatGPTAuthorizationAttempt.make(issuedClient: previous?.client ?? pendingIssuedClient)
        let url = try attempt.authorizationURL(hostID: storage.hostID(), requestConsent: requestConsent && attempt.issuedClient != nil)
        let code = try await openBrowser(attempt, url)
        let tokens: ChatGPTTokens
        do {
            tokens = try await service.exchange(code, attempt: attempt)
        } catch ChatGPTPlanError.invalidGrant {
            pendingIssuedClient = code.client
            throw ChatGPTPlanError.invalidGrant
        }
        guard let identityToken = tokens.idToken else { throw ChatGPTPlanError.invalidIdentity }
        let identity = try await service.identity(identityToken, client: code.client, nonce: attempt.nonce)
        guard previous == nil || previous?.identity.subject == identity.subject else { throw ChatGPTPlanError.invalidIdentity }
        try Task.checkCancellation()
        let grant = makeGrant(tokens: tokens, previous: nil)
        try save(ChatGPTRegistration(client: code.client, identity: identity, grant: grant, confirmed: previous?.confirmed ?? false))
        pendingIssuedClient = nil
    }

    func confirmPlan() throws {
        guard var registration, registration.grant?.allowsPlan == true, !registration.confirmed else { return }
        registration.confirmed = true
        try save(registration)
    }

    func accessToken() async throws -> String {
        guard enabled else { throw ChatGPTPlanError.verificationRequired }
        guard !disconnecting, let registration, let grant = registration.grant,
              registration.reauthorizationRequired != true else { throw ChatGPTPlanError.signInRequired }
        guard grant.allowsPlan else { throw ChatGPTPlanError.scopeMissing }
        if grant.expires.timeIntervalSinceNow > 60 { return grant.access }
        if let refreshTask { return try await refreshTask.value }
        guard let refresh = grant.refresh else {
            if grant.expires > Date() { return grant.access }
            try clearGrant()
            throw ChatGPTPlanError.signInRequired
        }
        let task = Task {
            do {
                let tokens = try await service.refresh(token: refresh, client: registration.client)
                let updated = makeGrant(tokens: tokens, previous: grant)
                var next = registration
                next.grant = updated
                try save(next)
                guard updated.allowsPlan else { throw ChatGPTPlanError.scopeMissing }
                return updated.access
            } catch ChatGPTPlanError.invalidGrant {
                try clearGrant()
                throw ChatGPTPlanError.signInRequired
            }
        }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    func disconnect() async throws {
        disconnecting = true
        defer { disconnecting = false }
        pendingIssuedClient = nil
        if let refreshTask { _ = try? await refreshTask.value }
        guard let registration else { return }
        let renewableToken = registration.grant?.refresh
        try clearGrant()
        guard let renewableToken else { return }
        do {
            try await service.revoke(token: renewableToken, client: registration.client)
        } catch {
            let temporary: Bool
            if case .authService(let status) = error as? ChatGPTPlanError { temporary = (500...599).contains(status) }
            else { temporary = error is URLError }
            guard temporary else { throw ChatGPTPlanError.revocationUnconfirmed }
            try? await Task.sleep(nanoseconds: 500_000_000)
            do { try await service.revoke(token: renewableToken, client: registration.client) }
            catch { throw ChatGPTPlanError.revocationUnconfirmed }
        }
    }

    func requireReauthorization() throws {
        guard var registration, registration.grant != nil else { return }
        registration.reauthorizationRequired = true
        try save(registration)
    }

    private func makeGrant(tokens: ChatGPTTokens, previous: ChatGPTGrant?) -> ChatGPTGrant {
        let scopes = tokens.scope.map { Set($0.split(whereSeparator: \.isWhitespace).map(String.init)) }
        return ChatGPTGrant(
            access: tokens.accessToken, refresh: tokens.refreshToken ?? previous?.refresh,
            expires: Date().addingTimeInterval(TimeInterval(tokens.expiresIn)),
            scopes: scopes ?? previous?.scopes ?? []
        )
    }

    private func clearGrant() throws {
        guard var registration else { return }
        var blocked = registration
        blocked.reauthorizationRequired = true
        self.registration = blocked
        registration.grant = nil
        registration.reauthorizationRequired = nil
        try save(registration)
    }

    private func save(_ registration: ChatGPTRegistration) throws {
        try storage.save(registration)
        self.registration = registration
    }
}
