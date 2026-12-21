import XCTest
@testable import NexusAI

final class ProviderTests: XCTestCase {
    @MainActor
    func testOpenAIAndGeminiTransmitOriginalProviderFiles() throws {
        let file = try ProviderInputFile(name: "report.docx", mimeType: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
                                         data: Data("fixture bytes".utf8))
        let turn = ChatRequest.Turn(role: .user, text: "Review this", images: [], files: [file])
        let openAI = OpenAIProvider(transport: FixtureTransport())
        let openBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(openAI.makeRequest(
            ChatRequest(model: AIModel(provider: .openAI, id: "model", name: "Model", summary: "", vision: true),
                        instructions: "", turns: [turn], maximumOutput: 128), key: "fixture", streaming: false).httpBody)) as? JSONObject)
        let openInput = try XCTUnwrap((openBody["input"] as? [JSONObject])?.first?["content"] as? [JSONObject])
        XCTAssertEqual(openInput.last?["type"] as? String, "input_file")
        XCTAssertEqual(openInput.last?["filename"] as? String, file.name)
        XCTAssertEqual(openInput.last?["file_data"] as? String,
                       "data:\(file.mimeType);base64," + file.data.base64EncodedString())

        let gemini = GeminiProvider(transport: FixtureTransport())
        let pdf = try ProviderInputFile(name: "scan.pdf", mimeType: "application/pdf", data: Data("pdf fixture".utf8))
        let geminiTurn = ChatRequest.Turn(role: .user, text: "Review this", images: [], files: [pdf])
        let geminiBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(gemini.makeRequest(
            ChatRequest(model: AIModel(provider: .gemini, id: "gemini-test", name: "Gemini", summary: "", vision: true),
                        instructions: "", turns: [geminiTurn], maximumOutput: 128), key: "fixture", streaming: false).httpBody)) as? JSONObject)
        let contents = try XCTUnwrap(geminiBody["contents"] as? [JSONObject])
        let parts = try XCTUnwrap(contents.first?["parts"] as? [JSONObject])
        let inline = try XCTUnwrap(parts.last?["inlineData"] as? JSONObject)
        XCTAssertEqual(inline["mimeType"] as? String, pdf.mimeType)
        XCTAssertEqual(inline["data"] as? String, pdf.data.base64EncodedString())
    }

    @MainActor
    func testPlanDiagnosticsRedactUnrecognizedFieldsAndKeepPartialText() async throws {
        let trace = PlanDiagnostics()
        trace.begin(model: "gpt-6-astra")
        let response = HTTPURLResponse(url: URL(string: "https://api.openai.com/v1/responses")!, statusCode: 200,
            httpVersion: nil, headerFields: ["Content-Type": "text/event-stream; charset=utf-8", "X-Request-ID": "req_fixture"])
        trace.received(try XCTUnwrap(response))
        let provider = OpenAIProvider(transport: fixture([
            #"{"type":"response.output_text.delta","delta":"hidden reply text"}"#,
            #"{"type":"error","error":{"code":"untrusted-sensitive-value"}}"#
        ]), planUsage: true, planDiagnostics: trace)
        var emitted: [GenerationEvent] = []
        do {
            try await provider.streamMessage(request(.openAI), key: "secret-fixture-key") { emitted.append($0) }
            XCTFail("Expected a failed plan response")
        } catch { XCTAssertTrue(error is ChatGPTPlanError) }
        XCTAssertEqual(emitted, [.text("hidden reply text")])
        XCTAssertEqual(trace.stage, .terminalEvent)
        XCTAssertTrue(trace.summary.contains("req_fixture"))
        XCTAssertTrue(trace.summary.contains("Code: other"))
        for secret in ["untrusted-sensitive-value", "secret-fixture-key", "hidden reply text", "api.openai.com"] {
            XCTAssertFalse(trace.summary.contains(secret))
        }
        let malformed = OpenAIProvider(transport: fixture(["not valid SSE JSON"]), planUsage: true, planDiagnostics: trace)
        do { try await malformed.streamMessage(request(.openAI), key: "fixture") { _ in }; XCTFail("Expected decoding error") }
        catch { XCTAssertEqual(error as? ProviderError, .invalidResponse) }
        XCTAssertEqual(trace.stage, .eventDecode)
    }

    @MainActor
    func testPlanSentinelWithoutCompletedEventRemainsInterrupted() async throws {
        let provider = OpenAIProvider(transport: fixture([
            #"{"type":"response.output_text.delta","delta":"Partial"}"#, "[DONE]"
        ]), planUsage: true)
        var emitted: [GenerationEvent] = []
        do { try await provider.streamMessage(request(.openAI), key: "fixture") { emitted.append($0) }; XCTFail("Expected interruption") }
        catch { XCTAssertEqual(error as? ProviderError, .interrupted) }
        XCTAssertEqual(emitted, [.text("Partial")])
    }

    @MainActor
    func testChatGPTPlanHasSeparateCatalogAndStreamingPayload() async throws {
        let provider = OpenAIProvider(transport: PlanFixtureTransport(), planUsage: true)
        let models = try await provider.availableModels("plan-bearer-fixture")
        XCTAssertEqual(models.map(\.id), ["gpt-6.2-sol"])
        XCTAssertEqual(models.first?.name, "Sol")
        let request = try provider.makeRequest(
            self.request(.openAI), key: "plan-bearer-fixture", streaming: false
        )
        XCTAssertEqual(request.url?.host, "api.openai.com")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer plan-bearer-fixture")
        let body = try decode(XCTUnwrap(request.httpBody))
        XCTAssertEqual(body["store"] as? Bool, false)
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertNil(body["max_output_tokens"])
        XCTAssertNil(body["previous_response_id"])
    }

    @MainActor
    func testChatGPTPlanPreservesDeltaWhenUsageLimitArrivesInStream() async throws {
        let provider = OpenAIProvider(transport: fixture([
            #"{"type":"response.output_text.delta","delta":"Partial"}"#,
            #"{"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}}"#
        ]), planUsage: true)
        var events: [GenerationEvent] = []
        do {
            try await provider.sendMessage(request(.openAI), key: "plan-bearer-fixture") { events.append($0) }
            XCTFail("The request should have ended at the usage limit")
        } catch { XCTAssertEqual(error as? ChatGPTPlanError, .usageLimit) }
        XCTAssertEqual(events, [.text("Partial")])
    }
    func testParserHandlesUTF8CRLFCommentsAndMultipleDataLines() throws {
        let fixture = "\u{FEFF}: keepalive\r\nevent: update\r\ndata: {\r\ndata: \"text\": \"ñ\"}\r\n\r\n"
        var parser = SSEParser()
        let events = try fixture.utf8.compactMap { try parser.receive($0) }
        XCTAssertEqual(events, [ServerEvent(name: "update", data: "{\n\"text\": \"ñ\"}")])
    }

    @MainActor
    func testRequestBodiesKeepAuthInHeadersAndEncodeImages() async throws {
        let transport = FixtureTransport()
        let openAI = OpenAIProvider(transport: transport)
        let anthropic = AnthropicProvider(transport: transport)
        let gemini = GeminiProvider(transport: transport)
        let key = "test-key-not-a-secret"
        for streaming in [false, true] {
            let openAIRequest = try openAI.makeRequest(request(.openAI), key: key, streaming: streaming)
            let anthropicRequest = try anthropic.makeRequest(request(.anthropic), key: key, streaming: streaming)
            let geminiRequest = try gemini.makeRequest(request(.gemini), key: key, streaming: streaming)
            XCTAssertEqual(openAIRequest.value(forHTTPHeaderField: "Authorization"), "Bearer " + key)
            XCTAssertEqual(anthropicRequest.value(forHTTPHeaderField: "x-api-key"), key)
            XCTAssertEqual(geminiRequest.value(forHTTPHeaderField: "x-goog-api-key"), key)
            XCTAssertEqual(geminiRequest.url?.query, streaming ? "alt=sse" : nil)
            for request in [openAIRequest, anthropicRequest, geminiRequest] {
                let body = try XCTUnwrap(request.httpBody)
                XCTAssertFalse(String(decoding: body, as: UTF8.self).contains(key))
                XCTAssertFalse(request.url?.absoluteString.contains(key) ?? true)
            }
            let body = try decode(XCTUnwrap(openAIRequest.httpBody))
            XCTAssertEqual(body["store"] as? Bool, false)
            XCTAssertEqual(body["stream"] as? Bool, streaming)
            XCTAssertEqual(body["max_output_tokens"] as? Int, 512)
            let history = try XCTUnwrap(body["input"] as? [JSONObject])
            XCTAssertEqual(history.first?["role"] as? String, "assistant")
            XCTAssertEqual(history.first?["content"] as? String, "Earlier response")
            let openAIImage = (history.last?["content"] as? [JSONObject])?.last
            XCTAssertEqual(openAIImage?["type"] as? String, "input_image")
            XCTAssertEqual(openAIImage?["image_url"] as? String, "data:image/jpeg;base64,aGVsbG8=")

            let anthropicBody = try decode(XCTUnwrap(anthropicRequest.httpBody))
            let anthropicTurn = (anthropicBody["messages"] as? [JSONObject])?.last
            let anthropicImage = (anthropicTurn?["content"] as? [JSONObject])?.first
            let source = anthropicImage?["source"] as? JSONObject
            XCTAssertEqual(anthropicImage?["type"] as? String, "image")
            XCTAssertEqual(source?["type"] as? String, "base64")
            XCTAssertEqual(source?["media_type"] as? String, "image/jpeg")
            XCTAssertEqual(source?["data"] as? String, "aGVsbG8=")

            let geminiBody = try decode(XCTUnwrap(geminiRequest.httpBody))
            let geminiTurn = (geminiBody["contents"] as? [JSONObject])?.last
            let geminiImage = (geminiTurn?["parts"] as? [JSONObject])?.last?["inlineData"] as? JSONObject
            XCTAssertEqual(geminiImage?["mimeType"] as? String, "image/jpeg")
            XCTAssertEqual(geminiImage?["data"] as? String, "aGVsbG8=")
        }
    }

    @MainActor
    func testAllAdaptersEmitTextAndTerminalEvents() async throws {
        let cases: [(any AIProvider, ProviderID)] = [
            (OpenAIProvider(transport: fixture([
                #"{"type":"response.output_text.delta","delta":"First"}"#,
                #"{"type":"response.completed"}"#
            ])), .openAI),
            (AnthropicProvider(transport: fixture([
                #"{"type":"content_block_delta","delta":{"type":"text_delta","text":"First"}}"#,
                #"{"type":"message_stop"}"#
            ])), .anthropic),
            (GeminiProvider(transport: fixture([
                #"{"candidates":[{"content":{"parts":[{"text":"First"}]}}]}"#,
                #"{"candidates":[{"finishReason":"STOP"}]}"#
            ])), .gemini)
        ]
        for (adapter, provider) in cases {
            var events: [GenerationEvent] = []
            try await adapter.streamMessage(request(provider), key: "key") { events.append($0) }
            XCTAssertEqual(events, [.text("First"), .completed], provider.rawValue)
        }
    }

    @MainActor
    func testPartialTextSurvivesPrematureEndAndErrorsPropagate() async throws {
        let input = request(.openAI)
        var events: [GenerationEvent] = []
        let interrupted = OpenAIProvider(transport: fixture([
            #"{"type":"response.output_text.delta","delta":"Partial"}"#
        ]))
        do {
            try await interrupted.streamMessage(input, key: "key") { events.append($0) }
            XCTFail("Missing terminal event was accepted")
        } catch { XCTAssertEqual(error as? ProviderError, .interrupted) }
        XCTAssertEqual(events, [.text("Partial")])
        for expected in [ProviderError.unauthorized, .rateLimited, .disconnected] {
            let rejected = OpenAIProvider(transport: FixtureTransport(error: expected))
            do {
                _ = try await rejected.validateCredentials("key")
                XCTFail("Expected provider error")
            } catch { XCTAssertEqual(error as? ProviderError, expected) }
        }
    }

    @MainActor
    func testCancelledFixtureStopsBeforeEmitting() async {
        let input = request(.openAI)
        let provider = OpenAIProvider(transport: fixture([#"{"type":"response.completed"}"#]))
        let task = Task {
            try await Task.sleep(nanoseconds: 20_000_000)
            try await provider.streamMessage(input, key: "key") { _ in XCTFail("Emitted after Stop") }
        }
        task.cancel()
        do { try await task.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
    }

    private func request(_ provider: ProviderID) -> ChatRequest {
        ChatRequest(
            model: AIModel(provider: provider, id: "model-test", name: "Test", summary: "", vision: false),
            instructions: "Be helpful.",
            turns: [
                .init(role: .assistant, text: "Earlier response", images: []),
                .init(role: .user, text: "Describe this", images: [Data("hello".utf8)])
            ],
            maximumOutput: 512
        )
    }

    private func fixture(_ events: [String]) -> FixtureTransport {
        FixtureTransport(stream: events.map { ServerEvent(name: nil, data: $0) })
    }
}

private struct PlanFixtureTransport: ProviderTransport {
    func json(_ request: URLRequest) async throws -> JSONObject {
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer plan-bearer-fixture")
        return ["models": [
            ["slug": "gpt-6.2-sol", "display_name": "Sol", "visibility": "list"],
            ["slug": "gpt-hidden", "display_name": "Hidden", "visibility": "hide"]
        ]]
    }

    func events(_ request: URLRequest, consume: @MainActor (ServerEvent) throws -> Bool) async throws {
        XCTFail("Unexpected network path")
    }
}

private struct FixtureTransport: ProviderTransport {
    var stream: [ServerEvent] = []
    var error: ProviderError? = nil

    func json(_ request: URLRequest) async throws -> JSONObject {
        if let error { throw error }
        return [:]
    }

    func events(_ request: URLRequest, consume: @MainActor (ServerEvent) throws -> Bool) async throws {
        if let error { throw error }
        for event in stream {
            try Task.checkCancellation()
            if try await consume(event) { return }
        }
        throw ProviderError.interrupted
    }
}
