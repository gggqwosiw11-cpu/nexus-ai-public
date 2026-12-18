import Foundation
import CryptoKit
import Security
import OSLog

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

enum VPSFailure: LocalizedError, Equatable {
    case setup, unauthorized, offline, login, changed, interrupted, invalid
    case jobMissing, invalidAttachment, uploadTooLarge, rejected(Int), temporarilyUnavailable, stillProcessing

    case certificateMismatch, certificateUntrusted, tlsFailed, noInternet, hostNotFound, connectionFailed, timedOut, atsBlocked, healthEndpointMissing

    enum TrustStage: String {
        case system = "URLSession"
        case create = "create trust"
        case setAnchor = "set anchor"
        case setAnchorOnly = "set exclusive anchor"
        case evaluate = "evaluate"
    }

    case certificateTrust(stage: TrustStage, code: Int)

    var isTransportInterruption: Bool {
        [.offline, .noInternet, .hostNotFound, .connectionFailed, .timedOut].contains(self)
    }

    var isResumable: Bool { isTransportInterruption || self == .temporarilyUnavailable || self == .interrupted || self == .stillProcessing }

    // Do not retry TLS denials automatically. Once the connection is repaired,
    // a user may explicitly check the same job ID without resending the message.
    var canCheckExistingTask: Bool {
        if case .certificateTrust = self { return true }
        return isResumable || [.certificateMismatch, .certificateUntrusted, .tlsFailed, .atsBlocked, .unauthorized].contains(self)
    }

    static func network(_ code: URLError.Code) -> Self {
        switch code {
        case .notConnectedToInternet: return .noInternet
        case .cannotFindHost, .dnsLookupFailed: return .hostNotFound
        case .cannotConnectToHost: return .connectionFailed
        case .timedOut: return .timedOut
        case .serverCertificateHasBadDate, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid: return .certificateTrust(stage: .system, code: code.rawValue)
        case .secureConnectionFailed, .clientCertificateRejected, .clientCertificateRequired: return .tlsFailed
        case .appTransportSecurityRequiresSecureConnection: return .atsBlocked
        default: return .offline
        }
    }

    var errorDescription: String? {
        switch self {
        case .setup: return "Configure the VPS connection first."
        case .unauthorized: return "The VPS rejected the connection token. Import the current private connection file from your server."
        case .certificateMismatch: return "The VPS certificate does not match the saved SHA-256 fingerprint. Verify the certificate on your server before importing new settings."
        case .certificateUntrusted: return "The VPS certificate could not be verified. Check its validity dates and that it covers the saved IP address or hostname."
        case .certificateTrust(let stage, let code):
            let pinStatus = stage == .system ? "iOS rejected the TLS certificate before a successful Nexus trust check." : "The SHA-256 fingerprint matched, but iOS rejected certificate trust."
            return "\(pinStatus) Diagnostic: \(stage.rawValue), code \(code)."
        case .tlsFailed: return "A secure connection to the VPS could not be established. Check TLS on the saved address and port."
        case .atsBlocked: return "iOS App Transport Security blocked the VPS connection. Check the HTTPS address and TLS configuration."
        case .healthEndpointMissing: return "The VPS health endpoint was not found (HTTP 404). Check the saved address and the relay configuration."
        case .noInternet: return "This device is offline. Reconnect to Wi-Fi or cellular data and try again."
        case .hostNotFound: return "The VPS hostname could not be resolved. Check the saved address."
        case .connectionFailed: return "The device could not connect to the VPS address and port. Check that the server is listening and the port is reachable."
        case .timedOut: return "The VPS connection timed out. Check the network and whether the HTTPS port is reachable."
        case .offline: return "Could not connect to your VPS. Check your internet connection and VPS settings."
        case .temporarilyUnavailable: return "The VPS is temporarily unavailable. Try checking the task again."
        case .invalidAttachment: return "The VPS could not use this attachment. Try another image or file."
        case .uploadTooLarge: return "The VPS rejected the upload because it was too large. Try a smaller file or fewer attachments."
        case .rejected(let status): return "The VPS rejected the request (HTTP \(status))."
        case .jobMissing: return "No task was found on the VPS. Send the message again if needed."
        case .login: return "The selected provider on your VPS requires sign-in or verification. Check the provider setup before retrying."
        case .changed: return "The website did not confirm the response. Check the conversation on the VPS before retrying."
        case .interrupted: return "Couldn't confirm the VPS task. Check the existing task before sending again."
        case .stillProcessing: return "The VPS accepted this message but has not finished yet. Check the existing task without sending it again."
        case .invalid: return "Invalid VPS response."
        }
    }
}

private final class VPSPin: NSObject, URLSessionDelegate, URLSessionTaskDelegate {
    private let fingerprint: String
    private let host: String
    private let lock = NSLock()
    private var rejection: VPSFailure?
    var rejectedTrust: VPSFailure? { lock.withLock { rejection } }
    init(_ connection: VPSConnection) {
        fingerprint = connection.fingerprint.lowercased()
        host = connection.baseURL?.host(percentEncoded: false) ?? ""
    }

    private func refuse(_ failure: VPSFailure, completion: (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        lock.withLock { rejection = failure }
        completion(.cancelAuthenticationChallenge, nil)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              !host.isEmpty,
              let peer = challenge.protectionSpace.serverTrust,
              let leaf = (SecTrustCopyCertificateChain(peer) as? [SecCertificate])?.first else {
            refuse(.tlsFailed, completion: completionHandler)
            return
        }
        guard SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map({ String(format: "%02x", $0) }).joined() == fingerprint else {
            refuse(.certificateMismatch, completion: completionHandler)
            return
        }
        // The challenge may already carry a failed system evaluation. Build a
        // new server policy for the configured peer, including its IP SAN.
        let policy = SecPolicyCreateSSL(true, host as CFString)
        var candidate: SecTrust?
        let status = SecTrustCreateWithCertificates(leaf, policy, &candidate)
        guard status == errSecSuccess, let trust = candidate else {
            refuse(.certificateTrust(stage: .create, code: Int(status)), completion: completionHandler)
            return
        }
        let anchorStatus = SecTrustSetAnchorCertificates(trust, [leaf] as CFArray)
        guard anchorStatus == errSecSuccess else {
            refuse(.certificateTrust(stage: .setAnchor, code: Int(anchorStatus)), completion: completionHandler)
            return
        }
        let exclusiveStatus = SecTrustSetAnchorCertificatesOnly(trust, true)
        guard exclusiveStatus == errSecSuccess else {
            refuse(.certificateTrust(stage: .setAnchorOnly, code: Int(exclusiveStatus)), completion: completionHandler)
            return
        }
        var evaluationError: CFError?
        guard SecTrustEvaluateWithError(trust, &evaluationError) else {
            refuse(.certificateTrust(stage: .evaluate, code: evaluationError.map { CFErrorGetCode($0) } ?? Int(errSecNotTrusted)),
                   completion: completionHandler)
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
    private static let diagnostics = Logger(subsystem: "io.github.gggqwosiw11cpu.nexusai", category: "VPS")
    private let pin: VPSPin?
    private let sleep: @Sendable (Duration) async throws -> Void
    private let pendingWait: Duration
    private static let retryDelays: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(12)]

    init(_ config: VPSConnection, transport: (any ProviderTransport)? = nil,
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         pendingWait: Duration = .seconds(90)) {
        self.config = config
        self.sleep = sleep
        self.pendingWait = pendingWait
        if let transport { self.transport = transport; self.pin = nil; return }
        let pin = VPSPin(config)
        self.pin = pin
        let options = URLSessionConfiguration.ephemeral
        options.urlCredentialStorage = nil
        options.httpShouldSetCookies = false
        options.urlCache = nil
        options.timeoutIntervalForRequest = 30
        options.timeoutIntervalForResource = 180
        let session = URLSession(configuration: options, delegate: pin, delegateQueue: nil)
        self.transport = HTTPProviderTransport(session: session, preserveNetworkErrors: true)
    }

    func call(_ path: String, method: String = "GET", body: JSONObject? = nil) async throws -> JSONObject {
        guard let base = config.baseURL else { throw VPSFailure.setup }
        try Task.checkCancellation()
        if let rejection = pin?.rejectedTrust { throw rejection }
        var request = URLRequest(url: base.appendingPathComponent("v1/" + path),
                                 cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: method == "PUT" ? 90 : 20)
        request.httpMethod = method
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("Bearer " + config.token, forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        do { return try await transport.json(request) }
        catch is CancellationError {
            // URLSession can also cancel a request after a TLS challenge is refused.
            // That must not be interpreted by the workspace as the user pressing Stop.
            if Task.isCancelled { throw CancellationError() }
            throw pin?.rejectedTrust ?? VPSFailure.offline
        }
        catch let error as ProviderError {
            switch error {
            case .disconnected, .interrupted: throw VPSFailure.offline
            case .rateLimited, .unavailable: throw VPSFailure.temporarilyUnavailable
            case .unauthorized: throw VPSFailure.unauthorized
            case .invalidImage, .incompatibleImages: throw VPSFailure.invalidAttachment
            case .imageTooLarge, .rejected(413): throw VPSFailure.uploadTooLarge
            case .rejected(404) where path.hasPrefix("jobs/"): throw VPSFailure.jobMissing
            case .rejected(404) where path == "health": throw VPSFailure.healthEndpointMissing
            case .rejected(let status): throw VPSFailure.rejected(status)
            default: throw VPSFailure.invalid
            }
        }
        catch let error as URLError {
            Self.diagnostics.error("VPS URLSession failure code: \(error.errorCode, privacy: .public)")
            throw pin?.rejectedTrust ?? VPSFailure.network(error.code)
        }
        catch { throw VPSFailure.invalid }
    }

    func run(id: UUID, conversation: Conversation, turn: ChatRequest.Turn?,
             documents: [VPSDocument] = [], media: @MainActor (GeneratedMedia) -> Void = { _ in },
             update: @MainActor (String) -> Void) async throws -> String {
        let path = "jobs/" + id.uuidString
        var state: JSONObject
        if let turn {
            guard documents.isEmpty || conversation.provider == .openAI else { throw VPSFailure.invalidAttachment }
            guard VPSDocument.fits(documents, images: turn.images) else { throw VPSFailure.uploadTooLarge }
            var body: JSONObject = ["service": conversation.provider.rawValue,
                                    "thread": conversation.id.uuidString, "text": turn.text,
                                    "images": turn.images.map { $0.base64EncodedString() }]
            if !documents.isEmpty {
                body["files"] = documents.map { ["name": $0.name, "data": $0.data.base64EncodedString()] }
            }
            state = try await submit(path, body: body, canReplay: true)
        } else {
            state = try await status(path)
        }
        let clock = ContinuousClock()
        let pendingDeadline = clock.now.advanced(by: pendingWait)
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
            // A healthy VPS can keep returning queued/running indefinitely.
            // Releasing this wait never cancels or starts another remote job.
            let remaining = clock.now.duration(to: pendingDeadline)
            guard remaining > .zero else { throw VPSFailure.stillProcessing }
            try await sleep(min(.seconds(1), remaining))
            state = try await status(path)
        }
    }

    private static let jobStates: Set<String> = ["done", "login", "failed", "cancelled", "running", "queued"]

    private func submit(_ path: String, body: JSONObject, canReplay: Bool) async throws -> JSONObject {
        var mayReplay = false
        do {
            let submitted = try await call(path, method: "PUT", body: body)
            if let state = submitted["status"] as? String, Self.jobStates.contains(state) { return submitted }
        } catch let failure as VPSFailure where failure.isTransportInterruption || failure == .temporarilyUnavailable ||
                                                   failure == .invalid || failure == .rejected(409) {
            mayReplay = failure.isTransportInterruption || failure == .temporarilyUnavailable
        }
        do {
            // Recover a response lost after the VPS already accepted the job, without re-sending.
            return try await status(path, reconcilingUpload: true)
        } catch VPSFailure.jobMissing where canReplay && mayReplay {
            // nexus-chat-v1 deduplicates by job ID and request digest. A different body
            // cannot overwrite this job. An in-flight submit allows exactly one replay;
            // reopening the chat has no upload body and always uses GET only.
            return try await submit(path, body: body, canReplay: false)
        }
    }

    private func status(_ path: String, reconcilingUpload: Bool = false) async throws -> JSONObject {
        var retries = 0
        var waitingForRegistration = reconcilingUpload
        while true {
            do {
                return try await call(path)
            } catch VPSFailure.jobMissing where waitingForRegistration {
                waitingForRegistration = false
                try await sleep(.seconds(2)) // Grant a delayed registration one extra read.
            } catch let failure as VPSFailure where failure.isResumable {
                guard retries < Self.retryDelays.count else {
                    if failure.isTransportInterruption, failure != .offline { throw failure }
                    throw VPSFailure.interrupted
                }
                try await sleep(Self.retryDelays[retries])
                retries += 1
            }
        }
    }
}
