import Foundation

enum CustomProtocol: String, Codable, CaseIterable {
    case chatCompletions
    var title: String { "OpenAI-compatible Chat Completions" }
}

struct CustomModel: Codable, Equatable, Identifiable {
    var id: String
    var vision = false

    var choice: AIModel {
        AIModel(provider: .openAI, id: id, name: id, summary: "", vision: vision)
    }
}

struct CustomProvider: Codable, Equatable, Identifiable {
    var id = UUID()
    var name = ""
    var baseURL = ""
    var apiProtocol = CustomProtocol.chatCompletions
    var models: [CustomModel] = []
    var defaultModel = ""
    var parameters = ""
    var enabled = true
    var credentialID: UUID?
    var lastTest: CustomConnectionTest?

    func validated(requireModels: Bool = true) throws -> Self {
        var value = self
        value.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.name.isEmpty, value.name.count <= 100 else { throw CustomProviderError.name }
        value.baseURL = try endpoint().absoluteString
        guard models.allSatisfy({ !$0.id.isEmpty && $0.id.utf8.count <= 240 && !$0.id.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) }),
              Set(models.map(\.id)).count == models.count,
              !requireModels || models.contains(where: { $0.id == defaultModel }) else { throw CustomProviderError.models }
        _ = try requestParameters()
        return value
    }

    func endpoint(_ suffix: String? = nil) throws -> URL {
        guard var parts = URLComponents(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              !parts.path.contains("\\"), !parts.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              parts.port.map({ (1...65535).contains($0) }) ?? true else { throw CustomProviderError.url }
        parts.scheme = "https"
        parts.host = host.lowercased()
        if parts.port == 443 { parts.port = nil }
        while parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
        if let suffix { parts.percentEncodedPath += suffix }
        guard let url = parts.url else { throw CustomProviderError.url }
        return url
    }

    func requestParameters() throws -> JSONObject {
        let value = parameters.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return [:] }
        let reserved: Set<String> = ["model", "messages", "stream", "max_tokens", "n", "max_completion_tokens", "stream_options", "api_key", "token", "authorization", "password", "secret"]
        guard value.utf8.count <= 8192, let object = try? decode(Data(value.utf8)),
              object.keys.allSatisfy({ !reserved.contains($0.lowercased()) }) else { throw CustomProviderError.parameters }
        return object
    }
}

struct CustomConnectionTest: Codable, Equatable {
    let date: Date
    let succeeded: Bool
}

struct CustomProviderSecrets: Codable, Equatable {
    var key = ""
    var headers: [String: String] = [:]

    func validated() throws -> Self {
        guard !key.isEmpty, key.utf8.count <= 4096,
              key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw CustomProviderError.key }
        let forbidden: Set<String> = ["authorization", "proxy-authorization", "accept", "accept-encoding", "content-type", "content-length", "content-encoding", "host", "cookie", "set-cookie", "connection", "transfer-encoding", "upgrade", "te", "trailer", "expect", "referer", "origin"]
        var normalized: Set<String> = []
        for (name, value) in headers {
            let lower = name.lowercased()
            guard !name.isEmpty, name.utf8.count <= 128,
                  name.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }),
                  !forbidden.contains(lower), !lower.hasPrefix("proxy-"), normalized.insert(lower).inserted,
                  value.utf8.count <= 4096, value.utf8.allSatisfy({ (32...126).contains($0) }) else { throw CustomProviderError.headers }
        }
        return self
    }
}

enum CustomProviderError: LocalizedError {
    case name, url, models, key, headers, parameters, unavailable, modelDiscovery

    var errorDescription: String? {
        switch self {
        case .name: return "Enter a provider name of up to 100 characters."
        case .url: return "Enter an HTTPS API base URL without credentials, a query, or a fragment."
        case .models: return "Add unique model IDs and select a default model."
        case .key: return "Enter a valid bearer API key for this endpoint."
        case .headers: return "Check custom header names and values. Authentication and transport headers are reserved."
        case .parameters: return "Enter a JSON object without credential or adapter-managed fields."
        case .unavailable: return "This custom provider is disabled, deleted, or missing credentials. Choose a provider in Models."
        case .modelDiscovery: return "This endpoint does not list models. Add a model ID manually, then test it if you want to verify generation."
        }
    }
}

protocol CustomCredentialStore {
    func customSecrets(_ id: UUID) throws -> CustomProviderSecrets?
    func saveCustomSecrets(_ secrets: CustomProviderSecrets, id: UUID) throws
    func removeCustomSecrets(_ id: UUID) throws
}

extension KeychainCredentials: CustomCredentialStore {
    func customSecrets(_ id: UUID) throws -> CustomProviderSecrets? {
        guard let value = try data(account: "custom-provider-" + id.uuidString) else { return nil }
        return try JSONDecoder().decode(CustomProviderSecrets.self, from: value)
    }

    func saveCustomSecrets(_ secrets: CustomProviderSecrets, id: UUID) throws {
        try set(JSONEncoder().encode(secrets), account: "custom-provider-" + id.uuidString)
    }

    func removeCustomSecrets(_ id: UUID) throws { try remove(account: "custom-provider-" + id.uuidString) }
}

struct CustomChatProvider: AIProvider {
    let id = ProviderID.openAI
    let configuration: CustomProvider
    let headers: [String: String]
    let transport: ProviderTransport

    func availableModels(_ key: String) async throws -> [AIModel] {
        let response: JSONObject
        do { response = try await transport.json(makeRequest(path: "/models", key: key)) }
        catch ProviderError.rejected(let status) where status == 404 || status == 405 { throw CustomProviderError.modelDiscovery }
        guard let rows = response["data"] as? [JSONObject] else { throw CustomProviderError.modelDiscovery }
        var seen: Set<String> = []
        return rows.compactMap { row in
            guard let id = row["id"] as? String, !id.isEmpty, id.utf8.count <= 240,
                  !id.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains), seen.insert(id).inserted else { return nil }
            return (configuration.models.first { $0.id == id } ?? CustomModel(id: id)).choice
        }
    }

    func sendMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        let response = try await transport.json(completionRequest(request, key: key, streaming: false))
        if let error = response["error"] as? JSONObject {
            throw ProviderError.fromPayload(error, fallback: .invalidResponse)
        }
        guard let choice = (response["choices"] as? [JSONObject])?.first,
              let message = choice["message"] as? JSONObject else { throw ProviderError.invalidResponse }
        var output = CompatibleOutput()
        try output.collect(message, origin: configuration.endpoint(), emit: emit)
        try checkFinish(choice["finish_reason"] as? String)
        try await output.finish(using: transport, emit: emit)
    }

    func streamMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        var output = CompatibleOutput()
        let origin = try configuration.endpoint()
        try await transport.events(completionRequest(request, key: key, streaming: true)) { event in
            if event.data.trimmingCharacters(in: .whitespacesAndNewlines) == "[DONE]" {
                return true
            }
            let object = try decode(Data(event.data.utf8))
            if let error = object["error"] as? JSONObject {
                throw ProviderError.fromPayload(error, fallback: .invalidResponse)
            }
            guard let choices = object["choices"] as? [JSONObject] else { throw ProviderError.invalidResponse }
            guard let choice = choices.first(where: { ($0["index"] as? Int ?? 0) == 0 }) else { return false }
            if let delta = choice["delta"] as? JSONObject {
                try output.collect(delta, origin: origin, emit: emit)
            }
            if let finish = choice["finish_reason"] as? String {
                try checkFinish(finish)
                return true
            }
            return false
        }
        try await output.finish(using: transport, emit: emit)
    }

    func completionRequest(_ request: ChatRequest, key: String, streaming: Bool) throws -> URLRequest {
        guard !request.generateFiles else { throw ProviderError.unsupportedOutput }
        var turns: [JSONObject] = []
        if !request.instructions.isEmpty { turns.append(["role": "system", "content": request.instructions]) }
        for turn in request.turns {
            var content: Any = turn.text
            if !turn.images.isEmpty, turn.role == .user {
                var parts: [JSONObject] = []
                if !turn.text.isEmpty { parts.append(["type": "text", "text": turn.text]) }
                parts += turn.images.map { ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + $0.base64EncodedString()]] }
                content = parts
            }
            turns.append(["role": turn.role.rawValue, "content": content])
        }
        var body = try configuration.requestParameters()
        body["model"] = request.model.id
        body["messages"] = turns
        body["stream"] = streaming
        body["max_tokens"] = request.maximumOutput
        return try makeRequest(path: "/chat/completions", key: key, body: body, streaming: streaming)
    }

    private func makeRequest(path: String, key: String, body: JSONObject? = nil, streaming: Bool = false) throws -> URLRequest {
        let secrets = try CustomProviderSecrets(key: key, headers: headers).validated()
        var request = URLRequest(url: try configuration.endpoint(path))
        for (name, value) in secrets.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("Bearer " + secrets.key, forHTTPHeaderField: "Authorization")
        request.setValue(streaming ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    private func checkFinish(_ reason: String?) throws {
        switch reason {
        case nil, "stop": return
        case "length": throw ProviderError.outputLimit
        case "content_filter": throw ProviderError.contentBlocked
        default: throw ProviderError.interrupted
        }
    }
}

/// OpenAI-compatible servers may use typed content parts or separate message/delta images.
private struct CompatibleOutput {
    private var batch = MediaBatch()
    private var sawText = false

    mutating func collect(_ message: JSONObject, origin: URL, emit: (GenerationEvent) -> Void) throws {
        if let text = message["content"] as? String, !text.isEmpty {
            sawText = true
            emit(.text(text))
        }
        for part in message["content"] as? [JSONObject] ?? [] {
            switch part["type"] as? String {
            case "text", "output_text":
                if let text = part["text"] as? String, !text.isEmpty {
                    sawText = true
                    emit(.text(text))
                }
            case "image", "image_url", "output_image": try image(part, origin: origin)
            case "file", "output_file": try file(part["file"] as? JSONObject ?? part, origin: origin)
            case "refusal": throw ProviderError.contentBlocked
            default: break
            }
        }
        for part in message["images"] as? [JSONObject] ?? [] { try image(part, origin: origin) }
        for part in message["files"] as? [JSONObject] ?? [] { try file(part, origin: origin) }
    }

    private mutating func image(_ part: JSONObject, origin: URL) throws {
        let address = (part["image_url"] as? JSONObject)?["url"] as? String ?? part["image_url"] as? String
        guard let value = address ?? (part["url"] ?? part["b64_json"] ?? part["data"]) as? String else {
            throw ProviderError.invalidMedia
        }
        try batch.add(value, name: part["name"] as? String ?? "", origin: origin, isImage: true)
    }

    private mutating func file(_ part: JSONObject, origin: URL) throws {
        guard let value = (part["file_data"] ?? part["data"] ?? part["url"]) as? String else {
            throw ProviderError.invalidMedia
        }
        try batch.add(value, name: (part["filename"] ?? part["name"]) as? String ?? "",
                      type: (part["mime_type"] ?? part["mimeType"]) as? String ?? "", origin: origin)
    }

    @MainActor
    func finish(using transport: ProviderTransport, emit: (GenerationEvent) -> Void) async throws {
        guard sawText || !batch.isEmpty else { throw ProviderError.invalidResponse }
        try await batch.finish(using: transport, emit: emit)
    }
}
