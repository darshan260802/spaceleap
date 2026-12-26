import AppKit
import CryptoKit
import Foundation
import AssistantCore

struct PlanModel: Sendable, Identifiable, Hashable {
    let id: String
    let name: String
}

/// OpenAI's documented sign-in for open-source apps, which lets people use their ChatGPT plan.
/// https://developers.openai.com/siwc/token-sharing-open-source/sign-in
actor ChatGPTAuth {
    private struct Record: Codable {
        var clientID: String
        var subject: String
        var email: String
        var idToken: String?
        var accessToken: String?
        var refreshToken: String?
        var scopes: [String]
        var expires: Date
    }

    private struct TokenResponse: Decodable {
        let access_token: String
        let refresh_token: String?
        let id_token: String?
        let expires_in: Double?
        let scope: String?
    }

    private static let account = "chatgpt-plan"
    private static let issuer = "https://auth.openai.com"
    private static let tokenURL = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
    private static let resource = "https://api.openai.com/v1"
    private static let scopes = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    private static let planScope = "chatgpt.tokens.use.direct"

    /// Read only when a ChatGPT plan is really in use, because reading the Keychain can make macOS ask the user.
    private lazy var record: Record? = Keychain.read(Self.account).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
    private var refreshing: Task<String, any Error>?

    /// The signed-in email, or nil when signed out.
    var email: String? { record?.refreshToken == nil ? nil : record?.email }

    // MARK: Sign in and out

    func signIn(newAccount: Bool = false) async throws -> String {
        let known = newAccount ? nil : record
        let state = Self.random(), nonce = Self.random(), verifier = Self.random(48)
        let server = LoopbackServer()
        let port = try await server.start()
        defer { server.stop() }
        let redirect = "http://127.0.0.1:\(port)/auth/callback"

        var items = [
            "client_id": known?.clientID ?? "dynamic_agent_client", "ext_agent_host_id": Self.hostID, "response_type": "code",
            "redirect_uri": redirect, "scope": Self.scopes, "resource": Self.resource, "state": state, "nonce": nonce,
            "code_challenge_method": "S256", "code_challenge": Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))),
        ]
        if let known {
            items["login_hint"] = known.email
            if let token = known.idToken { items["id_token_hint"] = token }
        } else {
            items["agent_name_hint"] = "\(Brand.name)"
        }
        let page = URL(string: "https://auth.openai.com/api/accounts/authorize?" + Self.form(items))!
        guard await MainActor.run(body: { NSWorkspace.shared.open(page) }) else { throw ProviderError("The browser could not be opened.") }

        let callback = try await server.callback(timeout: .seconds(300))
        guard callback["state"] == state else { throw ProviderError("The sign-in reply didn't match this request. Please try again.") }
        if let error = callback["error"] {
            throw ProviderError(error == "access_denied" ? "Sign-in was cancelled." : callback["error_description"] ?? "Sign-in failed.")
        }
        guard let code = callback["code"], let clientID = known?.clientID ?? callback["client_id"], clientID != "dynamic_agent_client",
              callback["client_id"] == nil || callback["client_id"] == clientID else {
            throw ProviderError("Sign-in didn't finish. Please try again.")
        }

        let tokens = try await exchange(["grant_type": "authorization_code", "client_id": clientID, "code": code, "code_verifier": verifier,
                                         "redirect_uri": redirect, "resource": Self.resource])
        guard let idToken = tokens.id_token else { throw ProviderError("Sign-in didn't return an identity.") }
        let claims = try await IdentityToken.verify(idToken, issuer: Self.issuer, audience: clientID, nonce: nonce)
        if let known, known.subject != claims.subject { throw ProviderError("That is a different ChatGPT account. Use “Use another account” instead.") }
        let scopes = (tokens.scope ?? callback["scope"] ?? "").split(separator: " ").map(String.init)
        guard scopes.contains(Self.planScope) else { throw ProviderError("ChatGPT plan use wasn't allowed for \(Brand.name), so there is nothing to connect.") }

        try save(Record(clientID: clientID, subject: claims.subject, email: claims.email, idToken: idToken, accessToken: tokens.access_token,
                        refreshToken: tokens.refresh_token, scopes: scopes, expires: .now + (tokens.expires_in ?? 3600)))
        return claims.email
    }

    /// Returns false when OpenAI could not be told to end the session.
    func signOut() async -> Bool {
        guard var current = record else { return true }
        var revoked = true
        if let token = current.refreshToken {
            revoked = await revoke(token, clientID: current.clientID)
        }
        current.idToken = nil
        current.accessToken = nil
        current.refreshToken = nil
        try? save(current)
        return revoked
    }

    private func revoke(_ token: String, clientID: String) async -> Bool {
        guard let settings = try? await IdentityToken.configuration(issuer: Self.issuer), let url = settings.revocation else { return false }
        var request = Self.post(url, ["token": token, "token_type_hint": "refresh_token", "client_id": clientID])
        request.timeoutInterval = 10
        let response = try? await HTTPModelClient.session.data(for: request).1 as? HTTPURLResponse
        return response?.statusCode == 200
    }

    // MARK: Tokens

    func accessToken() async throws -> String {
        guard let record, record.refreshToken != nil else { throw ProviderError("Sign in with ChatGPT in Settings.", status: 401) }
        if let token = record.accessToken, record.expires > .now + 120 { return token }
        // Refresh tokens rotate, so two refreshes at once would invalidate each other.
        if let refreshing { return try await refreshing.value }
        let task = Task { try await refresh() }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    private func refresh() async throws -> String {
        guard var current = record, let token = current.refreshToken else { throw ProviderError("Sign in with ChatGPT in Settings.", status: 401) }
        do {
            let tokens = try await exchange(["grant_type": "refresh_token", "client_id": current.clientID, "refresh_token": token, "resource": Self.resource])
            current.accessToken = tokens.access_token
            current.refreshToken = tokens.refresh_token ?? token
            current.idToken = tokens.id_token ?? current.idToken
            current.expires = .now + (tokens.expires_in ?? 3600)
            if let scope = tokens.scope { current.scopes = scope.split(separator: " ").map(String.init) }
            try save(current)
            return tokens.access_token
        } catch let error as ProviderError {
            let ended = ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused"]
            guard let code = error.code, ended.contains(code) else { throw error }
            current.accessToken = nil
            current.refreshToken = nil
            try? save(current)
            throw ProviderError("Your ChatGPT sign-in has ended. Sign in again in Settings.", status: 401, code: code)
        }
    }

    func models() async throws -> [PlanModel] {
        var request = URLRequest(url: URL(string: Self.resource + "/models")!)
        request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        let (data, response) = try await HTTPModelClient.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw ProviderError.from(status: status, body: data) }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (json?["models"] as? [[String: Any]] ?? []).compactMap { model in
            guard model["visibility"] as? String == "list", let slug = model["slug"] as? String else { return nil }
            return PlanModel(id: slug, name: model["display_name"] as? String ?? slug)
        }
    }

    private func exchange(_ fields: [String: String]) async throws -> TokenResponse {
        let (data, response) = try await HTTPModelClient.session.data(for: Self.post(Self.tokenURL, fields))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            // OAuth errors use a plain string where the API uses an object.
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            if let code = json?["error"] as? String {
                throw ProviderError(json?["error_description"] as? String ?? "Sign-in failed (\(code)).", status: status, code: code)
            }
            throw ProviderError.from(status: status, body: data)
        }
        return try JSONDecoder().decode(TokenResponse.self, from: data)
    }

    private func save(_ new: Record) throws {
        try Keychain.write(try JSONEncoder().encode(new), Self.account)
        record = new
    }

    // MARK: Helpers

    /// Identifies this Mac's copy of Spaceleap. It is not a secret and carries no personal data.
    private static var hostID: String {
        let key = "chatgptHostID"
        if let saved = UserDefaults.standard.string(forKey: key) { return saved }
        let new = "urn:uuid:" + UUID().uuidString.lowercased()
        UserDefaults.standard.set(new, forKey: key)
        return new
    }

    private static func random(_ count: Int = 32) -> String {
        var generator = SystemRandomNumberGenerator()
        return base64URL(Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) }))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func form(_ items: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return items.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&")
    }

    private static func post(_ url: URL, _ fields: [String: String]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(form(fields).utf8)
        return request
    }
}
