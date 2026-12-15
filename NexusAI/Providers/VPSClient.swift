import Foundation
import CryptoKit
import Security

struct VPSConnection: Codable {
    var endpoint: String
    let fingerprint: String
    let token: String

    static let account = "personal-vps-v1"
    static let maxImportBytes = 4096

    static func decodeImport(_ data: Data) throws -> Self {
        guard data.count <= maxImportBytes else { throw VPSFailure.setup }
        let entry = try JSONDecoder().decode(Self.self, from: data)
        guard entry.baseURL != nil else { throw VPSFailure.setup }
        return entry
    }

    var baseURL: URL? {
        guard let url = URL(string: endpoint), url.scheme == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/", fingerprint.count == 64,
              fingerprint.allSatisfy(\.isHexDigit), token.utf8.count >= 32, token.utf8.count <= 256,
              token.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        return url
    }

    static func load() throws -> Self? {
        guard let data = try KeychainCredentials().data(account: account) else { return nil }
        return try JSONDecoder().decode(Self.self, from: data)
    }
}

enum VPSFailure: LocalizedError {
    case setup, unauthorized, offline, login, changed, interrupted, invalid
    var errorDescription: String? {
        switch self {
        case .setup: return "Configure the VPS connection first."
        case .unauthorized: return "Check your VPS connection file."
        case .offline: return "VPS connection failed. Check HTTPS, the certificate and the port."
        case .login: return "Sign in on the VPS browser or complete the site's verification."
        case .changed: return "The website did not confirm the response. Check the conversation on the VPS before retrying."
        case .interrupted: return "Connection lost. Reopen this chat to check the existing task."
        case .invalid: return "Invalid VPS response."
        }
    }
}

private final class VPSPin: NSObject, URLSessionDelegate, URLSessionTaskDelegate {
    let fingerprint: String
    init(_ fingerprint: String) { self.fingerprint = fingerprint.lowercased() }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
              SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map({ String(format: "%02x", $0) }).joined() == fingerprint,
              SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct VPSDocument: Identifiable {
    static let maximumBytes = 8 * 1024 * 1024
    static let extensions: Set<String> = ["pdf", "txt", "md", "csv", "docx"]
    let id = UUID()
    let name: String
    let data: Data

    init(name: String, data: Data) throws {
        guard name.count <= 120, name == name.trimmingCharacters(in: .whitespacesAndNewlines), !name.contains("/"), !name.contains("\\"),
              name.rangeOfCharacter(from: .controlCharacters) == nil,
              Self.extensions.contains((name as NSString).pathExtension.lowercased()),
              !data.isEmpty else { throw VPSFailure.invalid }
        guard data.count <= Self.maximumBytes else { throw WorkspaceError.fileTooLarge }
        self.name = name
        self.data = data
    }

    static func fits(_ documents: [Self], images: [Data]) -> Bool {
        documents.count + images.count <= 8 &&
          documents.reduce(images.reduce(0) { $0 + $1.count }) { $0 + $1.data.count } <= 16 * 1024 * 1024
    }
}

struct VPSClient {
    let config: VPSConnection
    let transport: any ProviderTransport

    init(_ config: VPSConnection, transport: (any ProviderTransport)? = nil) {
        self.config = config
        if let transport { self.transport = transport; return }
        let options = URLSessionConfiguration.ephemeral
        options.urlCredentialStorage = nil
        options.httpShouldSetCookies = false
        options.urlCache = nil
        options.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: options, delegate: VPSPin(config.fingerprint), delegateQueue: nil)
        self.transport = HTTPProviderTransport(session: session)
    }

    func call(_ path: String, method: String = "GET", body: JSONObject? = nil) async throws -> JSONObject {
        guard let base = config.baseURL else { throw VPSFailure.setup }
        var request = URLRequest(url: base.appendingPathComponent("v1/" + path))
        request.httpMethod = method
        request.setValue("Bearer " + config.token, forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        do { return try await transport.json(request) }
        catch is CancellationError { throw CancellationError() }
        catch ProviderError.unauthorized { throw VPSFailure.unauthorized }
        catch ProviderError.rejected(404) { throw VPSFailure.changed }
        catch { throw VPSFailure.offline }
    }

    func run(id: UUID, conversation: Conversation, turn: ChatRequest.Turn?,
             documents: [VPSDocument] = [], media: @MainActor (GeneratedMedia) -> Void = { _ in },
             update: @MainActor (String) -> Void) async throws -> String {
        let path = "jobs/" + id.uuidString
        var state: JSONObject
        if let turn {
            guard documents.isEmpty || (conversation.provider == .openAI && VPSDocument.fits(documents, images: turn.images)) else { throw VPSFailure.invalid }
            var body: JSONObject = ["service": conversation.provider.rawValue,
                                    "thread": conversation.id.uuidString, "text": turn.text,
                                    "images": turn.images.map { $0.base64EncodedString() }]
            if !documents.isEmpty {
                body["files"] = documents.map { ["name": $0.name, "data": $0.data.base64EncodedString()] }
            }
            state = try await call(path, method: "PUT", body: body)
        } else {
            state = try await call(path)
        }
        var retries = 0
        while true {
            try Task.checkCancellation()
            let text = state["text"] as? String ?? ""
            if !text.isEmpty { await update(text) }
            switch state["status"] as? String {
            case "done":
                // Old servers return text only. Never echo the user's upload arrays back as outputs.
                var output = MediaBatch()
                if let items = state["media"] as? [JSONObject] {
                    for item in items {
                        guard let value = (item["data"] ?? item["url"]) as? String else { throw ProviderError.invalidMedia }
                        try output.add(value, name: item["name"] as? String ?? "",
                                       type: item["mimeType"] as? String ?? "", origin: config.baseURL)
                    }
                }
                guard !text.isEmpty || !output.isEmpty else { throw VPSFailure.invalid }
                for file in try await output.resolve(using: transport) { await media(file) }
                return text
            case "login": throw VPSFailure.login
            case "failed", "cancelled": throw VPSFailure.changed
            case "running", "queued": break
            default: throw VPSFailure.invalid
            }
            try await Task.sleep(for: .seconds(retries == 0 ? 1 : 4))
            do { state = try await call(path); retries = 0 }
            catch VPSFailure.offline {
                retries += 1
                if retries >= 5 { throw VPSFailure.interrupted }
            }
        }
    }
}
