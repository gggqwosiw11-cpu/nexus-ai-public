import Foundation

@MainActor
final class PlanDiagnostics {
    enum Stage: String {
        case credentials, request, httpStatus, contentType, sseFraming, eventDecode, eventPayload, terminalEvent, complete
    }
    enum Format: String { case sse = "SSE", json = "JSON", html = "HTML" }

    private(set) var stage: Stage = .credentials
    private var model: String?
    private var status: Int?
    private var contentType: String?
    private var event: String?
    private var code: String?
    private var requestID: String?
    private var receivedBytes = 0
    private var bodyComplete = false
    private var format: Format?
    private var reason: String?

    func begin(model: String) {
        stage = .credentials
        self.model = Self.identifier(model, prefixes: ["gpt-", "o1", "o3", "o4", "codex-"])
        status = nil
        contentType = nil
        event = nil
        code = nil
        requestID = nil
        receivedBytes = 0
        bodyComplete = false
        format = nil
        reason = nil
    }

    func advance(_ stage: Stage) { self.stage = stage }

    func received(_ response: URLResponse) {
        stage = .httpStatus
        guard let http = response as? HTTPURLResponse else { return }
        status = http.statusCode
        let declared = http.value(forHTTPHeaderField: "Content-Type")
        let mime = Self.mediaType(declared)
        let supported = ["text/event-stream", "application/json", "application/problem+json", "text/html", "application/xhtml+xml", "text/plain", "application/octet-stream"]
        contentType = declared.map { _ in mime.flatMap { supported.contains($0) ? $0 : nil } ?? "present (redacted)" }
        requestID = Self.identifier(http.value(forHTTPHeaderField: "x-request-id"), prefixes: ["req_"])
    }

    nonisolated static func mediaType(_ header: String?) -> String? {
        guard let value = header?.components(separatedBy: ";").first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !value.isEmpty else { return nil }
        return value
    }

    func body(count: Int, complete: Bool, format: Format?) {
        receivedBytes = count
        bodyComplete = complete
        self.format = format
    }

    func failure(_ error: Error) {
        if let wire = error as? OpenAIStreamError { reason = wire.rawValue; return }
        if error is ChatGPTPlanError { reason = "OpenAI request rejected"; return }
        if error is CancellationError || (error as? URLError)?.code == .cancelled { reason = "cancelled"; return }
        if let network = error as? URLError { reason = "network error \(network.errorCode)"; return }
        switch stage {
        case .eventDecode: reason = "invalid event JSON"
        case .eventPayload: reason = "invalid event payload"
        case .terminalEvent: reason = "stream ended without completion"
        case .sseFraming: reason = "could not read SSE frame"
        default: reason = "response processing failed"
        }
    }

    func sawEvent(_ name: String?) {
        let supported = ["response.created", "response.in_progress", "response.output_item.added", "response.output_item.done",
                         "response.content_part.added", "response.content_part.done", "response.output_text.delta",
                         "response.output_text.done", "response.refusal.done", "response.completed", "response.incomplete",
                         "response.failed", "error", "ping", "[DONE]"]
        if let name { event = supported.contains(name) ? name : "other" }
    }

    func sawError(_ value: String?) {
        let supported = ["subscription_sharing_usage_limit_exceeded", "subscription_sharing_usage_unavailable", "server_error",
                         "rate_limit_exceeded", "insufficient_quota", "invalid_request_error", "invalid_authentication",
                         "model_not_found", "context_length_exceeded", "invalid_api_key", "unsupported_parameter", "invalid_value"]
        code = value.map { supported.contains($0) ? $0 : "other" }
    }

    var summary: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return ["Nexus AI \(version) (\(build))", "Model: \(model ?? "unknown")", "Stage: \(stage.rawValue)",
                "HTTP: \(status.map(String.init) ?? "none")", "Content type: \(contentType ?? "none")",
                "Streaming: yes", "Body bytes read: \(receivedBytes)\(bodyComplete ? "" : " (partial)")",
                "Detected format: \(format?.rawValue ?? "unknown")", "Parsing reason: \(reason ?? "none")",
                "Event: \(event ?? "none")", "Code: \(code ?? "none")", "Request ID: \(requestID ?? "none")"].joined(separator: "\n")
    }

    private static func identifier(_ value: String?, prefixes: [String]) -> String? {
        guard let value, prefixes.contains(where: { value.hasPrefix($0) }), value.utf8.count <= 100,
              value.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0) }) else { return nil }
        return value
    }
}
