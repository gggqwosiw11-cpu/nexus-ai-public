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
        }.sorted {
            if $0.isImageGenerationModel != $1.isImageGenerationModel { return !$0.isImageGenerationModel }
            return $0.id.localizedStandardCompare($1.id) == .orderedDescending
        }
    }

    func sendMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        if planUsage {
            try await streamMessage(request, key: key, emit: emit)
            return
        }
        let response = try await transport.json(makeRequest(request, key: key, streaming: false))
        if let error = response["error"] as? JSONObject {
            throw ProviderError.fromPayload(error, fallback: .interrupted)
        }
        emitMetadata(response, emit: emit)
        var media = OpenAIMedia()
        if request.model.isImageGenerationModel {
            for image in response["data"] as? [JSONObject] ?? [] {
                guard let value = (image["b64_json"] ?? image["url"]) as? String else { throw ProviderError.invalidMedia }
                try media.batch.add(value, origin: URL(string: "https://" + host), isImage: true)
            }
            guard !media.batch.isEmpty else { throw ProviderError.invalidMedia }
            try await media.batch.finish(using: transport, emit: emit)
            return
        }
        let output = (response["output"] as? [JSONObject] ?? [])
            .flatMap { $0["content"] as? [JSONObject] ?? [] }
        for content in output {
            if content["type"] as? String == "output_text", let text = content["text"] as? String {
                emit(.text(text))
            }
        }
        if output.contains(where: { $0["type"] as? String == "refusal" }) { throw ProviderError.contentBlocked }
        try finish(response)
        try media.collect(response, key: key, allowFiles: request.generateFiles)
        try await media.batch.finish(using: transport, emit: emit)
    }

    func streamMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        if request.model.isImageGenerationModel && !planUsage {
            try await sendMessage(request, key: key, emit: emit)
            return
        }
        var media = OpenAIMedia()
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
            case "response.output_item.done":
                if let item = data["item"] as? JSONObject {
                    try media.collectItem(item, key: key, allowFiles: request.generateFiles)
                }
            case "response.completed":
                if let response = data["response"] as? JSONObject {
                    try media.collect(response, key: key, allowFiles: request.generateFiles)
                }
                planDiagnostics?.advance(.complete)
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
                throw ProviderError.fromPayload(error ?? data, fallback: .interrupted)
            default: break
            }
            return false
        }
        try await media.batch.finish(using: transport, emit: emit)
    }

    func makeRequest(_ request: ChatRequest, key: String, streaming: Bool) throws -> URLRequest {
        if request.model.isImageGenerationModel {
            guard !planUsage, !request.generateFiles, let turn = request.turns.last, turn.role == .user, turn.files.isEmpty,
                  !turn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ProviderError.unsupportedOutput
            }
            let prompt = [request.instructions, turn.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
            var body: JSONObject = ["model": request.model.id, "prompt": prompt, "n": 1]
            if !turn.images.isEmpty {
                body["images"] = turn.images.map { ["image_url": "data:image/jpeg;base64," + $0.base64EncodedString()] }
            }
            let path = turn.images.isEmpty ? "/v1/images/generations" : "/v1/images/edits"
            return try apiRequest(host: host, path: path, headers: headers(key), body: body)
        }
        let input: [JSONObject] = request.turns.map { turn in
            if (turn.images.isEmpty && turn.files.isEmpty) || turn.role == .assistant {
                return ["role": turn.role.rawValue, "content": turn.text]
            }
            var content: [JSONObject] = []
            if !turn.text.isEmpty {
                content.append(["type": "input_text", "text": turn.text])
            }
            content += turn.images.map {
                ["type": "input_image", "image_url": "data:image/jpeg;base64," + $0.base64EncodedString(), "detail": "auto"]
            }
            content += turn.files.map { file in
                ["type": "input_file", "filename": file.name,
                 "file_data": "data:\(file.mimeType);base64," + file.data.base64EncodedString()]
            }
            return ["role": turn.role.rawValue, "content": content]
        }
        var body: JSONObject = [
            "model": request.model.id, "input": input, "store": false,
            "stream": planUsage || streaming
        ]
        if request.generateFiles {
            guard !planUsage, request.model.tools else { throw ProviderError.unsupportedOutput }
            body["tools"] = [["type": "code_interpreter", "container": ["type": "auto"]] as JSONObject]
        }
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

/// Responses repeats output items in response.completed after output_item.done.
/// Trust only container citations from a requested tool, never links inside model text.
private struct OpenAIMedia {
    var batch = MediaBatch()
    private var seenImages = Set<String>()
    private var seenFiles = Set<String>()

    mutating func collect(_ response: JSONObject, key: String, allowFiles: Bool) throws {
        for item in response["output"] as? [JSONObject] ?? [] {
            try collectItem(item, key: key, allowFiles: allowFiles)
        }
    }

    mutating func collectItem(_ item: JSONObject, key: String, allowFiles: Bool) throws {
        if item["type"] as? String == "image_generation_call", let data = item["result"] as? String {
            if let id = item["id"] as? String, !seenImages.insert(id).inserted { return }
            try batch.add(data, isImage: true)
        }
        guard allowFiles else { return }
        for content in item["content"] as? [JSONObject] ?? [] {
            for link in content["annotations"] as? [JSONObject] ?? [] where link["type"] as? String == "container_file_citation" {
                guard let container = link["container_id"] as? String, MediaBatch.validID(container),
                      let file = link["file_id"] as? String, MediaBatch.validID(file),
                      let name = link["filename"] as? String else { throw ProviderError.invalidMedia }
                guard seenFiles.insert(container + "/" + file).inserted else { continue }
                var request = try apiRequest(host: "api.openai.com", path: "/v1/containers/\(container)/files/\(file)/content",
                                             headers: ["Authorization": "Bearer " + key])
                request.setValue("*/*", forHTTPHeaderField: "Accept")
                try batch.download(request, name: name, type: "")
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
        if id.hasPrefix("gpt-image-") {
            return AIModel(provider: .openAI, id: id, name: id, summary: "Image generation and edits · API",
                           vision: true, streaming: false)
        }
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
