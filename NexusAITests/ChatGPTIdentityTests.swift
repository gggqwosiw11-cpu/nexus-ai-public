import XCTest
@testable import NexusAI

final class ChatGPTIdentityTests: XCTestCase {
    func testOIDCSignatureAudienceNonceAndExpiry() throws {
        let token = [
            "eyJhbGciOiJSUzI1NiIsImtpZCI6ImZpeHR1cmUifQ",
            "eyJpc3MiOiJodHRwczovL2F1dGgub3BlbmFpLmNvbSIsInN1YiI6ImZpeHR1cmUtb3duZXIiLCJhdWQiOiJvYWlhcHBfZml4dHVyZSIsIm5vbmNlIjoiZml4dHVyZS1ub25jZSIsImlhdCI6MTgwMDAwMDAwMCwiZXhwIjoxODAwMDAzNjAwLCJlbWFpbCI6ImZpeHR1cmVAZXhhbXBsZS50ZXN0IiwiZW1haWxfdmVyaWZpZWQiOnRydWV9",
            "EBwRaFUHIk30ez2Ggj7g45DqqZmii3VMQJLL1oceY_fD2QQgCZdvPEFBJ2IXGtGwmt4LHDQBZkwFnaOuR1rrN7itanvPtQTckXh87TSUiRO3LP7qOw3RYmG-kM0ZucpareGkKP8jLb2yIJlHZLOdxC_RF1GJdvvQ0FDzGrbDlpnHVuR1bEuOQM8PLi5OG_8jO0UihzAWuySpDCLlIP4t7jqOra6OobFc3EYiYK8-4L0pzluzMtsornu7NioEqbBZiNUQR8K2IuINWlvWgRYtzw-Ub4OqUhDq3fDBy4pP8gr-0N2culWvkYlPKpoqsCtWX7GNs1rjmXhBlzzN9n353A"
        ].joined(separator: ".")
        let keys: JSONObject = ["keys": [[
            "kid": "fixture", "kty": "RSA", "alg": "RS256", "use": "sig",
            "n": "l9iK0V9vQpwtLFGNuG7TEdu_mgLe1Cda6uo5XeCyeyFEXdQzPP9QkBtIh0OYpEBhexvP16AuaKpMltZ2zAJjOmi1fZ5bHb9hEeIWPqfgwnUPKa5kU8Am7rfpMkkHqDKzjkAFPCRmiJRkRTseq2G00RXcBpk2XfZaVnyJQZtS07j5ya80DVr36-_BWW5zPFG-C6rWBboNKqTQ-PkllFjWxps6bnwuqdmI-3C9z6qwy7-31DbiiYBHQljf5zCHuYQYweITEH6K4xEXRsuCkhzApKBXLYIpJdk48u75RPg60Zgaar3kfiEzaXNJ2zxMjepqtkSK1fQGcZlqEA-3kjDLIQ",
            "e": "AQAB"
        ]]]
        let time = Date(timeIntervalSince1970: 1_800_000_100)
        let identity = try ChatGPTIdentity.verify(token: token, client: "oaiapp_fixture", nonce: "fixture-nonce", jwks: keys, now: time)
        XCTAssertEqual(identity.subject, "fixture-owner")
        XCTAssertEqual(identity.email, "fixture@example.test")
        XCTAssertThrowsError(try ChatGPTIdentity.verify(token: token, client: "wrong", nonce: "fixture-nonce", jwks: keys, now: time))
        XCTAssertThrowsError(try ChatGPTIdentity.verify(token: token, client: "oaiapp_fixture", nonce: "wrong", jwks: keys, now: time))
        let later = time.addingTimeInterval(3600)
        XCTAssertThrowsError(try ChatGPTIdentity.verify(token: token, client: "oaiapp_fixture", nonce: "fixture-nonce", jwks: keys, now: later))
        let parts = token.split(separator: ".")
        let signature = parts[2]
        let changed = (signature.first == "A" ? "B" : "A") + String(signature.dropFirst())
        let tampered = [String(parts[0]), String(parts[1]), changed].joined(separator: ".")
        XCTAssertThrowsError(try ChatGPTIdentity.verify(token: tampered, client: "oaiapp_fixture", nonce: "fixture-nonce", jwks: keys, now: time))
    }
}
