import Foundation
import CryptoKit

/// The OAuth 2.1 authorization server that guards remote access, built into MacBridge so nothing depends on
/// anyone else's server. It is what the MCP authorization spec asks of a server, and what Claude's custom
/// connectors use:
///
/// - metadata: RFC 9728 (protected resource) and RFC 8414 (authorization server)
/// - dynamic client registration (RFC 7591): Claude registers itself the first time
/// - authorization code with PKCE (S256 only), refresh tokens that rotate on every use
///
/// The person proves that the Mac is theirs by typing the access code shown in the MacBridge window.
/// Tokens are stored only as SHA-256 hashes, and each one is tied to the access code it was issued under:
/// making a new code in the window signs every connected Claude out.
final class OAuthServer: @unchecked Sendable {
    struct Client: Codable {
        let id: String
        /// SHA-256 of the client secret; nil for public clients (token_endpoint_auth_method "none").
        let secretHash: String?
        let name: String
        let redirectURIs: [String]
        let authMethod: String
        let created: Date
    }

    struct Token: Codable {
        enum Kind: String, Codable { case access, refresh }
        let kind: Kind
        let clientID: String
        let expires: Date
        /// SHA-256 of the access code in use when the token was issued.
        let codeHash: String
    }

    private struct Store: Codable {
        var clients: [String: Client] = [:]
        /// Keyed by the SHA-256 of the token.
        var tokens: [String: Token] = [:]
    }

    private struct PendingCode {
        let clientID: String
        let redirectURI: String
        let challenge: String
        let expires: Date
    }

    static let accessTokenLifetime: TimeInterval = 60 * 60          // 1 hour
    static let refreshTokenLifetime: TimeInterval = 90 * 24 * 3600  // 90 days
    static let codeLifetime: TimeInterval = 5 * 60
    static let maxClients = 50
    /// Wrong access codes allowed per window before the sign-in page refuses every attempt for a while.
    static let maxFailures = 5
    static let failureWindow: TimeInterval = 15 * 60

    private let lock = NSLock()
    private var store = Store()
    private var codes: [String: PendingCode] = [:]
    private var failures: [Date] = []

    static var fileURL: URL { RemoteConfig.directory.appendingPathComponent("remote-auth.json") }

    init() {
        if let data = try? Data(contentsOf: Self.fileURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let s = try? decoder.decode(Store.self, from: data) { store = s }
        }
        prune()
    }

    // MARK: Metadata

    func protectedResourceMetadata(base: String) -> JSON {
        [
            "resource": base + "/mcp",
            "authorization_servers": [base],
            "bearer_methods_supported": ["header"],
            "resource_name": "MacBridge",
        ]
    }

    func authorizationServerMetadata(base: String) -> JSON {
        [
            "issuer": base,
            "authorization_endpoint": base + "/authorize",
            "token_endpoint": base + "/token",
            "registration_endpoint": base + "/register",
            "response_types_supported": ["code"],
            "grant_types_supported": ["authorization_code", "refresh_token"],
            "code_challenge_methods_supported": ["S256"],
            "token_endpoint_auth_methods_supported": ["none", "client_secret_post", "client_secret_basic"],
            "scopes_supported": ["mcp"],
        ]
    }

    // MARK: Registration (RFC 7591)

    func register(_ request: HTTPRequest, config: RemoteConfig) -> HTTPResponse {
        guard let body = (try? JSONSerialization.jsonObject(with: request.body)) as? JSON else {
            return registrationError("invalid_client_metadata", "The body must be a JSON object.")
        }
        guard let uris = body["redirect_uris"] as? [String], !uris.isEmpty, uris.count <= 10 else {
            return registrationError("invalid_redirect_uri", "redirect_uris is required.")
        }
        for uri in uris where !redirectAllowed(uri, config: config) {
            return registrationError("invalid_redirect_uri", "This MacBridge only sends sign-ins to: \(config.redirectHosts.joined(separator: ", ")) and this computer. Not allowed: \(uri)")
        }
        let method = body["token_endpoint_auth_method"] as? String ?? "client_secret_basic"
        guard ["none", "client_secret_post", "client_secret_basic"].contains(method) else {
            return registrationError("invalid_client_metadata", "Unsupported token_endpoint_auth_method \"\(method)\".")
        }
        if let grants = body["grant_types"] as? [String],
           grants.contains(where: { !["authorization_code", "refresh_token"].contains($0) }) {
            return registrationError("invalid_client_metadata", "Only authorization_code and refresh_token are supported.")
        }
        let name = String((body["client_name"] as? String ?? "MCP client").prefix(100))
        let id = "mb_" + Self.randomToken(16)
        let secret = method == "none" ? nil : Self.randomToken(32)
        let client = Client(id: id, secretHash: secret.map(Self.hash), name: name, redirectURIs: uris, authMethod: method, created: Date())

        lock.lock()
        store.clients[id] = client
        if store.clients.count > Self.maxClients {
            // Forget the oldest registrations (and their tokens) first.
            let oldest = store.clients.values.sorted { $0.created < $1.created }.prefix(store.clients.count - Self.maxClients)
            for c in oldest {
                store.clients[c.id] = nil
                store.tokens = store.tokens.filter { $0.value.clientID != c.id }
            }
        }
        saveLocked()
        lock.unlock()
        log("registered OAuth client \"\(name)\" (\(id))")

        var reply: JSON = [
            "client_id": id,
            "client_id_issued_at": Int(client.created.timeIntervalSince1970),
            "client_name": name,
            "redirect_uris": uris,
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
            "token_endpoint_auth_method": method,
        ]
        if let secret {
            reply["client_secret"] = secret
            reply["client_secret_expires_at"] = 0
        }
        return .json(reply, status: 201)
    }

    private func registrationError(_ code: String, _ description: String) -> HTTPResponse {
        .json(["error": code, "error_description": description], status: 400)
    }

    /// https on an allowed host (or its subdomain), or http/https on this computer (for local clients).
    func redirectAllowed(_ uri: String, config: RemoteConfig) -> Bool {
        guard let url = URL(string: uri), let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(),
              url.fragment == nil else { return false }
        if ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host) { return scheme == "http" || scheme == "https" }
        guard scheme == "https" else { return false }
        return config.redirectHosts.contains { allowed in
            let a = allowed.lowercased()
            return host == a || host.hasSuffix("." + a)
        }
    }

    // MARK: Authorization

    /// GET /authorize shows the sign-in page; POST /authorize checks the access code and sends the browser back.
    func authorize(_ request: HTTPRequest, config: RemoteConfig) -> HTTPResponse {
        let tr = Self.prefersTurkish(request)
        let params = request.method == "POST" ? request.form : request.query

        // Problems with the client or the redirect are shown on the page, never redirected (RFC 6749 4.1.2.1).
        guard let clientID = params["client_id"], let client = lock.withLock({ store.clients[clientID] }) else {
            return page(tr, title: tr ? "Bağlantı tanınmadı" : "Unknown connection",
                        message: tr ? "Bu bağlantı isteği tanınmadı. Claude'da bağlantıyı kaldırıp yeniden ekleyin."
                                    : "This connection request isn't recognised. Remove the connector in Claude and add it again.",
                        status: 400)
        }
        let redirectURI = params["redirect_uri"] ?? (client.redirectURIs.count == 1 ? client.redirectURIs[0] : "")
        guard client.redirectURIs.contains(redirectURI), redirectAllowed(redirectURI, config: config) else {
            return page(tr, title: tr ? "Geçersiz dönüş adresi" : "Invalid return address",
                        message: tr ? "Bu istek kayıtlı olmayan bir adrese dönmek istiyor." : "This request wants to return to an address that isn't registered.",
                        status: 400)
        }
        let state = params["state"]
        func fail(_ error: String, _ description: String) -> HTTPResponse {
            .redirect(Self.append(to: redirectURI, ["error": error, "error_description": description, "state": state]))
        }
        guard params["response_type"] == "code" else { return fail("unsupported_response_type", "Only response_type=code is supported.") }
        guard let challenge = params["code_challenge"], challenge.count >= 43, challenge.count <= 128 else {
            return fail("invalid_request", "PKCE is required: send code_challenge with code_challenge_method=S256.")
        }
        guard params["code_challenge_method"] == "S256" else { return fail("invalid_request", "Only code_challenge_method=S256 is supported.") }

        let redirectHost = URL(string: redirectURI)?.host ?? redirectURI
        let hidden: [String: String?] = [
            "client_id": clientID, "redirect_uri": redirectURI, "response_type": "code",
            "code_challenge": challenge, "code_challenge_method": "S256", "state": state,
            "scope": params["scope"], "resource": params["resource"],
        ]

        guard request.method == "POST" else {
            return signInPage(tr, client: client, redirectHost: redirectHost, hidden: hidden, error: nil, config: config)
        }

        if params["action"] == "deny" {
            return fail("access_denied", "The person declined.")
        }
        if let wait = lockedOutFor() {
            let minutes = Int((wait / 60).rounded(.up))
            let text = tr ? "Çok fazla yanlış kod girildi. \(minutes) dakika sonra yeniden deneyin."
                          : "Too many wrong codes. Try again in \(minutes) minute\(minutes == 1 ? "" : "s")."
            return signInPage(tr, client: client, redirectHost: redirectHost, hidden: hidden, error: text, config: config, status: 429)
        }
        let typed = RemoteConfig.normalize(params["access_code"] ?? "")
        let expected = RemoteConfig.normalize(config.accessCode)
        guard !expected.isEmpty, Self.constantTimeEqual(typed, expected) else {
            lock.withLock { failures.append(Date()) }
            log("wrong access code on the sign-in page")
            let text = tr ? "Kod yanlış. MacBridge penceresindeki Uzaktan Erişim bölümündeki kodu girin."
                          : "That code is wrong. Type the code shown under Remote Access in the MacBridge window."
            return signInPage(tr, client: client, redirectHost: redirectHost, hidden: hidden, error: text, config: config, status: 401)
        }

        let code = Self.randomToken(32)
        lock.withLock {
            codes[Self.hash(code)] = PendingCode(clientID: clientID, redirectURI: redirectURI, challenge: challenge,
                                                 expires: Date().addingTimeInterval(Self.codeLifetime))
        }
        log("sign-in approved for \"\(client.name)\"")
        return .redirect(Self.append(to: redirectURI, ["code": code, "state": state]))
    }

    // MARK: Tokens

    func token(_ request: HTTPRequest, config: RemoteConfig) -> HTTPResponse {
        let form = request.form
        // Client authentication: HTTP Basic, or client_id (+ client_secret) in the form.
        var clientID = form["client_id"]
        var secret = form["client_secret"]
        if let auth = request.header("authorization"), auth.lowercased().hasPrefix("basic "),
           let decoded = Data(base64Encoded: String(auth.dropFirst(6)).trimmingCharacters(in: .whitespaces)),
           let pair = String(data: decoded, encoding: .utf8), let colon = pair.firstIndex(of: ":") {
            clientID = String(pair[..<colon]).removingPercentEncoding
            secret = String(pair[pair.index(after: colon)...]).removingPercentEncoding
        }
        guard let clientID, let client = lock.withLock({ store.clients[clientID] }) else {
            return tokenError("invalid_client", "Unknown client.", status: 401)
        }
        if let secretHash = client.secretHash {
            guard let secret, Self.constantTimeEqual(Self.hash(secret), secretHash) else {
                return tokenError("invalid_client", "Wrong client secret.", status: 401)
            }
        }
        let codeHash = Self.hash(RemoteConfig.normalize(config.accessCode))

        switch form["grant_type"] {
        case "authorization_code":
            guard let code = form["code"], let verifier = form["code_verifier"] else {
                return tokenError("invalid_request", "code and code_verifier are required.")
            }
            let pending: PendingCode? = lock.withLock { codes.removeValue(forKey: Self.hash(code)) } // single use
            guard let pending, pending.expires > Date(), pending.clientID == clientID else {
                return tokenError("invalid_grant", "The code is invalid or expired.")
            }
            if let uri = form["redirect_uri"], uri != pending.redirectURI {
                return tokenError("invalid_grant", "redirect_uri doesn't match.")
            }
            guard Self.base64url(Data(SHA256.hash(data: Data(verifier.utf8)))) == pending.challenge else {
                return tokenError("invalid_grant", "PKCE check failed.")
            }
            return .json(issueTokens(clientID: clientID, codeHash: codeHash))

        case "refresh_token":
            guard let refresh = form["refresh_token"] else { return tokenError("invalid_request", "refresh_token is required.") }
            let key = Self.hash(refresh)
            let old: Token? = lock.withLock { store.tokens.removeValue(forKey: key) } // rotation: each refresh token works once
            guard let old, old.kind == .refresh, old.clientID == clientID, old.expires > Date(), old.codeHash == codeHash else {
                lock.withLock { saveLocked() }
                return tokenError("invalid_grant", "The refresh token is invalid, expired or was signed out.")
            }
            return .json(issueTokens(clientID: clientID, codeHash: codeHash))

        default:
            return tokenError("unsupported_grant_type", "Use authorization_code or refresh_token.")
        }
    }

    private func issueTokens(clientID: String, codeHash: String) -> JSON {
        let access = Self.randomToken(32)
        let refresh = Self.randomToken(32)
        let now = Date()
        lock.lock()
        store.tokens[Self.hash(access)] = Token(kind: .access, clientID: clientID, expires: now.addingTimeInterval(Self.accessTokenLifetime), codeHash: codeHash)
        store.tokens[Self.hash(refresh)] = Token(kind: .refresh, clientID: clientID, expires: now.addingTimeInterval(Self.refreshTokenLifetime), codeHash: codeHash)
        pruneLocked()
        saveLocked()
        lock.unlock()
        return [
            "access_token": access,
            "token_type": "Bearer",
            "expires_in": Int(Self.accessTokenLifetime),
            "refresh_token": refresh,
            "scope": "mcp",
        ]
    }

    private func tokenError(_ code: String, _ description: String, status: Int = 400) -> HTTPResponse {
        var r = HTTPResponse.json(["error": code, "error_description": description], status: status)
        if status == 401 { r.headers.append(("WWW-Authenticate", "Basic realm=\"MacBridge\"")) }
        return r
    }

    /// Whether a bearer token is a live access token issued under the current access code.
    func validate(bearer: String, config: RemoteConfig) -> Bool {
        let codeHash = Self.hash(RemoteConfig.normalize(config.accessCode))
        guard !config.accessCode.isEmpty else { return false }
        return lock.withLock {
            guard let t = store.tokens[Self.hash(bearer)] else { return false }
            return t.kind == .access && t.expires > Date() && t.codeHash == codeHash && store.clients[t.clientID] != nil
        }
    }

    // MARK: Pages

    private func signInPage(_ tr: Bool, client: Client, redirectHost: String, hidden: [String: String?], error: String?,
                            config: RemoteConfig, status: Int = 200) -> HTTPResponse {
        let local = AccessConfig.current()
        let shared = BridgeApp.allCases.compactMap { app -> String? in
            let read = local.allows(app, write: false) && config.allows(app, write: false)
            let write = local.allows(app, write: true) && config.allows(app, write: true)
            guard read || write else { return nil }
            let what = [read ? (tr ? "okuma" : "read") : nil, write ? (tr ? "yazma" : "write") : nil].compactMap { $0 }.joined(separator: ", ")
            return "<li>\(Self.escape(app.name)) <span class=dim>(\(what))</span></li>"
        }
        let appsHTML = shared.isEmpty
            ? "<p class=dim>\(tr ? "Henüz uzaktan paylaşılan uygulama yok. MacBridge penceresinde seçebilirsiniz." : "No apps are shared remotely yet. You can choose them in the MacBridge window.")</p>"
            : "<ul>\(shared.joined())</ul>"
        let inputs = hidden.compactMap { k, v in v.map { "<input type=hidden name=\"\(Self.escape(k))\" value=\"\(Self.escape($0))\">" } }.joined()
        let errorHTML = error.map { "<p class=error>\(Self.escape($0))</p>" } ?? ""
        let body = """
        <p>\(tr ? "<b>\(Self.escape(client.name))</b> bu Mac'e bağlanmak istiyor. Onaylarsanız, giriş <b>\(Self.escape(redirectHost))</b> adresine gönderilecek."
                 : "<b>\(Self.escape(client.name))</b> wants to connect to this Mac. If you approve, the sign-in goes to <b>\(Self.escape(redirectHost))</b>.")</p>
        <p>\(tr ? "Erişebileceği uygulamalar:" : "It will be able to use:")</p>
        \(appsHTML)
        \(errorHTML)
        <form method=post action="/authorize">
          \(inputs)
          <label for=code>\(tr ? "Erişim kodu (MacBridge penceresi → Uzaktan Erişim)" : "Access code (MacBridge window → Remote Access)")</label>
          <input id=code name=access_code autocomplete=off autocapitalize=characters spellcheck=false placeholder="XXXX-XXXX-XXXX" autofocus required>
          <div class=row>
            <button type=submit name=action value=allow>\(tr ? "Onayla" : "Approve")</button>
            <button type=submit name=action value=deny class=secondary formnovalidate>\(tr ? "Reddet" : "Deny")</button>
          </div>
        </form>
        <p class=dim>\(tr ? "Bu isteği siz başlatmadıysanız Reddet'e basın." : "If you didn't start this, press Deny.")</p>
        """
        return .html(Self.document(title: tr ? "MacBridge'e bağlan" : "Connect to MacBridge", body: body, lang: tr ? "tr" : "en"), status: status)
    }

    private func page(_ tr: Bool, title: String, message: String, status: Int) -> HTTPResponse {
        .html(Self.document(title: title, body: "<p>\(Self.escape(message))</p>", lang: tr ? "tr" : "en"), status: status)
    }

    static func document(title: String, body: String, lang: String) -> String {
        """
        <!doctype html><html lang=\(lang)><head><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1">
        <meta name=robots content=noindex><title>\(escape(title))</title><style>
        body{font:16px/1.45 -apple-system,BlinkMacSystemFont,"Helvetica Neue",sans-serif;background:#f5f5f7;color:#1d1d1f;margin:0;padding:40px 16px}
        main{max-width:440px;margin:0 auto;background:#fff;border-radius:18px;padding:28px;box-shadow:0 3px 10px rgba(0,0,0,.08)}
        h1{font-size:24px;margin:0 0 16px}ul{padding-left:20px}.dim{color:#6e6e73}.error{color:#d70015;font-weight:600}
        label{display:block;margin:18px 0 6px;font-weight:600}
        input[name=access_code]{width:100%;box-sizing:border-box;font:20px ui-monospace,Menlo,monospace;letter-spacing:2px;padding:10px 12px;border:1px solid #d2d2d7;border-radius:10px}
        .row{display:flex;gap:10px;margin-top:16px}button{flex:1;font:inherit;font-weight:600;padding:11px;border:0;border-radius:10px;background:#0071e3;color:#fff;cursor:pointer}
        button.secondary{background:#e8e8ed;color:#1d1d1f}
        @media (prefers-color-scheme:dark){body{background:#000;color:#f5f5f7}main{background:#1c1c1e;box-shadow:none}.dim{color:#98989d}
        input[name=access_code]{background:#2c2c2e;color:#f5f5f7;border-color:#3a3a3c}button.secondary{background:#3a3a3c;color:#f5f5f7}}
        </style></head><body><main><h1>\(escape(title))</h1>\(body)</main></body></html>
        """
    }

    // MARK: Helpers

    static func prefersTurkish(_ request: HTTPRequest) -> Bool {
        let accept = request.header("accept-language")?.lowercased() ?? ""
        if accept.isEmpty { return Locale.preferredLanguages.first?.hasPrefix("tr") ?? false }
        return accept.split(separator: ",").first?.trimmingCharacters(in: .whitespaces).hasPrefix("tr") ?? false
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    static func append(to uri: String, _ params: [String: String?]) -> String {
        guard var components = URLComponents(string: uri) else { return uri }
        var items = components.queryItems ?? []
        for (k, v) in params.sorted(by: { $0.key < $1.key }) { if let v { items.append(URLQueryItem(name: k, value: v)) } }
        components.queryItems = items
        // URLComponents leaves "+" alone, which a form decoder would read as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.string ?? uri
    }

    static func randomToken(_ bytes: Int) -> String {
        var rng = SystemRandomNumberGenerator()
        return base64url(Data((0..<bytes).map { _ in UInt8.random(in: 0...255, using: &rng) }))
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func hash(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var diff = UInt8(x.count == y.count ? 0 : 1)
        for i in 0..<max(x.count, y.count) {
            diff |= (i < x.count ? x[i] : 0) ^ (i < y.count ? y[i] : 0)
        }
        return diff == 0
    }

    /// How long the sign-in page stays closed after too many wrong codes; nil when it is open.
    private func lockedOutFor() -> TimeInterval? {
        lock.withLock {
            let since = Date().addingTimeInterval(-Self.failureWindow)
            failures.removeAll { $0 < since }
            guard failures.count >= Self.maxFailures, let first = failures.first else { return nil }
            return first.addingTimeInterval(Self.failureWindow).timeIntervalSinceNow
        }
    }

    private func prune() { lock.withLock { pruneLocked() } }

    private func pruneLocked() {
        let now = Date()
        store.tokens = store.tokens.filter { $0.value.expires > now }
        codes = codes.filter { $0.value.expires > now }
    }

    private func saveLocked() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(at: RemoteConfig.directory, withIntermediateDirectories: true)
            try writePrivate(try encoder.encode(store), to: Self.fileURL)
        } catch {
            log("couldn't save remote-auth.json: \(error.localizedDescription)")
        }
    }
}
