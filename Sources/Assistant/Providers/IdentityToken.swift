import Foundation
import AssistantCore
import Security

/// Verifies an OpenID Connect identity token against the issuer's published keys.
enum IdentityToken {
    struct Claims: Sendable { let subject: String; let email: String }
    struct Configuration: Sendable { let issuer: String; let keys: URL; let revocation: URL? }

    static func configuration(issuer: String) async throws -> Configuration {
        let json = try await object(URL(string: issuer + "/.well-known/openid-configuration")!)
        guard let name = json["issuer"] as? String, let keys = (json["jwks_uri"] as? String).flatMap(URL.init), keys.scheme == "https" else {
            throw ProviderError("OpenAI's sign-in details could not be read.")
        }
        let revocation = (json["revocation_endpoint"] as? String).flatMap(URL.init)
        return Configuration(issuer: name, keys: keys, revocation: revocation?.scheme == "https" ? revocation : nil)
    }

    static func verify(_ token: String, issuer: String, audience: String, nonce: String) async throws -> Claims {
        let invalid = ProviderError("The sign-in identity could not be verified. Please try again.")
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let header = json(parts[0]), let claims = json(parts[1]), let signature = decode(parts[2]),
              header["alg"] as? String == "RS256", let keyID = header["kid"] as? String else { throw invalid }

        let settings = try await configuration(issuer: issuer)
        let keys = try await object(settings.keys)["keys"] as? [[String: Any]] ?? []
        guard let key = keys.first(where: { $0["kid"] as? String == keyID }), let modulus = (key["n"] as? String).flatMap(decode),
              let exponent = (key["e"] as? String).flatMap(decode), let publicKey = rsaKey(modulus: modulus, exponent: exponent),
              SecKeyVerifySignature(publicKey, .rsaSignatureMessagePKCS1v15SHA256, Data("\(parts[0]).\(parts[1])".utf8) as CFData, signature as CFData, nil)
        else { throw invalid }

        func trimmed(_ value: String) -> String { value.hasSuffix("/") ? String(value.dropLast()) : value }
        let audiences = claims["aud"] as? [String] ?? (claims["aud"] as? String).map { [$0] } ?? []
        guard let from = claims["iss"] as? String, trimmed(from) == trimmed(settings.issuer), trimmed(from) == trimmed(issuer),
              audiences.contains(audience), claims["nonce"] as? String == nonce,
              let expiry = claims["exp"] as? Double, Date(timeIntervalSince1970: expiry) > .now - 60,
              let subject = claims["sub"] as? String, !subject.isEmpty else { throw invalid }
        return Claims(subject: subject, email: claims["email"] as? String ?? "ChatGPT account")
    }

    private static func object(_ url: URL) async throws -> [String: Any] {
        let (data, response) = try await HTTPModelClient.session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProviderError("OpenAI's sign-in service could not be reached.")
        }
        return json
    }

    private static func json(_ part: String) -> [String: Any]? {
        decode(part).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    private static func decode(_ text: String) -> Data? {
        let plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: plain + String(repeating: "=", count: (4 - plain.count % 4) % 4))
    }

    /// Wraps the two numbers in the DER layout Security expects.
    private static func rsaKey(modulus: Data, exponent: Data) -> SecKey? {
        func field(_ tag: UInt8, _ body: Data) -> Data {
            var length = Data()
            if body.count < 128 { length.append(UInt8(body.count)) }
            else {
                let bytes = withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0.drop { $0 == 0 }) }
                length = Data([0x80 | UInt8(bytes.count)]) + bytes
            }
            return Data([tag]) + length + body
        }
        func integer(_ value: Data) -> Data { field(0x02, (value.first ?? 0) >= 0x80 ? Data([0]) + value : value) }
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary
        return SecKeyCreateWithData(field(0x30, integer(modulus) + integer(exponent)) as CFData, attributes, nil)
    }
}
