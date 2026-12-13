import Foundation

/// `mac-bridge remote`: the MCP server over Streamable HTTP, for Claude in the cloud.
///
/// launchd runs it in the background while remote access is on (see RemoteAgent). It listens on 127.0.0.1,
/// opens the tunnel, and answers:
///
///     POST /mcp                                    MCP (JSON-RPC), with a bearer token
///     GET  /.well-known/oauth-protected-resource    where to sign in (RFC 9728)
///     GET  /.well-known/oauth-authorization-server  the sign-in endpoints (RFC 8414)
///     POST /register, GET|POST /authorize, POST /token   OAuth (see OAuthServer)
///
/// Each tool runs only when the app is allowed both in the normal settings and in the remote settings.
enum RemoteServer {
    nonisolated(unsafe) private static var tunnel: TunnelRunner?
    nonisolated(unsafe) private static var server: HTTPServer?
    private static let oauth = OAuthServer()
    /// Tools run one at a time, as they do over stdio (Apple's frameworks and the SQLite snapshots expect it).
    private static let toolQueue = DispatchQueue(label: "mac-bridge.remote.tools")
    nonisolated(unsafe) private static var keep: [Any] = []

    /// Exit code that makes launchd start the server again (KeepAlive restarts on a non-zero exit).
    static let restartExitCode: Int32 = 75

    static func run() -> Never {
        var config = RemoteConfig.current()
        guard config.enabled else {
            log("remote access is off; nothing to do")
            RemoteState(status: .stopped).write()
            exit(0)
        }
        if config.accessCode.isEmpty {
            config.accessCode = RemoteConfig.newAccessCode()
            try? config.save()
        }
        RemoteState(status: .starting, message: String(localized: "Starting…")).write()

        let http = HTTPServer(port: UInt16(clamping: config.port), handler: handle)
        do { try http.start() } catch {
            let message = (error as? BridgeError)?.message ?? "\(error)"
            log(message)
            RemoteState(status: .error, message: message).write()
            exit(restartExitCode)
        }
        server = http
        log("remote server listening on 127.0.0.1:\(config.port) (tunnel: \(config.tunnel.rawValue))")

        let runner = TunnelRunner(config: config) { status, url, message, approval in
            RemoteState(status: status, url: url, message: message, approvalURL: approval).write()
        }
        tunnel = runner
        runner.start()

        // Stop cleanly when launchd (or the window's Turn Off) asks.
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            source.setEventHandler { shutdown(code: 0) }
            source.resume()
            keep.append(source)
        }

        // Follow the settings: off → stop; tunnel or port changed → start again with the new settings.
        let started = config
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler {
            let now = RemoteConfig.current()
            if !now.enabled {
                log("remote access turned off")
                shutdown(code: 0)
            }
            if now.tunnel != started.tunnel || now.port != started.port || now.publicURL != started.publicURL {
                log("remote settings changed; restarting")
                shutdown(code: restartExitCode, state: .starting)
            }
        }
        timer.resume()
        keep.append(timer)

        dispatchMain()
    }

    private static func shutdown(code: Int32, state: RemoteState.Status = .stopped) -> Never {
        tunnel?.stop()
        server?.stop()
        RemoteState(status: state).write()
        exit(code)
    }

    /// The public address requests arrive at, without a trailing slash.
    private static func base(_ request: HTTPRequest) -> String {
        if let url = tunnel?.publicURL { return url }
        let host = request.header("x-forwarded-host") ?? request.header("host") ?? "localhost"
        return "https://" + host
    }

    // MARK: Routes

    static func handle(_ request: HTTPRequest) -> HTTPResponse {
        let config = RemoteConfig.current()
        guard config.enabled else { return .text("Remote access is off.", status: 503) }
        let base = base(request)
        let path = request.path.count > 1 && request.path.hasSuffix("/") ? String(request.path.dropLast()) : request.path

        switch (request.method, path) {
        case ("GET", "/"), ("HEAD", "/"):
            return .text("MacBridge remote MCP server. Add \(base)/mcp to Claude as a custom connector.")

        case ("GET", "/.well-known/oauth-protected-resource"), ("GET", "/.well-known/oauth-protected-resource/mcp"):
            return .json(oauth.protectedResourceMetadata(base: base))

        case ("GET", "/.well-known/oauth-authorization-server"), ("GET", "/.well-known/oauth-authorization-server/mcp"),
             ("GET", "/.well-known/openid-configuration"):
            return .json(oauth.authorizationServerMetadata(base: base))

        case ("POST", "/register"):
            return oauth.register(request, config: config)

        case ("GET", "/authorize"), ("POST", "/authorize"):
            return oauth.authorize(request, config: config)

        case ("POST", "/token"):
            return oauth.token(request, config: config)

        case ("POST", "/mcp"):
            return mcp(request, config: config, base: base)

        case (_, "/mcp"):
            // No server-to-client stream (GET) and no sessions to end (DELETE): every answer comes in the POST reply.
            var r = HTTPResponse.text("Method not allowed. Send MCP messages with POST.", status: 405)
            r.headers.append(("Allow", "POST"))
            return r

        default:
            return .text("Not found.", status: 404)
        }
    }

    private static func mcp(_ request: HTTPRequest, config: RemoteConfig, base: String) -> HTTPResponse {
        // Every MCP request needs a live access token (MCP authorization spec).
        let auth = request.header("authorization") ?? ""
        let bearer = auth.lowercased().hasPrefix("bearer ") ? String(auth.dropFirst(7)).trimmingCharacters(in: .whitespaces) : nil
        guard let bearer, oauth.validate(bearer: bearer, config: config) else {
            var challenge = "Bearer resource_metadata=\"\(base)/.well-known/oauth-protected-resource\""
            if bearer != nil { challenge += ", error=\"invalid_token\"" }
            var r = HTTPResponse.json(["error": "unauthorized", "error_description": "Sign in to MacBridge first."], status: 401)
            r.headers.append(("WWW-Authenticate", challenge))
            return r
        }
        // A web page must not be able to talk to this server through someone's browser.
        if let origin = request.header("origin"), !originAllowed(origin, base: base, config: config) {
            return .text("Origin not allowed.", status: 403)
        }
        if let type = request.header("content-type"), !type.lowercased().contains("application/json") {
            return .text("Send application/json.", status: 415)
        }

        guard let message = try? JSONSerialization.jsonObject(with: request.body) else {
            return .json(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]], status: 400)
        }
        let replies: Any?
        if let batch = message as? [JSON] {
            let r = toolQueue.sync { batch.compactMap { MCPServer.handle($0, remote: true) } }
            replies = r.isEmpty ? nil : r
        } else if let single = message as? JSON {
            replies = toolQueue.sync { MCPServer.handle(single, remote: true) }
        } else {
            return .json(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "Invalid request"]], status: 400)
        }
        // Only notifications or responses: nothing to answer.
        guard let replies else { return .empty(202) }
        return .json(replies)
    }

    private static func originAllowed(_ origin: String, base: String, config: RemoteConfig) -> Bool {
        guard let host = URL(string: origin)?.host?.lowercased() else { return false }
        if let own = URL(string: base)?.host?.lowercased(), host == own { return true }
        return config.redirectHosts.contains { host == $0.lowercased() || host.hasSuffix("." + $0.lowercased()) }
    }
}
