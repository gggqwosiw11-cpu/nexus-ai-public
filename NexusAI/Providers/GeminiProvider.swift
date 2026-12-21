import Foundation

struct GeminiProvider: AIProvider {
    let id = ProviderID.gemini
    let transport: ProviderTransport
    private let host = "generativelanguage.googleapis.com"

    func availableModels(_ key: String) async throws -> [AIModel] {
        var cursor: String?
        var seen = Set<String>()
        var models: [AIModel] = []
        repeat {
            let query = cursor.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? []
            let response = try await transport.json(apiRequest(host: host, path: "/v1beta/models", query: query, headers: headers(key)))
            guard let rows = response["models"] as? [JSONObject] else { throw ProviderError.invalidResponse }
            for row in rows {
                guard let resource = row["name"] as? String, resource.hasPrefix("models/gemini-"),
                      let methods = row["supportedGenerationMethods"] as? [String],
                      methods.contains("generateContent") else { continue }
                let model = String(resource.dropFirst("models/".count))
                let unsupported = ["-tts", "-native-audio", "-live", "-embedding", "-robotics", "-computer-use"]
                guard !unsupported.contains(where: { model.contains($0) }) else { continue }
                let modalities = (row["inputModalities"] as? [String])?.map { $0.uppercased() }
                var choice = AIModel(
                    provider: id, id: model, name: row["displayName"] as? String ?? model,
                    summary: row["description"] as? String ?? "Gemini Generate Content API",
                    vision: modalities?.contains("IMAGE") ?? model.hasPrefix("gemini-"),
                    tools: true, contextLimit: row["inputTokenLimit"] as? Int, outputLimit: row["outputTokenLimit"] as? Int
                )
                // Explicit image selections use non-streaming GenerateContent. Some models
                // split image chunks across events and do not support maxOutputTokens.
                if choice.isImageGenerationModel {
                    choice.streaming = false
                    choice.tools = false
                }
                models.append(choice)
            }
            cursor = response["nextPageToken"] as? String
            if let cursor, !seen.insert(cursor).inserted { throw ProviderError.invalidResponse }
        } while cursor != nil
        return models.filter { !$0.isImageGenerationModel } + models.filter(\.isImageGenerationModel)
    }

    func sendMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        let response = try await transport.json(makeRequest(request, key: key, streaming: false))
        var media = MediaBatch()
        guard try consume(response, media: &media, emit: emit) else { throw ProviderError.interrupted }
        try await media.finish(using: transport, emit: emit)
    }

    func streamMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        if request.model.isImageGenerationModel {
            try await sendMessage(request, key: key, emit: emit)
            return
        }
        var media = MediaBatch()
        try await transport.events(makeRequest(request, key: key, streaming: true)) { event in
            try consume(decode(Data(event.data.utf8)), media: &media, emit: emit)
        }
        try await media.finish(using: transport, emit: emit)
    }

    func makeRequest(_ request: ChatRequest, key: String, streaming: Bool) throws -> URLRequest {
        let model = request.model.id
        guard !model.isEmpty, model.utf8.count < 150,
              model.utf8.allSatisfy({ (45...46).contains($0) || (48...57).contains($0) || (65...90).contains($0) || $0 == 95 || (97...122).contains($0) }),
              model != ".", model != ".." else { throw ProviderError.noModel }
        let contents: [JSONObject] = request.turns.map { turn in
            var parts: [JSONObject] = turn.images.map {
                ["inlineData": ["mimeType": "image/jpeg", "data": $0.base64EncodedString()]]
            }
            parts += turn.files.map { ["inlineData": ["mimeType": $0.mimeType, "data": $0.data.base64EncodedString()]] }
            if !turn.text.isEmpty { parts.insert(["text": turn.text], at: 0) }
            return ["role": turn.role == .assistant ? "model" : "user", "parts": parts]
        }
        guard !request.generateFiles else { throw ProviderError.unsupportedOutput }
        var generation: JSONObject = ["candidateCount": 1]
        if request.model.isImageGenerationModel {
            generation["responseModalities"] = ["TEXT", "IMAGE"]
        } else {
            generation["maxOutputTokens"] = request.maximumOutput
        }
        var body: JSONObject = ["contents": contents, "generationConfig": generation]
        if !request.instructions.isEmpty { body["systemInstruction"] = ["parts": [["text": request.instructions]]] }
        let method = streaming ? "streamGenerateContent" : "generateContent"
        let query = streaming ? [URLQueryItem(name: "alt", value: "sse")] : []
        return try apiRequest(host: host, path: "/v1beta/models/\(model):\(method)", query: query, headers: headers(key), body: body, streamed: streaming)
    }

    private func headers(_ key: String) -> [String: String] { ["x-goog-api-key": key] }

    private func consume(_ response: JSONObject, media: inout MediaBatch, emit: (GenerationEvent) -> Void) throws -> Bool {
        if let model = response["modelVersion"] as? String { emit(.metadata("resolvedModel", model)) }
        if let id = response["responseId"] as? String { emit(.metadata("requestID", id)) }
        if let error = response["error"] as? JSONObject {
            throw ProviderError.fromPayload(error, fallback: .interrupted)
        }
        if let feedback = response["promptFeedback"] as? JSONObject, feedback["blockReason"] as? String != nil {
            throw ProviderError.contentBlocked
        }
        guard let candidate = (response["candidates"] as? [JSONObject])?.first else { return false }
        let parts = (candidate["content"] as? JSONObject)?["parts"] as? [JSONObject] ?? []
        for part in parts where part["thought"] as? Bool != true {
            if let text = part["text"] as? String { emit(.text(text)) }
            if let inline = (part["inlineData"] ?? part["inline_data"]) as? JSONObject {
                guard let data = inline["data"] as? String else { throw ProviderError.invalidMedia }
                try media.add(data, name: (inline["displayName"] ?? inline["display_name"]) as? String ?? "",
                              type: (inline["mimeType"] ?? inline["mime_type"]) as? String ?? "")
            }
            if let file = (part["fileData"] ?? part["file_data"]) as? JSONObject {
                guard let uri = (file["fileUri"] ?? file["file_uri"]) as? String else { throw ProviderError.invalidMedia }
                try media.add(uri, name: file["displayName"] as? String ?? "",
                              type: (file["mimeType"] ?? file["mime_type"]) as? String ?? "",
                              origin: URL(string: "https://" + host))
            }
        }
        switch candidate["finishReason"] as? String {
        case "STOP":
            return true
        case "MAX_TOKENS": throw ProviderError.outputLimit
        case "NO_IMAGE", "IMAGE_OTHER": throw ProviderError.unsupportedOutput
        case "IMAGE_SAFETY", "IMAGE_PROHIBITED_CONTENT", "IMAGE_RECITATION", "SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII": throw ProviderError.contentBlocked
        case nil, "FINISH_REASON_UNSPECIFIED": return false
        default: throw ProviderError.interrupted
        }
    }
}
