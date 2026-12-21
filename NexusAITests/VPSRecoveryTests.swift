import XCTest
@testable import NexusAI

final class VPSRecoveryTests: XCTestCase {
    private let config = VPSConnection(endpoint: "https://relay.example:8443", fingerprint: String(repeating: "1", count: 64),
                                       token: String(repeating: "t", count: 32))
    private let chat = Conversation(title: "Media", provider: .openAI, model: "auto", hybridRoute: .vps)
    private let imageTurn = ChatRequest.Turn(role: .user, text: "Describe this", images: [Data([1, 2, 3])])
    private let finished: JSONObject = ["status": "done", "text": "OK"]

    func testVPSModelIsCheckedBeforeUploadAndNeverResubmittedOnResume() async throws {
        var selected = chat
        selected.model = "account-model"
        let old = VPSRecoveryFixture([.success(["service": "nexus-chat-v1"])])
        do {
            _ = try await client(old).run(id: UUID(), conversation: selected, turn: imageTurn) { _ in }
            XCTFail("An older server must not silently choose another model")
        } catch { XCTAssertEqual(error as? VPSFailure, .unsupportedModel) }
        XCTAssertEqual(old.methods, ["GET"])
        let relay = VPSRecoveryFixture([.success(["chatOptions": true]), .success(finished), .success(finished)])
        let id = UUID()
        _ = try await client(relay).run(id: id, conversation: selected, turn: imageTurn, instructions: "Be concise") { _ in }
        _ = try await client(relay).run(id: id, conversation: selected, turn: nil) { _ in }
        XCTAssertEqual(relay.methods, ["GET", "PUT", "GET"])
        let sent = try decode(XCTUnwrap(relay.requests[1].httpBody))
        XCTAssertEqual(sent["model"] as? String, "account-model")
        XCTAssertEqual(sent["instructions"] as? String, "Be concise")
        XCTAssertEqual(sent["text"] as? String, imageTurn.text)
        let catalog = VPSRecoveryFixture([.success(["models": ["auto", "example", "example", "second"]])])
        let names = try await client(catalog).modelNames()
        XCTAssertEqual(names, ["example", "second"])
    }

    func testLostUploadReplyRecoversExistingJobWithoutSecondUpload() async throws {
        let answers = VPSRecoveryFixture([
            .failure(.disconnected), .success(["status": "running"]),
            .failure(.unavailable), .failure(.rateLimited), .success(finished)
        ])
        let id = UUID()
        let response = try await client(answers).run(id: id, conversation: chat, turn: imageTurn) { _ in }
        XCTAssertEqual(response, "OK")
        XCTAssertEqual(answers.methods, ["PUT", "GET", "GET", "GET", "GET"])
        XCTAssertTrue(answers.requests.allSatisfy { $0.url?.path == "/v1/jobs/" + id.uuidString })
        let first = try XCTUnwrap(answers.requests.first)
        let upload = try decode(XCTUnwrap(first.httpBody))
        XCTAssertEqual(upload["images"] as? [String], ["AQID"])
        XCTAssertTrue(answers.requests.dropFirst().allSatisfy { $0.httpBody == nil })
    }

    func testMissingJobAfterAmbiguousUploadReplaysIdenticalRequestAtMostOnce() async throws {
        let answers = VPSRecoveryFixture([
            .failure(.disconnected), .failure(.rejected(404)), .failure(.rejected(404)),
            .success(finished)
        ])
        let id = UUID()
        let response = try await client(answers).run(id: id, conversation: chat, turn: imageTurn) { _ in }
        XCTAssertEqual(response, "OK")
        XCTAssertEqual(answers.methods, ["PUT", "GET", "GET", "PUT"])
        let uploads = answers.requests.filter { $0.httpMethod == "PUT" }
        XCTAssertTrue(uploads.allSatisfy { $0.url?.path == "/v1/jobs/" + id.uuidString })
        let canonical = try uploads.map {
            try JSONSerialization.data(withJSONObject: decode(XCTUnwrap($0.httpBody)), options: .sortedKeys)
        }
        XCTAssertEqual(canonical.first, canonical.last)

        let exhausted = VPSRecoveryFixture(Array(repeating: [
            .failure(.unavailable), .failure(.rejected(404)), .failure(.rejected(404))
        ], count: 2).flatMap { $0 })
        do {
            _ = try await client(exhausted).run(id: UUID(), conversation: chat, turn: imageTurn) { _ in }
            XCTFail("Missing task should fail after one reconciliation and replay")
        } catch { XCTAssertEqual(error as? VPSFailure, .jobMissing) }
        XCTAssertEqual(exhausted.methods, ["PUT", "GET", "GET", "PUT", "GET", "GET"])
    }

    func testMalformedUploadResponseOrConflictReconcilesWithoutReplay() async throws {
        for failure in [ProviderError.invalidResponse, .rejected(409)] {
            let answers = VPSRecoveryFixture([.failure(failure), .failure(.rejected(404)), .failure(.rejected(404))])
            do {
                _ = try await client(answers).run(id: UUID(), conversation: chat, turn: imageTurn) { _ in }
                XCTFail("Missing task should not silently regenerate after unknown response or conflict")
            } catch { XCTAssertEqual(error as? VPSFailure, .jobMissing) }
            XCTAssertEqual(answers.methods, ["PUT", "GET", "GET"])
        }
    }

    func testTransientResumeErrorsRetryAndReadOnly() async throws {
        let answers = VPSRecoveryFixture([.failure(.disconnected), .failure(.rateLimited), .success(finished)])
        let response = try await client(answers).run(id: UUID(), conversation: chat, turn: nil) { _ in }
        XCTAssertEqual(response, "OK")
        XCTAssertEqual(answers.methods, ["GET", "GET", "GET"])
        let exhausted = VPSRecoveryFixture(Array(repeating: .failure(.unavailable), count: 6))
        do {
            _ = try await client(exhausted).run(id: UUID(), conversation: chat, turn: nil) { _ in }
            XCTFail("Failure should be bounded")
        } catch { XCTAssertEqual(error as? VPSFailure, .interrupted) }
        XCTAssertEqual(exhausted.methods, Array(repeating: "GET", count: 6))
    }

    func testNetworkAndTLSFailuresHaveDistinctDiagnoses() throws {
        let errors: [(URLError.Code, VPSFailure, Bool)] = [
            (.notConnectedToInternet, .noInternet, true), (.dnsLookupFailed, .hostNotFound, true),
            (.cannotConnectToHost, .connectionFailed, true), (.timedOut, .timedOut, true),
            (.secureConnectionFailed, .tlsFailed, false),
            (.appTransportSecurityRequiresSecureConnection, .atsBlocked, false),
            (.serverCertificateHasBadDate, .certificateTrust(stage: .system, code: URLError.Code.serverCertificateHasBadDate.rawValue), false)
        ]
        for (code, expected, resumable) in errors {
            let failure = VPSFailure.network(code)
            XCTAssertEqual(failure, expected)
            XCTAssertEqual(failure.isResumable, resumable)
            XCTAssertNotEqual(failure.errorDescription, VPSFailure.offline.errorDescription)
        }
        XCTAssertFalse(VPSFailure.certificateMismatch.isResumable)
    }

    func testTLSAndTokenRejectionsAllowManualReadOnlyRecoveryButNeverAutoRetry() {
        let failures: [VPSFailure] = [.certificateMismatch, .certificateUntrusted, .tlsFailed, .atsBlocked, .unauthorized,
                                      .certificateTrust(stage: .evaluate, code: -67843)]
        for failure in failures {
            XCTAssertTrue(failure.canCheckExistingTask)
            XCTAssertFalse(failure.isResumable)
        }
        XCTAssertFalse(VPSFailure.jobMissing.canCheckExistingTask)
    }

    func testHardRejectionsAreNotReportedAsLostNetworkOrRetried() async throws {
        let expected: [(ProviderError, VPSFailure)] = [
            (.unauthorized, .unauthorized), (.invalidImage, .invalidAttachment),
            (.imageTooLarge, .uploadTooLarge), (.rejected(413), .uploadTooLarge),
            (.rejected(415), .rejected(415)), (.rejected(400), .rejected(400))
        ]
        for (error, failure) in expected {
            let answers = VPSRecoveryFixture([.failure(error)])
            do {
                _ = try await client(answers).run(id: UUID(), conversation: chat, turn: imageTurn) { _ in }
                XCTFail("Rejected upload should fail")
            } catch {
                XCTAssertEqual(error as? VPSFailure, failure)
                XCTAssertFalse(failure.isResumable)
            }
            XCTAssertEqual(answers.methods, ["PUT"])
        }
        let corrupt = VPSRecoveryFixture([.failure(.invalidResponse)])
        do {
            _ = try await client(corrupt).run(id: UUID(), conversation: chat, turn: nil) { _ in }
            XCTFail("Non-JSON polling response should be distinguished from connection loss")
        } catch { XCTAssertEqual(error as? VPSFailure, .invalid) }
        XCTAssertEqual(corrupt.methods, ["GET"])
    }

    func testPendingJobReleasesWaitAndCanBeCheckedWithoutAnotherUpload() async throws {
        for status in ["queued", "running"] {
            let answers = VPSRecoveryFixture([
                .success(["status": status]), .success(["status": "running"]), .success(finished)
            ])
            let id = UUID()
            let bounded = VPSClient(config, transport: answers, sleep: { _ in }, pendingWait: .zero)
            do {
                _ = try await bounded.run(id: id, conversation: chat, turn: imageTurn) { _ in }
                XCTFail("An accepted job must not keep the composer busy indefinitely")
            } catch {
                XCTAssertEqual(error as? VPSFailure, .stillProcessing)
                XCTAssertTrue(VPSFailure.stillProcessing.isResumable)
            }
            XCTAssertEqual(answers.methods, ["PUT"])

            let response = try await client(answers).run(id: id, conversation: chat, turn: nil) { _ in }
            XCTAssertEqual(response, "OK")
            XCTAssertEqual(answers.methods, ["PUT", "GET", "GET"])
            XCTAssertTrue(answers.requests.allSatisfy { $0.url?.path == "/v1/jobs/" + id.uuidString })
            XCTAssertTrue(answers.requests.dropFirst().allSatisfy { $0.httpBody == nil })
        }
    }

    func testCancelledWaitStopsAttemptsWithoutResendingUpload() async throws {
        let answers = VPSRecoveryFixture([.success(["status": "queued"])])
        let waiting = VPSClient(config, transport: answers, sleep: { _ in throw CancellationError() })
        do {
            _ = try await waiting.run(id: UUID(), conversation: chat, turn: imageTurn) { _ in }
            XCTFail("Waiting should have stopped")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(answers.methods, ["PUT"])
    }

    private func client(_ fixture: VPSRecoveryFixture) -> VPSClient {
        VPSClient(config, transport: fixture, sleep: { _ in })
    }
}

private final class VPSRecoveryFixture: ProviderTransport {
    var requests: [URLRequest] = []
    private var outcomes: [Result<JSONObject, ProviderError>]
    var methods: [String] { requests.compactMap(\.httpMethod) }

    init(_ outcomes: [Result<JSONObject, ProviderError>]) { self.outcomes = outcomes }

    func json(_ request: URLRequest) async throws -> JSONObject {
        requests.append(request)
        guard !outcomes.isEmpty else {
            XCTFail("Unexpected request")
            throw ProviderError.invalidResponse
        }
        return try outcomes.removeFirst().get()
    }

    func events(_ request: URLRequest, consume: @MainActor (ServerEvent) throws -> Bool) async throws {
        XCTFail("VPS is not an event-stream endpoint")
        throw ProviderError.invalidResponse
    }
}
