import Foundation

@MainActor
protocol AIProvider {
    var id: ProviderID { get }
    func validateCredentials(_ key: String) async throws -> [AIModel]
    func availableModels(_ key: String) async throws -> [AIModel]
    func sendMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws
    func streamMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws
}

extension AIProvider {
    func validateCredentials(_ key: String) async throws -> [AIModel] {
        try await availableModels(key)
    }
}

func apiRequest(
    host: String, path: String, query: [URLQueryItem] = [],
    headers: [String: String], body: JSONObject? = nil, streamed: Bool = false
) throws -> URLRequest {
    var address = URLComponents()
    address.scheme = "https"
    address.host = host
    address.path = path
    address.queryItems = query.isEmpty ? nil : query
    guard let url = address.url else { throw ProviderError.invalidResponse }
    var request = URLRequest(url: url)
    headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
    request.setValue(streamed ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
    if let body {
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
    }
    return request
}

func emitMetadata(_ object: JSONObject, emit: (GenerationEvent) -> Void) {
    if let id = object["id"] as? String { emit(.metadata("requestID", id)) }
    if let model = object["model"] as? String { emit(.metadata("resolvedModel", model)) }
}
