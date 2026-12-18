import XCTest
@testable import NexusAI

/// Real TLS coverage. The companion script starts the disposable HTTPS fixture
/// and inserts temporary leaf fingerprints before xcodebuild test.
final class VPSLoopbackTests: XCTestCase {
    private let token = "fixture-token-never-use-in-production-0123456789"
    private let endpoint = "https://127.0.0.1:18443"
    private let fingerprint = "__VPS_LOOPBACK_FINGERPRINT__"
    private let wrongSANFingerprint = "__VPS_WRONG_SAN_FINGERPRINT__"

    func testHealthPutAndReadOnlyRecoveryOverPinnedHTTPS() async throws {
        guard fingerprint.count == 64 else {
            throw XCTSkip("Run scripts/test-vps-loopback.py")
        }
        let client = VPSClient(VPSConnection(endpoint: endpoint, fingerprint: fingerprint, token: token))
        let health = try await client.call("health")
        XCTAssertEqual(health["service"] as? String, "nexus-chat-v1")

        let id = UUID()
        let body: JSONObject = ["service": "openAI", "thread": UUID().uuidString,
                                "text": "fixture", "images": [String]()]
        let uploaded = try await client.call("jobs/" + id.uuidString, method: "PUT", body: body)
        XCTAssertEqual(uploaded["status"] as? String, "running")
        let recovered = try await client.call("jobs/" + id.uuidString)
        XCTAssertEqual(recovered["status"] as? String, "done")
        XCTAssertEqual(recovered["text"] as? String, "fixture response")
    }

    func testUnrecognizedJobRemainsMissingAndWrongTokenIsRejected() async throws {
        guard fingerprint.count == 64 else { throw XCTSkip("Run scripts/test-vps-loopback.py") }
        let client = VPSClient(VPSConnection(endpoint: endpoint, fingerprint: fingerprint, token: token))
        do {
            _ = try await client.call("jobs/" + UUID().uuidString)
            XCTFail("Unknown task must not be created by a status request")
        } catch { XCTAssertEqual(error as? VPSFailure, .jobMissing) }
        let invalid = VPSClient(VPSConnection(endpoint: endpoint, fingerprint: fingerprint, token: token + "-invalid"))
        do {
            _ = try await invalid.call("health")
            XCTFail("Wrong credentials must fail")
        } catch { XCTAssertEqual(error as? VPSFailure, .unauthorized) }
    }

    func testWrongPinIsRejectedBeforeRequest() async throws {
        guard fingerprint.count == 64 else {
            throw XCTSkip("Run scripts/test-vps-loopback.py")
        }
        let wrongPin = String(repeating: fingerprint.first == "0" ? "1" : "0", count: 64)
        let client = VPSClient(VPSConnection(endpoint: endpoint, fingerprint: wrongPin, token: token))
        do {
            _ = try await client.call("health")
            XCTFail("A mismatched certificate pin must fail")
        } catch { XCTAssertEqual(error as? VPSFailure, .certificateMismatch) }
    }

    func testWrongIPAddressSANIsRejectedByTrustEvaluation() async throws {
        guard wrongSANFingerprint.count == 64 else {
            throw XCTSkip("Run scripts/test-vps-loopback.py")
        }
        let client = VPSClient(VPSConnection(endpoint: "https://127.0.0.1:18444", fingerprint: wrongSANFingerprint, token: token))
        do {
            _ = try await client.call("health")
            XCTFail("Correct pin with an IP SAN mismatch must fail trust evaluation")
        } catch {
            guard case .certificateTrust(stage: .evaluate, _) = error as? VPSFailure else {
                return XCTFail("Expected trust evaluation rejection, got \(error)")
            }
        }
    }
}
