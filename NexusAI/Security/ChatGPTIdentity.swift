import Foundation
import Security

struct ChatGPTIdentity: Codable, Equatable {
    let subject: String
    let email: String?

    static func verify(token: String, client: String, nonce: String, jwks: JSONObject, now: Date = Date()) throws -> Self {
        let pieces = token.split(separator: ".", omittingEmptySubsequences: false)
        guard token.utf8.count <= 32_768, pieces.count == 3,
              let headerData = decodeBase64(pieces[0]), let header = try? decode(headerData),
              header["alg"] as? String == "RS256", let keyID = header["kid"] as? String,
              let claimsData = decodeBase64(pieces[1]), let claims = try? decode(claimsData),
              let signature = decodeBase64(pieces[2]), let keys = jwks["keys"] as? [JSONObject] else {
            throw ChatGPTPlanError.invalidIdentity
        }
        let candidates = keys.filter {
            $0["kid"] as? String == keyID && $0["kty"] as? String == "RSA" &&
            ($0["alg"] as? String ?? "RS256") == "RS256" && ($0["use"] as? String ?? "sig") == "sig"
        }
        guard candidates.count == 1, let jwk = candidates.first,
              let modulus = (jwk["n"] as? String).flatMap({ decodeBase64($0[...]) }),
              let exponent = (jwk["e"] as? String).flatMap({ decodeBase64($0[...]) }),
              modulus.count >= 256, modulus.count <= 1024, !exponent.isEmpty, exponent.count <= 8,
              let key = rsaKey(modulus: modulus, exponent: exponent),
              SecKeyVerifySignature(
                key, .rsaSignatureMessagePKCS1v15SHA256,
                Data("\(pieces[0]).\(pieces[1])".utf8) as CFData, signature as CFData, nil
              ) else { throw ChatGPTPlanError.invalidIdentity }

        let audience = (claims["aud"] as? [String]) ?? (claims["aud"] as? String).map { [$0] } ?? []
        let authorizedParty = claims["azp"] as? String
        let timestamp = now.timeIntervalSince1970
        guard claims["iss"] as? String == "https://auth.openai.com", audience.contains(client),
              (audience.count == 1 || authorizedParty == client),
              (authorizedParty == nil || authorizedParty == client),
              claims["nonce"] as? String == nonce,
              let expiry = claims["exp"] as? Double, expiry > timestamp,
              let issued = claims["iat"] as? Double, issued <= timestamp + 60,
              (claims["nbf"] as? Double ?? timestamp) <= timestamp + 60,
              let subject = claims["sub"] as? String, !subject.isEmpty else { throw ChatGPTPlanError.invalidIdentity }
        let email = claims["email_verified"] as? Bool == true ? claims["email"] as? String : nil
        return ChatGPTIdentity(subject: subject, email: email)
    }

    private static func decodeBase64(_ value: Substring) -> Data? {
        guard !value.isEmpty, value.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }) else { return nil }
        let base64 = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4))
    }

    private static func rsaKey(modulus: Data, exponent: Data) -> SecKey? {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic
        ]
        return SecKeyCreateWithData(der(0x30, integer(modulus) + integer(exponent)) as CFData, attributes as CFDictionary, nil)
    }

    private static func integer(_ data: Data) -> Data {
        var bytes = Data(data.drop(while: { $0 == 0 }))
        if (bytes.first ?? 0) >= 0x80 || bytes.isEmpty { bytes.insert(0, at: 0) }
        return der(0x02, bytes)
    }

    private static func der(_ tag: UInt8, _ body: Data) -> Data {
        if body.count < 128 { return Data([tag, UInt8(body.count)]) + body }
        var size = body.count
        var length: [UInt8] = []
        while size > 0 {
            length.insert(UInt8(size & 0xFF), at: 0)
            size >>= 8
        }
        return Data([tag, 0x80 | UInt8(length.count)] + length) + body
    }
}
