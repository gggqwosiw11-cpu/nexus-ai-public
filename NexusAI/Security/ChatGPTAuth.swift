import CryptoKit
import Foundation
import Security

enum ChatGPTPlanError: LocalizedError, Equatable {
    case verificationRequired, listenerUnavailable(String), browserUnavailable, callbackExpired, invalidCallback
    case declined, invalidIdentity, invalidGrant, scopeMissing, signInRequired, billingMismatch
    case authService(Int), usageLimit, usageUnavailable, policyRestricted
    case responseRejected(status: Int?, requestID: String?)
    case revocationUnconfirmed

    static func responses(status: Int?, code: String?, requestID: String?) -> Self {
        switch code {
        case "subscription_sharing_usage_limit_exceeded": return .usageLimit
        case "subscription_sharing_usage_unavailable": return .usageUnavailable
        default: break
        }
        switch status {
        case 401: return .signInRequired
        case 403: return .policyRestricted
        case 429: return .usageLimit
        case 503: return .usageUnavailable
        default:
            let safeID = requestID.flatMap { value in
                value.utf8.count <= 100 && value.utf8.allSatisfy {
                    (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
                } && value.hasPrefix("req_") ? value : nil
            }
            return .responseRejected(status: status, requestID: safeID)
        }
    }

    var errorDescription: String? {
        switch self {
        case .verificationRequired: return "ChatGPT plan usage requires verification of the on-device OAuth callback on iOS 16.5.1."
        case .listenerUnavailable(let reason): return "Could not open the on-device OAuth callback at 127.0.0.1:1455 (\(reason))."
        case .browserUnavailable: return "Could not open the system browser for ChatGPT sign-in."
        case .callbackExpired: return "The iPhone did not receive the OAuth callback before the listener expired. Start sign-in again."
        case .invalidCallback: return "The OAuth callback did not match the pending sign-in."
        case .declined: return "ChatGPT plan consent was declined."
        case .invalidIdentity: return "The ChatGPT account or signed identity could not be verified."
        case .invalidGrant, .signInRequired: return "Your ChatGPT session needs a new sign-in."
        case .scopeMissing: return "ChatGPT plan consent is required before sending."
        case .billingMismatch: return "Select this conversation’s billing method before sending."
        case .authService(let status): return "ChatGPT authentication returned HTTP \(status)."
        case .usageLimit: return "ChatGPT plan usage limit reached. Open Manage usage to review it."
        case .usageUnavailable: return "ChatGPT plan usage is temporarily unavailable."
        case .policyRestricted: return "ChatGPT plan requests are restricted for this account, workspace, or region."
        case .responseRejected(let status, let requestID):
            let detail = [status.map { "HTTP \($0)" }, requestID].compactMap { $0 }.joined(separator: ", ")
            return detail.isEmpty ? "The ChatGPT plan request failed." : "The ChatGPT plan request failed (\(detail))."
        case .revocationUnconfirmed: return "Signed out on this device. Remote disconnection could not be confirmed. Review access in ChatGPT Settings."
        }
    }
}

struct ChatGPTAuthorizationAttempt {
    static let callbackPort: UInt16 = 1455
    static let callbackPath = "/auth/callback"
    static let redirect = "http://127.0.0.1:\(callbackPort)\(callbackPath)"
    static let resource = "https://api.openai.com/v1"
    static let bootstrap = "dynamic_agent_client"
    static let scopes = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"

    let state: String
    let nonce: String
    let verifier: String
    let issuedClient: String?

    static func make(issuedClient: String?) throws -> Self {
        Self(state: try random(), nonce: try random(), verifier: try random(), issuedClient: issuedClient)
    }

    func authorizationURL(hostID: String, requestConsent: Bool) throws -> URL {
        var url = URLComponents()
        url.scheme = "https"
        url.host = "auth.openai.com"
        url.path = "/api/accounts/authorize"
        var query = [
            "response_type": "code", "client_id": issuedClient ?? Self.bootstrap, "redirect_uri": Self.redirect,
            "scope": Self.scopes, "resource": Self.resource, "state": state, "nonce": nonce,
            "ext_agent_host_id": hostID, "code_challenge_method": "S256",
            "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        ]
        if issuedClient == nil { query["agent_name_hint"] = "Nexus AI" }
        if requestConsent { query["prompt"] = "consent" }
        url.queryItems = query.sorted(by: { $0.key < $1.key }).map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let address = url.url else { throw ChatGPTPlanError.invalidCallback }
        return address
    }

    func callback(target: String) throws -> ChatGPTCode {
        guard target.hasPrefix(Self.callbackPath + "?"),
              let url = URLComponents(string: "http://127.0.0.1:\(Self.callbackPort)" + target),
              url.path == Self.callbackPath, url.fragment == nil else { throw ChatGPTPlanError.invalidCallback }
        var values: [String: String] = [:]
        for item in url.queryItems ?? [] {
            guard values[item.name] == nil, let value = item.value else { throw ChatGPTPlanError.invalidCallback }
            values[item.name] = value
        }
        guard values["state"] == state else { throw ChatGPTPlanError.invalidCallback }
        if values["error"] == "access_denied" { throw ChatGPTPlanError.declined }
        guard values["error"] == nil, let code = values["code"], !code.isEmpty else { throw ChatGPTPlanError.invalidCallback }
        guard let client = values["client_id"] ?? issuedClient,
              !client.isEmpty, client != Self.bootstrap, issuedClient == nil || issuedClient == client else {
            throw ChatGPTPlanError.invalidCallback
        }
        return ChatGPTCode(code: code, client: client)
    }

    private static func random() throws -> String {
        var bytes = Data(count: 32)
        let status = bytes.withUnsafeMutableBytes { raw -> OSStatus in
            guard let pointer = raw.baseAddress else { return errSecAllocate }
            return SecRandomCopyBytes(kSecRandomDefault, raw.count, pointer)
        }
        guard status == errSecSuccess else { throw CredentialError.unavailable }
        return bytes.base64URL
    }
}

struct ChatGPTCode {
    let code: String
    let client: String
}

struct ChatGPTTokens: Decodable {
    let accessToken: String
    let refreshToken: String?
    let idToken: String?
    let expiresIn: Int
    let scope: String?
    let tokenType: String

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token", refreshToken = "refresh_token", idToken = "id_token"
        case expiresIn = "expires_in", scope, tokenType = "token_type"
    }
}

@MainActor
protocol ChatGPTAuthService {
    func exchange(_ code: ChatGPTCode, attempt: ChatGPTAuthorizationAttempt) async throws -> ChatGPTTokens
    func identity(_ token: String, client: String, nonce: String) async throws -> ChatGPTIdentity
    func refresh(token: String, client: String) async throws -> ChatGPTTokens
    func revoke(token: String, client: String) async throws
}

struct OpenAIChatGPTAuthService: ChatGPTAuthService {
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        session = URLSession(configuration: configuration, delegate: RedirectRefuser(), delegateQueue: nil)
    }

    func exchange(_ code: ChatGPTCode, attempt: ChatGPTAuthorizationAttempt) async throws -> ChatGPTTokens {
        try await tokens([
            "grant_type": "authorization_code", "code": code.code, "client_id": code.client,
            "code_verifier": attempt.verifier, "redirect_uri": ChatGPTAuthorizationAttempt.redirect,
            "resource": ChatGPTAuthorizationAttempt.resource
        ])
    }

    func refresh(token: String, client: String) async throws -> ChatGPTTokens {
        try await tokens([
            "grant_type": "refresh_token", "refresh_token": token, "client_id": client,
            "resource": ChatGPTAuthorizationAttempt.resource
        ])
    }

    func identity(_ token: String, client: String, nonce: String) async throws -> ChatGPTIdentity {
        let metadata = try await discovery()
        guard let endpoint = metadata["jwks_uri"] as? String else { throw ChatGPTPlanError.invalidIdentity }
        let keys = try decode(await request(endpoint))
        return try ChatGPTIdentity.verify(token: token, client: client, nonce: nonce, jwks: keys)
    }

    func revoke(token: String, client: String) async throws {
        let metadata = try await discovery()
        guard let endpoint = metadata["revocation_endpoint"] as? String else { throw ChatGPTPlanError.revocationUnconfirmed }
        _ = try await request(endpoint, fields: ["token": token, "token_type_hint": "refresh_token", "client_id": client])
    }

    private func discovery() async throws -> JSONObject {
        let value = try decode(await request("https://auth.openai.com/.well-known/openid-configuration"))
        guard value["issuer"] as? String == "https://auth.openai.com" else { throw ChatGPTPlanError.invalidIdentity }
        return value
    }

    private func tokens(_ fields: [String: String]) async throws -> ChatGPTTokens {
        let data = try await request("https://auth.openai.com/api/accounts/oauth/token", fields: fields)
        guard let value = try? JSONDecoder().decode(ChatGPTTokens.self, from: data),
              value.tokenType.lowercased() == "bearer", value.expiresIn > 0,
              !value.accessToken.isEmpty, value.accessToken.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw ChatGPTPlanError.invalidIdentity
        }
        return value
    }

    private func request(_ endpoint: String, fields: [String: String]? = nil) async throws -> Data {
        guard let parts = URLComponents(string: endpoint), parts.scheme == "https", parts.host == "auth.openai.com",
              parts.port == nil, parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              let address = parts.url else { throw ChatGPTPlanError.invalidIdentity }
        var request = URLRequest(url: address)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let fields {
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            let body = fields.sorted(by: { $0.key < $1.key }).compactMap { key, value in
                value.addingPercentEncoding(withAllowedCharacters: allowed).map { key + "=" + $0 }
            }
            guard body.count == fields.count else { throw ChatGPTPlanError.invalidCallback }
            request.httpBody = Data(body.joined(separator: "&").utf8)
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ChatGPTPlanError.invalidIdentity }
        guard (200...299).contains(http.statusCode) else {
            let error = try? decode(data)["error"] as? String
            if error == "invalid_grant" { throw ChatGPTPlanError.invalidGrant }
            throw ChatGPTPlanError.authService(http.statusCode)
        }
        return data
    }
}

extension Data {
    fileprivate var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
