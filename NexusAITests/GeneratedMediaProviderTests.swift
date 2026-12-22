import XCTest
import UIKit
@testable import NexusAI

final class GeneratedMediaProviderTests: XCTestCase {
    @MainActor private func image() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 4, height: 3)).pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 3))
        }
    }

    private func request(_ id: String, _ provider: ProviderID = .openAI) -> ChatRequest {
        ChatRequest(model: AIModel(provider: provider, id: id, name: id, summary: "", vision: true, tools: true),
                    instructions: "", turns: [.init(role: .user, text: "Make this", images: [])], maximumOutput: 512)
    }

    @MainActor
    func testMediaValidationNormalizesNamesRejectsInvalidImagesAndBoundsData() async throws {
        let data = image()
        let media = try GeneratedMedia(name: "../private/graph.exe", mimeType: "image/png", data: data)
        XCTAssertEqual(media.name, "graph.png")
        XCTAssertEqual(media.data, data)
        XCTAssertThrowsError(try GeneratedMedia(name: "fake.png", mimeType: "image/png", data: Data("fake".utf8)))
        XCTAssertThrowsError(try GeneratedMedia(name: "fake.pdf", mimeType: "application/pdf", data: data))
        XCTAssertThrowsError(try GeneratedMedia(name: "fake.txt", mimeType: "text/plain", data: Data([0, 0xFF])))
        XCTAssertThrowsError(try GeneratedMedia(name: "large.pdf", mimeType: "application/pdf",
                                                data: Data(count: GeneratedMedia.maximumBytes + 1)))
        XCTAssertThrowsError(try GeneratedMedia(name: "unsafe.svg", mimeType: "image/svg+xml", data: Data("<svg/>".utf8)))
    }

    @MainActor
    func testGeminiModelDiscoveryAndMixedImageReplyExcludesThoughts() async throws {
        let transport = MediaFixture()
        let provider = GeminiProvider(transport: transport)
        transport.reply = ["models": ["gemini-3.1-flash-image", "gemini-text"].map {
            ["name": "models/" + $0, "supportedGenerationMethods": ["generateContent"]] as JSONObject
        }]
        let models = try await provider.availableModels("test")
        XCTAssertEqual(models.map(\.id), ["gemini-text", "gemini-3.1-flash-image"])
        let input = request("gemini-3.1-flash-image", .gemini)
        let bytes = image()
        let inline = ["data": bytes.base64EncodedString(), "mimeType": "image/png", "displayName": "map.png"]
        let parts: [JSONObject] = [["text": "Map"], ["thought": true, "inlineData": inline], ["inlineData": inline]]
        transport.reply = ["candidates": [["content": ["parts": parts], "finishReason": "STOP"] as JSONObject]]
        var events: [GenerationEvent] = []
        try await provider.sendMessage(input, key: "test") { events.append($0) }
        let body = try decode(XCTUnwrap(transport.requests.last?.httpBody))
        let config = try XCTUnwrap(body["generationConfig"] as? JSONObject)
        XCTAssertEqual(config["responseModalities"] as? [String], ["TEXT", "IMAGE"])
        XCTAssertNil(config["maxOutputTokens"])
        XCTAssertEqual(events, [.text("Map"), .media(try GeneratedMedia(name: "map.png", mimeType: "image/png", data: bytes)), .completed])
    }

    @MainActor
    func testImageModelUsesImagesAPIWithoutAddingToolsToOrdinaryChat() async throws {
        let transport = MediaFixture()
        let provider = OpenAIProvider(transport: transport)
        let bytes = image()
        transport.reply = ["data": [["b64_json": bytes.base64EncodedString()]]]
        var events: [GenerationEvent] = []
        try await provider.streamMessage(request("gpt-image-1"), key: "test") { events.append($0) }
        XCTAssertEqual(transport.requests.last?.url?.path, "/v1/images/generations")
        XCTAssertEqual(events.count, 2)
        guard case .media(let item) = events.first else { return XCTFail("No image") }
        XCTAssertEqual(item.data, bytes)
        XCTAssertEqual(events.last, .completed)
        let edit = ChatRequest(model: request("gpt-image-1").model, instructions: "",
                               turns: [.init(role: .user, text: "Edit", images: [Data([1, 2])])], maximumOutput: 512)
        let editRequest = try provider.makeRequest(edit, key: "test", streaming: false)
        XCTAssertEqual(editRequest.url?.path, "/v1/images/edits")
        let editBody = try decode(XCTUnwrap(editRequest.httpBody))
        XCTAssertEqual((editBody["images"] as? [JSONObject])?.first?["image_url"] as? String, "data:image/jpeg;base64,AQI=")
        let ordinary = try provider.makeRequest(request("gpt-4.1"), key: "test", streaming: false)
        XCTAssertNil(try decode(XCTUnwrap(ordinary.httpBody))["tools"])
    }

    @MainActor
    func testContainerCitationsDownloadOnceFromAuthenticatedAPIAndOnlyOnOptIn() async throws {
        let transport = MediaFixture()
        let provider = OpenAIProvider(transport: transport)
        let citation = ["type": "container_file_citation", "container_id": "cntr_1", "file_id": "cfile_1", "filename": "map.csv"]
        let item: JSONObject = ["type": "message", "id": "out_1",
                                "content": [["type": "output_text", "annotations": [citation]] as JSONObject]]
        transport.eventsToSend = [
            ["type": "response.output_item.done", "item": item],
            ["type": "response.completed", "response": ["output": [item]]]
        ]
        transport.bytes = Data("a,b\n1,2".utf8)
        var input = request("gpt-4.1")
        input.generateFiles = true
        var events: [GenerationEvent] = []
        try await provider.streamMessage(input, key: "fixture") { events.append($0) }
        let body = try decode(XCTUnwrap(transport.requests.first?.httpBody))
        XCTAssertEqual((body["tools"] as? [JSONObject])?.first?["type"] as? String, "code_interpreter")
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertEqual(transport.requests.last?.url?.absoluteString, "https://api.openai.com/v1/containers/cntr_1/files/cfile_1/content")
        XCTAssertEqual(transport.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
        XCTAssertEqual(events, [.media(try GeneratedMedia(name: "map.csv", mimeType: "text/csv", data: transport.bytes)), .completed])
        let plan = OpenAIProvider(transport: transport, planUsage: true)
        XCTAssertThrowsError(try plan.makeRequest(input, key: "test", streaming: true))
    }

    @MainActor
    func testAnthropicOptInGetsToolOutputFromFilesAPI() async throws {
        let transport = MediaFixture()
        let provider = AnthropicProvider(transport: transport)
        transport.reply = ["data": [["id": "claude-tool", "capabilities": ["server_tools": ["code_execution": ["supported": true]]]] as JSONObject]]
        let catalog = try await provider.availableModels("test")
        let model = try XCTUnwrap(catalog.first)
        XCTAssertEqual(model.codeExecution, true)
        var input = ChatRequest(model: model, instructions: "", turns: [.init(role: .user, text: "Make CSV", images: [])], maximumOutput: 512)
        let plain = try provider.makeRequest(input, key: "test", streaming: false)
        XCTAssertNil(try decode(XCTUnwrap(plain.httpBody))["tools"])
        input.generateFiles = true
        let result: JSONObject = ["type": "bash_code_execution_result", "content": [["file_id": "file_123"]]]
        let block: JSONObject = ["type": "bash_code_execution_tool_result", "content": result]
        transport.eventsToSend = [["type": "content_block_start", "content_block": block], ["type": "message_stop"]]
        transport.reply = ["id": "file_123", "mime_type": "text/csv", "filename": "list.csv", "downloadable": true]
        transport.bytes = Data("a,b".utf8)
        var events: [GenerationEvent] = []
        try await provider.streamMessage(input, key: "fixture") { events.append($0) }
        XCTAssertEqual(transport.requests.last?.url?.absoluteString, "https://api.anthropic.com/v1/files/file_123/content")
        XCTAssertEqual(transport.requests.last?.value(forHTTPHeaderField: "x-api-key"), "fixture")
        XCTAssertEqual(events, [.media(try GeneratedMedia(name: "list.csv", mimeType: "text/csv", data: transport.bytes)), .completed])
    }

    @MainActor
    func testCustomMediaOnlyDeltaAndSameOriginDownloadWithoutBearer() async throws {
        let transport = MediaFixture()
        let adapter = CustomChatProvider(configuration: CustomProvider(name: "Fixture", baseURL: "https://api.example.com/v1"),
                                         headers: ["x-key": "private"], transport: transport)
        let bytes = image()
        let delta: JSONObject = ["images": [["image_url": ["url": "data:image/png;base64," + bytes.base64EncodedString()]]]]
        transport.eventsToSend = [["choices": [["delta": delta, "finish_reason": "stop"] as JSONObject]]]
        var events: [GenerationEvent] = []
        try await adapter.streamMessage(request("custom"), key: "test") { events.append($0) }
        guard case .media(let media) = events.first else { return XCTFail("Missing streamed image") }
        XCTAssertEqual(media.data, bytes)
        XCTAssertEqual(events.last, .completed)
        transport.bytes = bytes
        for host in ["api.example.com", "other.example.com"] {
            let item = ["type": "image_url", "image_url": ["url": "https://" + host + "/map.png"]] as JSONObject
            transport.reply = ["choices": [["message": ["content": [item]], "finish_reason": "stop"] as JSONObject]]
            do {
                try await adapter.sendMessage(request("custom"), key: "test") { _ in }
                XCTAssertEqual(host, "api.example.com")
                XCTAssertEqual(transport.requests.last?.url?.path, "/map.png")
                XCTAssertNil(transport.requests.last?.value(forHTTPHeaderField: "Authorization"))
                XCTAssertNil(transport.requests.last?.value(forHTTPHeaderField: "x-key"))
            } catch {
                XCTAssertEqual(host, "other.example.com")
                XCTAssertEqual(transport.requests.last?.url?.path, "/v1/chat/completions")
            }
        }
    }

    func testMediaBatchRejectsMalformedOrOversizedInputsAndUntrustedURLs() async throws {
        var media = MediaBatch()
        let origin = URL(string: "https://provider.example")
        for value in ["https://different.example/a.png", "https://provider.example:8000/a.png",
                      "https://user:pass@provider.example/a.png", "https://provider.example/a.png#bad"] {
            XCTAssertThrowsError(try media.add(value, origin: origin))
        }
        let text = Data("a,b".utf8).base64EncodedString()
        for _ in 0..<GeneratedMedia.maximumCount {
            try media.add(text, name: "test.csv", type: "text/csv")
        }
        XCTAssertThrowsError(try media.add(text)) { XCTAssertEqual($0 as? ProviderError, .mediaTooLarge) }
        var invalid = MediaBatch()
        try invalid.add("not a base64 string", name: "test.csv")
        do {
            _ = try await invalid.resolve(using: MediaFixture())
            XCTFail("Accepted invalid base64")
        } catch { XCTAssertEqual(error as? ProviderError, .invalidMedia) }
    }

    @MainActor
    func testVPSMediaOnlyCompletionAndResume() async throws {
        let transport = MediaFixture()
        let client = VPSClient(VPSConnection(endpoint: "https://example.com:8443", fingerprint: String(repeating: "1", count: 64),
                                             token: String(repeating: "a", count: 32)), transport: transport)
        let chat = Conversation(title: "Media", provider: .openAI, model: "auto", hybridRoute: .vps)
        let data = Data("one".utf8)
        transport.reply = ["status": "done", "text": "",
                           "media": [["name": "answer.txt", "mimeType": "text/plain", "data": data.base64EncodedString()]]]
        var output: [GeneratedMedia] = []
        let text = try await client.run(id: UUID(), conversation: chat, turn: nil, media: { output.append($0) }) { _ in }
        XCTAssertEqual(text, "")
        XCTAssertEqual(output, [try GeneratedMedia(name: "answer.txt", mimeType: "text/plain", data: data)])
        XCTAssertEqual(transport.requests.compactMap(\.httpMethod), ["GET"])

        let png = await image()
        transport.reply = ["status": "done", "text": "Generated attachment",
                           "files": [["name": "image-1.png", "data": png.base64EncodedString()]]]
        let gemini = Conversation(title: "Media", provider: .gemini, model: "auto", hybridRoute: .vps)
        output.removeAll()
        _ = try await client.run(id: UUID(), conversation: gemini, turn: nil, media: { output.append($0) }) { _ in }
        XCTAssertEqual(output.first?.data, png)
        XCTAssertEqual(output.first?.mimeType, "image/png")
    }
}

private final class MediaFixture: ProviderTransport {
    var requests: [URLRequest] = []
    var reply: JSONObject = [:]
    var eventsToSend: [JSONObject] = []
    var bytes = Data()

    func json(_ request: URLRequest) async throws -> JSONObject {
        requests.append(request)
        return reply
    }

    func binary(_ request: URLRequest, maximumBytes: Int) async throws -> Data {
        requests.append(request)
        return bytes
    }

    func events(_ request: URLRequest, consume: @MainActor (ServerEvent) throws -> Bool) async throws {
        requests.append(request)
        for event in eventsToSend {
            let data = try JSONSerialization.data(withJSONObject: event)
            if try await consume(ServerEvent(name: nil, data: String(decoding: data, as: UTF8.self))) { return }
        }
        throw ProviderError.interrupted
    }
}
