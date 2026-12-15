import XCTest
@testable import NexusAI

final class ResponseTransportTests: XCTestCase {
    @MainActor
    func testHeaderlessResponsesReachTerminalEventForBothReportedModels() async throws {
        for path in ["gpt-6.2-sol", "gpt-5.6-luna", "mixed-header"] {
            let diagnostics = PlanDiagnostics()
            diagnostics.begin(model: path)
            let transport = transport(diagnostics)
            var events: [String] = []
            try await transport.events(request(path)) { item in
                let type = try decode(Data(item.data.utf8))["type"] as? String ?? "none"
                events.append(type)
                return type == "response.completed"
            }
            XCTAssertEqual(events, ["response.output_text.delta", "response.completed"])
            XCTAssertTrue(diagnostics.summary.contains("Detected format: SSE"))
            XCTAssertTrue(diagnostics.summary.contains(path == "mixed-header" ? "Content type: text/event-stream" : "Content type: none"))
            XCTAssertTrue(diagnostics.summary.contains("Request ID: req_fixture"))
            XCTAssertFalse(diagnostics.summary.contains("parameter-secret"))
        }
    }

    @MainActor
    func testHeaderlessJSONAndStreamingProtocolFailures() async throws {
        let diagnostics = PlanDiagnostics()
        let adapter = transport(diagnostics)
        let json = try await adapter.json(request("json"))
        XCTAssertEqual(json["status"] as? String, "completed")
        for (path, expected) in [("json", OpenAIStreamError.unexpectedJSON), ("html", .html), ("bad", .unrecognizedSSE), ("empty", .empty)] {
            diagnostics.begin(model: "gpt-6.2-sol")
            do {
                try await adapter.events(request(path)) { _ in XCTFail("Unexpected delivery"); return true }
                XCTFail("Invalid stream was accepted")
            } catch {
                XCTAssertEqual(error as? OpenAIStreamError, expected)
                XCTAssertTrue(diagnostics.summary.contains("Parsing reason: \(expected.rawValue)"))
            }
        }
        diagnostics.begin(model: "gpt-6.2-sol")
        do {
            try await adapter.events(request("limit")) { _ in XCTFail("Unexpected delivery"); return true }
            XCTFail("Structured error was accepted")
        } catch { XCTAssertEqual(error as? ChatGPTPlanError, .usageLimit) }
        XCTAssertTrue(diagnostics.summary.contains("Detected format: JSON"))
        XCTAssertFalse(diagnostics.summary.contains("private text"))
    }

    @MainActor
    func testBinaryDownloadBoundsActualReceivedBytesEvenWithoutContentLength() async throws {
        let adapter = transport(PlanDiagnostics())
        let content = try await adapter.binary(request("json"), maximumBytes: 1024)
        XCTAssertEqual(try decode(content)["status"] as? String, "completed")
        do {
            _ = try await adapter.binary(request("json"), maximumBytes: 5)
            XCTFail("Read beyond the media download limit")
        } catch { XCTAssertEqual(error as? ProviderError, .mediaTooLarge) }
    }

    @MainActor
    func testValidPrefixWithNoTerminalRemainsInterrupted() async throws {
        var frames = 0
        do {
            try await transport(PlanDiagnostics()).events(request("interrupted")) { _ in frames += 1; return false }
            XCTFail("Partial stream accepted")
        } catch { XCTAssertEqual(error as? ProviderError, .interrupted) }
        XCTAssertEqual(frames, 1)
    }

    @MainActor
    func testNativeImageRejectionIsClassifiedWithoutExposingProviderBody() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ResponseFixtureProtocol.self]
        let adapter = HTTPProviderTransport(session: URLSession(configuration: configuration))
        let cases: [(String, ProviderError)] = [
            ("image-rejected", .incompatibleImages),
            ("payload-rejected", .rejected(415))
        ]
        for (path, expected) in cases {
            do {
                _ = try await adapter.json(request(path))
                XCTFail("Rejected JSON was accepted")
            } catch {
                XCTAssertEqual(error as? ProviderError, expected)
                XCTAssertFalse(error.localizedDescription.contains("private payload"))
            }
            do {
                try await adapter.events(request(path)) { _ in XCTFail("Rejected event was emitted"); return true }
                XCTFail("Rejected stream was accepted")
            } catch {
                XCTAssertEqual(error as? ProviderError, expected)
                XCTAssertFalse(error.localizedDescription.contains("private payload"))
            }
        }
    }

    @MainActor
    func testNativeOpenAINonStreamingDecodesHeaderlessResponse() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ResponseFixtureProtocol.self]
        let provider = OpenAIProvider(transport: HTTPProviderTransport(session: URLSession(configuration: configuration), checksOpenAIStreamBody: true))
        let model = AIModel(provider: .openAI, id: "fixture", name: "Fixture", summary: "", vision: false)
        let request = ChatRequest(model: model, instructions: "", turns: [.init(role: .user, text: "Hi", images: [])], maximumOutput: 32)
        var updates: [GenerationEvent] = []
        try await provider.sendMessage(request, key: "native-fixture") { updates.append($0) }
        XCTAssertEqual(updates, [.text("Hello"), .completed])
    }

    @MainActor
    func testCancellingPendingHeaderlessStreamDoesNotEmit() async throws {
        let adapter = transport(PlanDiagnostics())
        let pending = request("pending")
        let task = Task {
            try await adapter.events(pending) { _ in XCTFail("Cancelled stream emitted an event"); return true }
        }
        try await Task.sleep(nanoseconds: 20_000_000)
        task.cancel()
        do { try await task.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
    }

    private func transport(_ diagnostics: PlanDiagnostics) -> HTTPProviderTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ResponseFixtureProtocol.self]
        return HTTPProviderTransport(session: URLSession(configuration: configuration), planUsage: true, planDiagnostics: diagnostics)
    }

    private func request(_ path: String) -> URLRequest { URLRequest(url: URL(string: "https://fixture.invalid/\(path)")!) }
}

private final class ResponseFixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "fixture.invalid" || request.url?.host == "api.openai.com" &&
            request.value(forHTTPHeaderField: "Authorization") == "Bearer native-fixture"
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let path = url.lastPathComponent
        var headers = ["x-ReQuEsT-Id": "req_fixture"]
        let delta = "data: {\"type\":\"response.output_text.delta\",\"delta\":\"Hi\"}\r\n\r\n"
        let completed = "data: {\"type\":\"response.completed\"}\n\n"
        let body: String
        let status: Int
        switch path {
        case "image-rejected": status = 400
        case "payload-rejected": status = 415
        default: status = 200
        }
        switch path {
        case "image-rejected": body = #"{"error":{"code":"image_input_not_supported","message":"private payload"}}"#
        case "payload-rejected": body = #"{"error":{"type":"invalid_request_error","message":"private payload"}}"#
        case "responses": body = #"{"status":"completed","output":[{"content":[{"type":"output_text","text":"Hello"}]}]}"#
        case "pending": return
        case "mixed-header":
            headers["cOnTeNt-TyPe"] = "Text/Event-Stream; charset=utf-8; ignored=parameter-secret"
            body = delta + completed
        case "json": body = "  {\"status\":\"completed\",\"output\":[]}"
        case "html": body = " \n<!doctype html><html></html>"
        case "bad": body = "data: broken\n\n"
        case "empty": body = ""
        case "limit": body = "{\"error\":{\"code\":\"subscription_sharing_usage_limit_exceeded\",\"message\":\"private text\"}}"
        case "interrupted": body = delta
        default: body = "\u{FEFF}: keepalive\r\n\r\n" + delta + completed
        }
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let bytes = Array(body.utf8)
        for index in stride(from: 0, to: bytes.count, by: 7) {
            client?.urlProtocol(self, didLoad: Data(bytes[index..<min(index + 7, bytes.count)]))
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}
