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
                let serverTools = capabilities?["server_tools"] as? JSONObject
                let execution = (serverTools?["code_execution"] as? JSONObject)?["supported"] as? Bool
                models.append(AIModel(
                    provider: id, id: model, name: row["display_name"] as? String ?? model,
                    summary: "Claude Messages API", vision: vision ?? model.hasPrefix("claude-"),
                    tools: tools ?? model.hasPrefix("claude-"),
                    contextLimit: row["max_input_tokens"] as? Int, outputLimit: row["max_tokens"] as? Int,
                    codeExecution: execution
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
        if let error = response["error"] as? JSONObject {
            throw ProviderError.fromPayload(error, fallback: .invalidResponse)
        }
        emitMetadata(response, emit: emit)
        guard let blocks = response["content"] as? [JSONObject] else { throw ProviderError.invalidResponse }
        var files: [String] = []
        for block in blocks {
            try consume(block, allowFiles: request.generateFiles, files: &files, emit: emit)
        }
        try checkStop(response["stop_reason"] as? String)
        try await finish(files, key: key, emit: emit)
    }

    func streamMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        var files: [String] = []
        try await transport.events(makeRequest(request, key: key, streaming: true)) { event in
            let data = try decode(Data(event.data.utf8))
            switch data["type"] as? String ?? event.name {
            case "message_start":
                if let message = data["message"] as? JSONObject { emitMetadata(message, emit: emit) }
            case "content_block_start":
                if let block = data["content_block"] as? JSONObject {
                    try consume(block, allowFiles: request.generateFiles, files: &files, emit: emit)
                }
            case "content_block_delta":
                let delta = data["delta"] as? JSONObject
                if delta?["type"] as? String == "text_delta", let text = delta?["text"] as? String { emit(.text(text)) }
            case "message_delta":
                try checkStop((data["delta"] as? JSONObject)?["stop_reason"] as? String)
            case "message_stop":
                return true
            case "error":
                throw ProviderError.fromPayload(data["error"] as? JSONObject, fallback: .interrupted)
            default: break
            }
            return false
        }
        try await finish(files, key: key, emit: emit)
    }

    private func consume(_ block: JSONObject, allowFiles: Bool, files: inout [String],
                         emit: (GenerationEvent) -> Void) throws {
        if block["type"] as? String == "text", let text = block["text"] as? String, !text.isEmpty {
            emit(.text(text))
        }
        guard allowFiles, block["type"] as? String == "bash_code_execution_tool_result",
              let result = block["content"] as? JSONObject,
              result["type"] as? String == "bash_code_execution_result" else { return }
        for item in result["content"] as? [JSONObject] ?? [] {
            guard let id = item["file_id"] as? String, MediaBatch.validID(id) else { throw ProviderError.invalidMedia }
            if files.contains(id) { continue }
            guard files.count < GeneratedMedia.maximumCount else { throw ProviderError.mediaTooLarge }
            files.append(id)
        }
    }

    private func finish(_ files: [String], key: String, emit: (GenerationEvent) -> Void) async throws {
        var batch = MediaBatch()
        for id in files {
            try Task.checkCancellation()
            let path = "/v1/files/" + id
            let row = try await transport.json(apiRequest(host: host, path: path, headers: headers(key)))
            guard row["id"] as? String == id, row["downloadable"] as? Bool == true,
                  let name = row["filename"] as? String else { throw ProviderError.invalidMedia }
            var request = try apiRequest(host: host, path: path + "/content", headers: headers(key))
            request.setValue("*/*", forHTTPHeaderField: "Accept")
            try batch.download(request, name: name, type: row["mime_type"] as? String ?? "")
        }
        try await batch.finish(using: transport, emit: emit)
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
        if request.generateFiles {
            guard request.model.codeExecution == true else { throw ProviderError.unsupportedOutput }
            body["tools"] = [["type": "code_execution_20250825", "name": "code_execution"]]
        }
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
        case "pause_turn": throw ProviderError.interrupted
        default: break
        }
    }
}
