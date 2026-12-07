import Foundation

struct AnthropicProvider: AIProvider {
    let id = ProviderID.anthropic
    let transport: ProviderTransport
    private let host = "api.anthropic.com"

    func availableModels(_ key: String) async throws -> [AIModel] {
        var cursor: String?
        var models: [AIModel] = []
        var seen = Set<String>()
        repeat {
            let query = cursor.map { [URLQueryItem(name: "after_id", value: $0)] } ?? []
            let response = try await transport.json(apiRequest(host: host, path: "/v1/models", query: query, headers: headers(key)))
            guard let rows = response["data"] as? [JSONObject] else { throw ProviderError.invalidResponse }
            for row in rows {
                guard let model = row["id"] as? String else { continue }
                let capabilities = row["capabilities"] as? JSONObject
                let vision = (capabilities?["image_input"] as? JSONObject)?["supported"] as? Bool
                let tools = (capabilities?["tool_use"] as? JSONObject)?["supported"] as? Bool
                models.append(AIModel(
                    provider: id, id: model, name: row["display_name"] as? String ?? model,
                    summary: "Claude Messages API", vision: vision ?? model.hasPrefix("claude-"),
                    tools: tools ?? model.hasPrefix("claude-"),
                    contextLimit: row["max_input_tokens"] as? Int, outputLimit: row["max_tokens"] as? Int
                ))
            }
            cursor = nil
            if response["has_more"] as? Bool == true {
                guard let next = response["last_id"] as? String, seen.insert(next).inserted else {
                    throw ProviderError.invalidResponse
                }
                cursor = next
            }
        } while cursor != nil
        return models
    }

    func sendMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        let response = try await transport.json(makeRequest(request, key: key, streaming: false))
        emitMetadata(response, emit: emit)
        guard let blocks = response["content"] as? [JSONObject] else { throw ProviderError.invalidResponse }
        for block in blocks where block["type"] as? String == "text" {
            if let text = block["text"] as? String { emit(.text(text)) }
        }
        try checkStop(response["stop_reason"] as? String)
        emit(.completed)
    }

    func streamMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        try await transport.events(makeRequest(request, key: key, streaming: true)) { event in
            let data = try decode(Data(event.data.utf8))
            switch data["type"] as? String ?? event.name {
            case "message_start":
                if let message = data["message"] as? JSONObject { emitMetadata(message, emit: emit) }
            case "content_block_start":
                let block = data["content_block"] as? JSONObject
                if block?["type"] as? String == "text", let text = block?["text"] as? String, !text.isEmpty {
                    emit(.text(text))
                }
            case "content_block_delta":
                let delta = data["delta"] as? JSONObject
                if delta?["type"] as? String == "text_delta", let text = delta?["text"] as? String { emit(.text(text)) }
            case "message_delta":
                try checkStop((data["delta"] as? JSONObject)?["stop_reason"] as? String)
            case "message_stop":
                emit(.completed)
                return true
            case "error":
                switch (data["error"] as? JSONObject)?["type"] as? String {
                case "rate_limit_error": throw ProviderError.rateLimited
                case "overloaded_error", "api_error": throw ProviderError.unavailable
                default: throw ProviderError.interrupted
                }
            default: break
            }
            return false
        }
    }

    func makeRequest(_ request: ChatRequest, key: String, streaming: Bool) throws -> URLRequest {
        let messages: [JSONObject] = request.turns.map { turn in
            var content: [JSONObject] = turn.images.map {
                ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": $0.base64EncodedString()]]
            }
            if !turn.text.isEmpty { content.append(["type": "text", "text": turn.text]) }
            return ["role": turn.role.rawValue, "content": content]
        }
        var body: JSONObject = [
            "model": request.model.id, "messages": messages, "max_tokens": request.maximumOutput, "stream": streaming
        ]
        if !request.instructions.isEmpty { body["system"] = request.instructions }
        return try apiRequest(host: host, path: "/v1/messages", headers: headers(key), body: body, streamed: streaming)
    }

    private func headers(_ key: String) -> [String: String] {
        ["x-api-key": key, "anthropic-version": "2023-06-01"]
    }

    private func checkStop(_ reason: String?) throws {
        switch reason {
        case "max_tokens", "model_context_window_exceeded": throw ProviderError.outputLimit
        case "refusal": throw ProviderError.contentBlocked
        default: break
        }
    }
}
