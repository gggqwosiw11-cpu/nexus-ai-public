import Foundation

struct OpenAIProvider: AIProvider {
    let id = ProviderID.openAI
    let transport: ProviderTransport
    var planUsage = false
    var planDiagnostics: PlanDiagnostics? = nil
    private let host = "api.openai.com"

    func availableModels(_ key: String) async throws -> [AIModel] {
        let response = try await transport.json(apiRequest(host: host, path: "/v1/models", headers: headers(key)))
        if planUsage {
            guard let models = response["models"] as? [JSONObject] else { throw ProviderError.invalidResponse }
            return models.compactMap { row in
                guard row["visibility"] as? String == "list", let slug = row["slug"] as? String,
                      !slug.isEmpty, let name = row["display_name"] as? String else { return nil }
                return OpenAIModelCatalog.planModel(slug: slug, name: name)
            }
        }
        guard let models = response["data"] as? [JSONObject] else { throw ProviderError.invalidResponse }
        return models.compactMap { row in
            guard let name = row["id"] as? String else { return nil }
            return OpenAIModelCatalog.model(id: name)
        }.sorted { $0.id.localizedStandardCompare($1.id) == .orderedDescending }
    }

    func sendMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        if planUsage {
            try await streamMessage(request, key: key, emit: emit)
            return
        }
        let response = try await transport.json(makeRequest(request, key: key, streaming: false))
        emitMetadata(response, emit: emit)
        let output = (response["output"] as? [JSONObject] ?? [])
            .flatMap { $0["content"] as? [JSONObject] ?? [] }
        for content in output {
            if content["type"] as? String == "output_text", let text = content["text"] as? String {
                emit(.text(text))
            }
        }
        if output.contains(where: { $0["type"] as? String == "refusal" }) { throw ProviderError.contentBlocked }
        try finish(response)
        emit(.completed)
    }

    func streamMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        planDiagnostics?.advance(.request)
        try await transport.events(makeRequest(request, key: key, streaming: true)) { event in
            if planUsage, event.name == "ping" || event.data.trimmingCharacters(in: .whitespacesAndNewlines) == "[DONE]" {
                planDiagnostics?.sawEvent(event.name == "ping" ? "ping" : "[DONE]")
                return false
            }
            planDiagnostics?.advance(.eventDecode)
            planDiagnostics?.sawEvent(event.name)
            let data = try decode(Data(event.data.utf8))
            let type = data["type"] as? String ?? event.name
            planDiagnostics?.advance(.eventPayload)
            planDiagnostics?.sawEvent(type)
            switch type {
            case "response.created":
                if let response = data["response"] as? JSONObject { emitMetadata(response, emit: emit) }
            case "response.output_text.delta":
                guard let text = data["delta"] as? String else { throw ProviderError.invalidResponse }
                emit(.text(text))
            case "response.refusal.done": throw ProviderError.contentBlocked
            case "response.completed":
                planDiagnostics?.advance(.complete)
                emit(.completed)
                return true
            case "response.incomplete":
                try finish(data["response"] as? JSONObject ?? [:])
                throw ProviderError.interrupted
            case "response.failed", "error":
                let response = data["response"] as? JSONObject
                let error = (response?["error"] ?? data["error"]) as? JSONObject
                let code = (error?["code"] ?? data["code"]) as? String
                planDiagnostics?.sawError(code)
                planDiagnostics?.advance(.terminalEvent)
                if planUsage { throw ChatGPTPlanError.responses(status: nil, code: code, requestID: data["request_id"] as? String) }
                switch code {
                case "rate_limit_exceeded", "insufficient_quota": throw ProviderError.rateLimited
                case "server_error": throw ProviderError.unavailable
                default: throw ProviderError.interrupted
                }
            default: break
            }
            return false
        }
    }

    func makeRequest(_ request: ChatRequest, key: String, streaming: Bool) throws -> URLRequest {
        let input: [JSONObject] = request.turns.map { turn in
            if turn.images.isEmpty || turn.role == .assistant {
                return ["role": turn.role.rawValue, "content": turn.text]
            }
            var content: [JSONObject] = []
            if !turn.text.isEmpty {
                content.append(["type": "input_text", "text": turn.text])
            }
            content += turn.images.map {
                ["type": "input_image", "image_url": "data:image/jpeg;base64," + $0.base64EncodedString(), "detail": "auto"]
            }
            return ["role": turn.role.rawValue, "content": content]
        }
        var body: JSONObject = [
            "model": request.model.id, "input": input, "store": false,
            "stream": planUsage || streaming
        ]
        if !planUsage { body["max_output_tokens"] = request.maximumOutput }
        if !request.instructions.isEmpty { body["instructions"] = request.instructions }
        return try apiRequest(host: host, path: "/v1/responses", headers: headers(key), body: body, streamed: planUsage || streaming)
    }

    private func headers(_ key: String) -> [String: String] { ["Authorization": "Bearer " + key] }

    private func finish(_ response: JSONObject) throws {
        guard response["status"] as? String == "completed" else {
            let details = response["incomplete_details"] as? JSONObject
            switch details?["reason"] as? String {
            case "max_output_tokens": throw ProviderError.outputLimit
            case "content_filter": throw ProviderError.contentBlocked
            default: throw ProviderError.interrupted
            }
        }
    }
}

private enum OpenAIModelCatalog {
    private struct Family: Decodable {
        let prefix: String
        let vision: Bool
        let tools: Bool
        let contextLimit: Int?
        let outputLimit: Int?
    }

    private static let families: [Family] = {
        guard let url = Bundle.main.url(forResource: "OpenAIModelCapabilities", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([Family].self, from: data) else { return [] }
        return decoded
    }()

    static func model(id: String) -> AIModel? {
        let unavailable = ["codex", "audio", "realtime", "transcribe", "tts", "deep-research", "search-preview"]
        guard !unavailable.contains(where: { id.contains($0) }),
              id.hasPrefix("gpt-") || id.hasPrefix("o3") || id.hasPrefix("o4") else { return nil }
        let family = families.first { id == $0.prefix || id.hasPrefix($0.prefix + "-") }
        return AIModel(
            provider: .openAI, id: id, name: id, summary: "Responses API",
            vision: family?.vision ?? false, tools: family?.tools ?? false,
            contextLimit: family?.contextLimit, outputLimit: family?.outputLimit
        )
    }

    static func planModel(slug: String, name: String) -> AIModel {
        let family = families.first { slug == $0.prefix || slug.hasPrefix($0.prefix + "-") }
        return AIModel(
            provider: .openAI, id: slug, name: name, summary: "ChatGPT plan",
            vision: family?.vision ?? false, contextLimit: family?.contextLimit
        )
    }
}
