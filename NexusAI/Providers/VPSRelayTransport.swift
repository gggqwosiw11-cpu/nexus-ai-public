import Foundation
import Network
import Security
import CryptoKit

/// The personal relay supports one length-delimited HTTP response per connection.
/// Verify the configured peer during TLS, before sending credentials or a body.
struct VPSRelayTransport: ProviderTransport {
    let config: VPSConnection

    func json(_ request: URLRequest) async throws -> JSONObject {
        try decode(await binary(request, maximumBytes: 24 * 1024 * 1024))
    }

    func binary(_ request: URLRequest, maximumBytes: Int) async throws -> Data {
        guard let base = config.baseURL, let url = request.url, url.scheme == "https",
              let host = base.host(percentEncoded: false), host == url.host(percentEncoded: false),
              url.user == nil, url.password == nil, (base.port ?? 443) == (url.port ?? 443),
              let port = UInt16(exactly: base.port ?? 443), port > 0 else { throw ProviderError.mediaOrigin }
        let exchange = RelayExchange(host: host, port: port, fingerprint: config.fingerprint.lowercased(), limit: maximumBytes)
        return try await exchange.perform(request)
    }

    func events(_ request: URLRequest, consume: @MainActor (ServerEvent) throws -> Bool) async throws {
        throw ProviderError.unsupportedOutput
    }
}

private final class RelayExchange: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Nexus.VPS.HTTPS")
    private let host: String
    private let port: UInt16
    private let fingerprint: String
    private let limit: Int
    // State is confined to queue, including the TLS verify callback.
    private var connection: NWConnection?
    private var continuation: CheckedContinuation<Data, Error>?
    private var cancelled = false
    private var verified = false
    private var buffer = Data()
    private var response: (status: Int, length: Int)?

    init(host: String, port: UInt16, fingerprint: String, limit: Int) {
        self.host = host
        self.port = port
        self.fingerprint = fingerprint
        self.limit = limit
    }

    func perform(_ request: URLRequest) async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { result in
                queue.async {
                    self.continuation = result
                    if self.cancelled { self.finish(.failure(CancellationError())); return }
                    self.start(request)
                }
            }
        } onCancel: {
            self.queue.async {
                self.cancelled = true
                self.finish(.failure(CancellationError()))
            }
        }
    }

    private func start(_ request: URLRequest) {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        sec_protocol_options_set_verify_block(options, { [weak self] _, peer, complete in
            guard let self, self.continuation != nil else { complete(false); return }
            do {
                try self.check(sec_trust_copy_ref(peer).takeRetainedValue())
                self.verified = true
                complete(true)
            } catch {
                complete(false)
                self.finish(.failure(error))
            }
        }, queue)
        let remote = NWEndpoint.Host(host)
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else { finish(.failure(VPSFailure.setup)); return }
        let socket = NWConnection(host: remote, port: endpointPort, using: NWParameters(tls: tls, tcp: NWProtocolTCP.Options()))
        connection = socket
        socket.stateUpdateHandler = { [weak self] state in
            guard let self, self.continuation != nil else { return }
            switch state {
            case .ready:
                guard self.verified else { self.finish(.failure(VPSFailure.tlsFailed)); return }
                self.send(request)
            case .failed(let error), .waiting(let error):
                self.fail(error)
            case .cancelled: self.finish(.failure(CancellationError()))
            default: break
            }
        }
        queue.asyncAfter(deadline: .now() + request.timeoutInterval) { [weak self] in
            self?.finish(.failure(VPSFailure.timedOut))
        }
        socket.start(queue: queue)
    }

    private func check(_ peer: SecTrust) throws {
        guard let leaf = (SecTrustCopyCertificateChain(peer) as? [SecCertificate])?.first else {
            throw VPSFailure.tlsFailed
        }
        let actual = SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02x", $0) }.joined()
        guard actual == fingerprint else { throw VPSFailure.certificateMismatch }
        var candidate: SecTrust?
        let status = SecTrustCreateWithCertificates(leaf, SecPolicyCreateSSL(true, host as CFString), &candidate)
        guard status == errSecSuccess, let trust = candidate else {
            throw VPSFailure.certificateTrust(stage: .create, code: Int(status))
        }
        let anchor = SecTrustSetAnchorCertificates(trust, [leaf] as CFArray)
        guard anchor == errSecSuccess else { throw VPSFailure.certificateTrust(stage: .setAnchor, code: Int(anchor)) }
        let exclusive = SecTrustSetAnchorCertificatesOnly(trust, true)
        guard exclusive == errSecSuccess else { throw VPSFailure.certificateTrust(stage: .setAnchorOnly, code: Int(exclusive)) }
        var failure: CFError?
        guard SecTrustEvaluateWithError(trust, &failure) else {
            throw VPSFailure.certificateTrust(stage: .evaluate, code: failure.map { CFErrorGetCode($0) } ?? Int(errSecNotTrusted))
        }
    }

    private func send(_ request: URLRequest) {
        guard let url = request.url, let method = request.httpMethod, ["GET", "PUT", "DELETE"].contains(method),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            finish(.failure(VPSFailure.invalid)); return
        }
        let path = (parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath) + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
        let body = request.httpBody ?? Data()
        let name = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        var headers = ["\(method) \(path) HTTP/1.0", "Host: \(name):\(port)", "Connection: close",
                       "Accept-Encoding: identity", "Content-Length: \(body.count)"]
        for field in ["Authorization", "Content-Type", "Accept", "Cache-Control"] {
            if let value = request.value(forHTTPHeaderField: field) { headers.append("\(field): \(value)") }
        }
        guard headers.allSatisfy({ !$0.contains("\r") && !$0.contains("\n") }) else {
            finish(.failure(VPSFailure.invalid)); return
        }
        var packet = Data((headers.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        packet.append(body)
        connection?.send(content: packet, completion: .contentProcessed { [weak self] error in
            if let error { self?.fail(error) } else { self?.receive() }
        })
    }

    private func receive() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, end, error in
            guard let self, self.continuation != nil else { return }
            if let data { self.buffer.append(data) }
            do {
                if self.response == nil { try self.readHeaders() }
                if let response = self.response {
                    guard self.buffer.count <= response.length else { throw ProviderError.invalidResponse }
                    if self.buffer.count == response.length {
                        try HTTPProviderTransport.checkStatus(response.status, body: self.buffer)
                        self.finish(.success(self.buffer))
                        return
                    }
                }
                if let error { self.fail(error) }
                else if end { self.finish(.failure(VPSFailure.offline)) }
                else { self.receive() }
            } catch { self.finish(.failure(error)) }
        }
    }

    private func readHeaders() throws {
        let maxHeader = 32 * 1024
        guard let separator = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            if buffer.count > maxHeader { throw ProviderError.invalidResponse }
            return
        }
        guard separator.lowerBound <= maxHeader else { throw ProviderError.invalidResponse }
        let lines = String(decoding: buffer[..<separator.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let fields = lines[0].split(separator: " ")
        guard fields.count >= 2, ["HTTP/1.0", "HTTP/1.1"].contains(String(fields[0])),
              let status = Int(fields[1]) else { throw ProviderError.invalidResponse }
        var length: Int?
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { throw ProviderError.invalidResponse }
            let key = line[..<colon].lowercased()
            if key == "transfer-encoding" { throw ProviderError.invalidResponse }
            if key == "content-length" {
                guard length == nil, let size = Int(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)),
                      size >= 0 else { throw ProviderError.invalidResponse }
                guard size <= limit else { throw ProviderError.mediaTooLarge }
                length = size
            }
        }
        guard let length else { throw ProviderError.invalidResponse }
        response = (status, length)
        buffer.removeSubrange(..<separator.upperBound)
    }

    private func fail(_ error: NWError) {
        switch error {
        case .tls: finish(.failure(VPSFailure.tlsFailed))
        case .dns: finish(.failure(VPSFailure.hostNotFound))
        case .posix(.ECONNREFUSED): finish(.failure(VPSFailure.connectionFailed))
        default: finish(.failure(VPSFailure.offline))
        }
    }

    private func finish(_ result: Result<Data, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        continuation.resume(with: result)
    }
}
