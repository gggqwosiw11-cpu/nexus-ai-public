import Network
import UIKit

@MainActor
final class ChatGPTLoopback {
    private let attempt: ChatGPTAuthorizationAttempt
    private let openURL: @MainActor (URL) async -> Bool
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var result: CheckedContinuation<ChatGPTCode, Error>?
    private var timeout: Task<Void, Never>?
    private var background = UIBackgroundTaskIdentifier.invalid

    init(attempt: ChatGPTAuthorizationAttempt, openURL: (@MainActor (URL) async -> Bool)? = nil) {
        self.attempt = attempt
        self.openURL = openURL ?? { await UIApplication.shared.open($0) }
    }

    func authorize(_ url: URL) async throws -> ChatGPTCode {
        let parameters = NWParameters.tcp
        let port = NWEndpoint.Port(integerLiteral: ChatGPTAuthorizationAttempt.callbackPort)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
        let listener: NWListener
        do { listener = try NWListener(using: parameters) }
        catch { throw ChatGPTPlanError.listenerUnavailable(error.localizedDescription) }
        self.listener = listener

        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                result = continuation
                guard !Task.isCancelled else { finish(.failure(CancellationError())); return }
                background = UIApplication.shared.beginBackgroundTask(withName: "ChatGPT sign-in") { [weak self] in
                    self?.finish(.failure(ChatGPTPlanError.callbackExpired))
                }
                timeout = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: 120_000_000_000) } catch { return }
                    self?.finish(.failure(ChatGPTPlanError.callbackExpired))
                }
                listener.stateUpdateHandler = { [weak self] state in
                    Task { @MainActor in
                        switch state {
                        case .ready:
                            guard let self, self.result != nil else { return }
                            let opened = await self.openURL(url)
                            if !opened { self.finish(.failure(ChatGPTPlanError.browserUnavailable)) }
                        case .failed(let error), .waiting(let error):
                            self?.finish(.failure(ChatGPTPlanError.listenerUnavailable(error.localizedDescription)))
                        default: break
                        }
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    Task { @MainActor in
                        guard let self, self.result != nil, self.connections.count < 6 else { connection.cancel(); return }
                        self.connections[ObjectIdentifier(connection)] = connection
                        connection.start(queue: .main)
                        self.receive(connection, accumulated: Data())
                    }
                }
                listener.start(queue: .main)
            }
        }, onCancel: { [weak self] in
            Task { @MainActor in self?.finish(.failure(CancellationError())) }
        })
    }

    private func receive(_ connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, ended, error in
            Task { @MainActor in
                guard let self, self.connections[ObjectIdentifier(connection)] != nil else { return }
                let bytes = accumulated + (data ?? Data())
                if bytes.count <= 8192, let headers = bytes.range(of: Data("\r\n\r\n".utf8)) {
                    self.handle(connection, headers: Data(bytes[..<headers.lowerBound]))
                } else if ended || error != nil || bytes.count >= 8192 {
                    self.connections.removeValue(forKey: ObjectIdentifier(connection))
                    connection.cancel()
                } else {
                    self.receive(connection, accumulated: bytes)
                }
            }
        }
    }

    private func handle(_ connection: NWConnection, headers: Data) {
        connections.removeValue(forKey: ObjectIdentifier(connection))
        let lines = String(decoding: headers, as: UTF8.self).components(separatedBy: "\r\n")
        let request = lines.first?.split(separator: " ") ?? []
        let hosts = lines.dropFirst().filter { $0.lowercased().hasPrefix("host:") }
        let expected = "127.0.0.1:\(ChatGPTAuthorizationAttempt.callbackPort)"
        guard result != nil, request.count == 3, request[0] == "GET",
              request[2] == "HTTP/1.1", hosts.count == 1,
              hosts[0].dropFirst(5).trimmingCharacters(in: .whitespaces) == expected else {
            reply(connection, accepted: false)
            return
        }
        do {
            let code = try attempt.callback(target: String(request[1]))
            reply(connection, accepted: true)
            finish(.success(code))
        } catch ChatGPTPlanError.declined {
            reply(connection, accepted: true)
            finish(.failure(ChatGPTPlanError.declined))
        } catch {
            reply(connection, accepted: false)
        }
    }

    private func reply(_ connection: NWConnection, accepted: Bool) {
        let body = accepted ? "Return to Nexus AI to finish signing in." : "This callback could not be accepted."
        let status = accepted ? "200 OK" : "400 Bad Request"
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/plain; charset=utf-8\r\n" +
            "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\n" +
            "Connection: close\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }

    private func finish(_ value: Result<ChatGPTCode, Error>) {
        guard let continuation = result else { return }
        result = nil
        listener?.cancel()
        listener = nil
        timeout?.cancel()
        timeout = nil
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
        if background != .invalid {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
        continuation.resume(with: value)
    }
}
