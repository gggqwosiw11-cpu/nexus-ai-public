import Foundation

enum ProviderError: LocalizedError, Equatable {
    case invalidResponse, unauthorized, rateLimited, unavailable, rejected(Int)
    case invalidMedia, mediaTooLarge, mediaOrigin, unsupportedOutput
    case disconnected, interrupted, contentBlocked, outputLimit, incompatibleImages, invalidImage, imageTooLarge, noModel

    var errorDescription: String? {
        switch self {
        case .invalidMedia: return "The provider returned an unsupported or damaged file."
        case .mediaTooLarge: return "Generated files exceed the limit of 8 MB each, 16 MB total, or 8 files."
        case .mediaOrigin: return "For privacy, Nexus only downloads files from the provider’s own HTTPS address."
        case .unsupportedOutput: return "This model or connection doesn’t support the requested output."
        case .invalidResponse: return "The provider returned an unreadable response."
        case .unauthorized: return "The provider rejected the API key or its permissions."
        case .rateLimited: return "The provider rate limit or quota was reached."
        case .unavailable: return "The provider is temporarily unavailable."
        case .rejected(let status): return "The provider rejected the request (HTTP \(status))."
        case .disconnected: return "Could not reach the provider. Check your connection."
        case .interrupted: return "The connection ended before generation finished."
        case .contentBlocked: return "The provider blocked or refused this response."
        case .outputLimit: return "Generation stopped at the model output limit."
        case .incompatibleImages: return "The selected model does not accept image attachments."
        case .invalidImage: return "The provider could not read an attached image."
        case .imageTooLarge: return "The attached image exceeds the provider's size limit."
        case .noModel: return "Select an available model before sending."
        }
    }

    static func fromPayload(_ payload: JSONObject?, fallback: Self) -> Self {
        let code = payload?["code"] as? String ?? payload?["status"] as? String ?? ""
        let type = payload?["type"] as? String ?? ""
        for value in [code.lowercased(), type.lowercased()] {
            switch value {
            case "unsupported_image", "image_input_not_supported", "unsupported_image_input",
                 "model_does_not_support_image", "image_not_supported": return .incompatibleImages
            case "invalid_image", "invalid_image_format", "invalid_base64_image", "image_parse_error",
                 "invalid_image_url", "image_decode_error": return .invalidImage
            case "image_too_large", "image_file_too_large", "image_size_exceeded": return .imageTooLarge
            case "rate_limit_exceeded", "insufficient_quota", "resource_exhausted", "rate_limit_error": return .rateLimited
            case "server_error", "unavailable", "internal", "overloaded_error", "api_error": return .unavailable
            default: break
            }
        }

        // Providers often use a generic code. Classify their text without displaying or persisting it.
        if let message = payload?["message"] as? String {
            let detail = message.prefix(1024).lowercased()
            if detail.contains("image") {
                if detail.contains("too large") || detail.contains("maximum image size") { return .imageTooLarge }
                if detail.contains("invalid base64") || detail.contains("decode") ||
                    detail.contains("invalid image format") { return .invalidImage }
                if detail.contains("does not support") || detail.contains("doesn't support") ||
                    detail.contains("not supported") || detail.contains("only supports text") { return .incompatibleImages }
            }
        }
        if fallback == .invalidResponse || fallback == .interrupted {
            if type.lowercased() == "invalid_request_error" || code.uppercased() == "INVALID_ARGUMENT" { return .rejected(400) }
        }
        return fallback
    }
}

protocol ProviderTransport {
    func binary(_ request: URLRequest, maximumBytes: Int) async throws -> Data
    func json(_ request: URLRequest) async throws -> JSONObject
    func events(_ request: URLRequest, consume: @MainActor (ServerEvent) throws -> Bool) async throws
}

extension ProviderTransport {
    // Test/alternate transports must opt into binary downloads. Never bypass their trust policy.
    func binary(_ request: URLRequest, maximumBytes: Int) async throws -> Data { throw ProviderError.unsupportedOutput }
}

typealias JSONObject = [String: Any]

struct HTTPProviderTransport: ProviderTransport {
    private let session: URLSession
    private let planUsage: Bool
    private let planDiagnostics: PlanDiagnostics?
    private let checksOpenAIStreamBody: Bool
    private let preserveNetworkErrors: Bool

    init(session: URLSession? = nil, planUsage: Bool = false, planDiagnostics: PlanDiagnostics? = nil,
         checksOpenAIStreamBody: Bool = false, preserveNetworkErrors: Bool = false) {
        self.preserveNetworkErrors = preserveNetworkErrors
        self.planUsage = planUsage
        self.planDiagnostics = planDiagnostics
        self.checksOpenAIStreamBody = checksOpenAIStreamBody || planUsage
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 90
            configuration.timeoutIntervalForResource = 600
            configuration.httpShouldSetCookies = false
            configuration.urlCredentialStorage = nil
            self.session = URLSession(configuration: configuration, delegate: RedirectRefuser(), delegateQueue: nil)
        }
    }

    func json(_ request: URLRequest) async throws -> JSONObject {
        do {
            return try decode(await boundedData(request, limit: 24 * 1024 * 1024))
        } catch {
            throw map(error)
        }
    }

    func binary(_ request: URLRequest, maximumBytes: Int) async throws -> Data {
        do { return try await boundedData(request, limit: maximumBytes) }
        catch { throw map(error) }
    }

    private func boundedData(_ request: URLRequest, limit: Int) async throws -> Data {
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard response.expectedContentLength <= limit else { throw ProviderError.mediaTooLarge }
        var body = Data()
        if response.expectedContentLength > 0 { body.reserveCapacity(Int(response.expectedContentLength)) }
        for try await byte in bytes {
            guard body.count < limit else { throw ProviderError.mediaTooLarge }
            body.append(byte)
        }
        try check(response, body: body)
        return body
    }

    func events(_ request: URLRequest, consume: @MainActor (ServerEvent) throws -> Bool) async throws {
        var count = 0
        var reachedEOF = false
        var format: PlanDiagnostics.Format?
        do {
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            await planDiagnostics?.received(response)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode),
               planUsage || [400, 413, 415, 422].contains(http.statusCode) {
                var body = Data()
                for try await byte in bytes {
                    count += 1
                    body.append(byte)
                    if body.count >= 16_384 { break }
                }
                reachedEOF = body.count < 16_384
                let object = try? decode(body)
                if object != nil { format = .json }
                let payload = object?["error"] as? JSONObject
                await planDiagnostics?.sawError(payload?["code"] as? String)
                try check(response, body: body)
            }
            try check(response)
            await planDiagnostics?.advance(.contentType)
            let declared = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")
            let mediaType = PlanDiagnostics.mediaType(declared)
            let declaredSSE = mediaType == "text/event-stream"
            guard checksOpenAIStreamBody || response.mimeType == "text/event-stream" else { throw ProviderError.invalidResponse }
            let allowsInference = mediaType == nil || mediaType == "text/plain" || mediaType == "application/octet-stream"
            if checksOpenAIStreamBody, mediaType == "text/html" || mediaType == "application/xhtml+xml" {
                throw OpenAIStreamError.html
            }
            if checksOpenAIStreamBody, !declaredSSE, !allowsInference, !Self.isJSON(mediaType) {
                throw OpenAIStreamError.unsupportedMediaType
            }
            await planDiagnostics?.advance(.sseFraming)
            var parser = SSEParser()
            let probeLimit = 64 * 1024
            var probe = Data()
            var readingJSON = checksOpenAIStreamBody && Self.isJSON(mediaType)
            var probing = checksOpenAIStreamBody && !declaredSSE
            var firstBytes: [UInt8] = []
            var foundFirstByte = false
            for try await byte in bytes {
                count += 1
                if probing {
                    if count > probeLimit { throw OpenAIStreamError.probeLimit }
                    if readingJSON {
                        probe.append(byte)
                        continue
                    }
                    if !foundFirstByte, ![9, 10, 13, 32].contains(byte) {
                        firstBytes.append(byte)
                        if [UInt8(0xEF), 0xBB, 0xBF].starts(with: firstBytes) {
                            if firstBytes.count == 3 { firstBytes.removeAll() }
                            _ = try parser.receive(byte)
                            continue
                        }
                        foundFirstByte = true
                        switch firstBytes.first {
                        case 123, 91:
                            readingJSON = true
                            probe.append(contentsOf: firstBytes)
                            continue
                        case 60:
                            format = .html
                            throw OpenAIStreamError.html
                        default: break
                        }
                    }
                }
                if let event = try parser.receive(byte) {
                    if probing {
                        if event.name == "ping" { continue }
                        guard Self.isResponsesEvent(event) else { throw OpenAIStreamError.unrecognizedSSE }
                        probing = false
                    }
                    if checksOpenAIStreamBody { format = .sse }
                    try Task.checkCancellation()
                    if try await consume(event) {
                        await planDiagnostics?.body(count: count, complete: false, format: format)
                        return
                    }
                    await planDiagnostics?.advance(.sseFraming)
                }
            }
            reachedEOF = true
            if checksOpenAIStreamBody && count == 0 { throw OpenAIStreamError.empty }
            if readingJSON {
                guard let object = try? decode(probe) else { throw OpenAIStreamError.invalidJSON }
                format = .json
                guard let error = object["error"] as? JSONObject else { throw OpenAIStreamError.unexpectedJSON }
                let code = error["code"] as? String
                let requestID = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "x-request-id")
                await planDiagnostics?.sawError(code)
                await planDiagnostics?.advance(.terminalEvent)
                if planUsage { throw ChatGPTPlanError.responses(status: nil, code: code, requestID: requestID) }
                let classified = ProviderError.fromPayload(error, fallback: .invalidResponse)
                if classified == .invalidResponse { throw OpenAIStreamError.structuredError }
                throw classified
            }
            if probing { throw OpenAIStreamError.unrecognizedSSE }
            await planDiagnostics?.advance(.terminalEvent)
            throw ProviderError.interrupted
        } catch {
            await planDiagnostics?.body(count: count, complete: reachedEOF, format: format)
            await planDiagnostics?.failure(error)
            throw map(error)
        }
    }

    private static func isJSON(_ type: String?) -> Bool {
        guard let type else { return false }
        return type == "application/json" || type.hasSuffix("+json")
    }

    private static func isResponsesEvent(_ event: ServerEvent) -> Bool {
        guard let object = try? decode(Data(event.data.utf8)),
              let type = object["type"] as? String ?? event.name,
              !type.isEmpty else { return false }
        if let name = event.name, name != "message", name != type { return false }
        return type == "error" || type.hasPrefix("response.")
    }

    private func check(_ response: URLResponse, body: Data = Data()) throws {
        guard let http = response as? HTTPURLResponse else { throw ProviderError.invalidResponse }
        if planUsage, !(200...299).contains(http.statusCode) {
            let payload = try? decode(body)
            let error = payload?["error"] as? JSONObject
            let code = error?["code"] as? String
            throw ChatGPTPlanError.responses(
                status: http.statusCode, code: code, requestID: http.value(forHTTPHeaderField: "x-request-id")
            )
        }
        try Self.checkStatus(http.statusCode, body: body)
    }

    static func checkStatus(_ status: Int, body: Data) throws {
        switch status {
        case 200...299: return
        case 401, 403: throw ProviderError.unauthorized
        case 429: throw ProviderError.rateLimited
        case 500...599: throw ProviderError.unavailable
        case 400, 413, 415, 422:
            let object = try? decode(body)
            let payload = object?["error"] as? JSONObject
            throw ProviderError.fromPayload(payload, fallback: .rejected(status))
        default: throw ProviderError.rejected(status)
        }
    }

    private func map(_ error: Error) -> Error {
        if Task.isCancelled || (error as? URLError)?.code == .cancelled { return CancellationError() }
        if !preserveNetworkErrors, error is URLError { return ProviderError.disconnected }
        return error
    }
}

enum OpenAIStreamError: String, LocalizedError {
    case html, empty, unsupportedMediaType, unrecognizedSSE, probeLimit, invalidJSON, unexpectedJSON, structuredError

    var errorDescription: String? {
        switch self {
        case .html: return "OpenAI returned a web page instead of a response stream."
        case .empty: return "OpenAI returned an empty response."
        case .unsupportedMediaType: return "OpenAI returned an unsupported response media type."
        case .unrecognizedSSE: return "The response did not contain a valid OpenAI streaming event."
        case .probeLimit: return "The response format could not be verified within the inspection limit."
        case .invalidJSON: return "OpenAI returned malformed JSON instead of a response stream."
        case .unexpectedJSON: return "OpenAI returned JSON when a response stream was requested."
        case .structuredError: return "OpenAI returned an error instead of a response stream."
        }
    }
}

final class RedirectRefuser: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

func decode(_ data: Data) throws -> JSONObject {
    guard let object = (try? JSONSerialization.jsonObject(with: data)) as? JSONObject else {
        throw ProviderError.invalidResponse
    }
    return object
}
