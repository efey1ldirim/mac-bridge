import Foundation
import Network

// A small HTTP/1.1 server for remote access. It listens on 127.0.0.1 only: the outside world reaches it through
// the tunnel (Tailscale Funnel or Cloudflare), which ends TLS and forwards plain HTTP to this port.

struct HTTPRequest {
    let method: String
    /// The path without the query, e.g. /mcp.
    let path: String
    let query: [String: String]
    /// Header names in lower case.
    let headers: [String: String]
    let body: Data

    func header(_ name: String) -> String? { headers[name.lowercased()] }

    /// The body as an application/x-www-form-urlencoded form.
    var form: [String: String] { HTTPRequest.parseForm(String(decoding: body, as: UTF8.self)) }

    static func parseForm(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        for pair in s.split(separator: "&", omittingEmptySubsequences: true) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            func decode(_ x: Substring) -> String {
                String(x).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(x)
            }
            let key = decode(parts[0])
            if out[key] == nil { out[key] = parts.count > 1 ? decode(parts[1]) : "" }
        }
        return out
    }
}

struct HTTPResponse {
    var status: Int
    var headers: [(String, String)] = []
    var body = Data()

    static func json(_ obj: Any, status: Int = 200) -> HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
        return HTTPResponse(status: status, headers: [("Content-Type", "application/json"), ("Cache-Control", "no-store")], body: data)
    }

    static func text(_ s: String, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, headers: [("Content-Type", "text/plain; charset=utf-8")], body: Data(s.utf8))
    }

    static func html(_ s: String, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, headers: [
            ("Content-Type", "text/html; charset=utf-8"),
            ("Cache-Control", "no-store"),
            // The sign-in page must not be framed by another site (clickjacking) and loads nothing from elsewhere.
            ("X-Frame-Options", "DENY"),
            ("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; form-action 'self' https: http://localhost:* http://127.0.0.1:*; frame-ancestors 'none'"),
            ("Referrer-Policy", "no-referrer"),
        ], body: Data(s.utf8))
    }

    static func redirect(_ location: String) -> HTTPResponse {
        HTTPResponse(status: 302, headers: [("Location", location), ("Cache-Control", "no-store")])
    }

    static func empty(_ status: Int) -> HTTPResponse { HTTPResponse(status: status) }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 201: return "Created"
        case 202: return "Accepted"
        case 204: return "No Content"
        case 302: return "Found"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 406: return "Not Acceptable"
        case 413: return "Payload Too Large"
        case 415: return "Unsupported Media Type"
        case 429: return "Too Many Requests"
        case 500: return "Internal Server Error"
        case 501: return "Not Implemented"
        case 503: return "Service Unavailable"
        default: return "Status"
        }
    }
}

final class HTTPServer: @unchecked Sendable {
    typealias Handler = (HTTPRequest) -> HTTPResponse

    let port: UInt16
    private let handler: Handler
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "mac-bridge.http")

    static let maxHeaderBytes = 32 * 1024
    static let maxBodyBytes = 8 * 1024 * 1024

    init(port: UInt16, handler: @escaping Handler) {
        self.port = port
        self.handler = handler
    }

    /// Starts listening on 127.0.0.1:port. Throws when the port cannot be used (for example, it is taken).
    func start() throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw BridgeError("Invalid port \(port).") }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        // Loopback only: nothing on the local network can reach the server, only the tunnel on this Mac.
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
        let listener = try NWListener(using: params)

        final class Startup: @unchecked Sendable {
            let ready = DispatchSemaphore(value: 0)
            var failure: Error?
            var signalled = false
        }
        let startup = Startup()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                if !startup.signalled { startup.signalled = true; startup.ready.signal() }
            case .failed(let error):
                log("HTTP listener failed: \(error)")
                if !startup.signalled { startup.signalled = true; startup.failure = error; startup.ready.signal() }
                else { exit(75) } // launchd starts us again
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            HTTPConnection(connection: connection, handler: self.handler).start()
        }
        listener.start(queue: queue)
        if startup.ready.wait(timeout: .now() + 10) == .timedOut {
            listener.cancel()
            throw BridgeError("The server didn't start on port \(port) within 10 seconds.")
        }
        if let failure = startup.failure {
            listener.cancel()
            throw BridgeError("Couldn't listen on 127.0.0.1:\(port): \(failure). Is another program using this port?")
        }
        self.listener = listener
    }

    func stop() { listener?.cancel() }
}

/// One TCP connection: reads requests one after another (keep-alive), answers each.
private final class HTTPConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let handler: HTTPServer.Handler
    private var buffer = Data()
    /// Handlers can block (a tool may take seconds), so they run off the network queue.
    private static let work = DispatchQueue(label: "mac-bridge.http.work", attributes: .concurrent)
    private let queue = DispatchQueue(label: "mac-bridge.http.connection")

    init(connection: NWConnection, handler: @escaping HTTPServer.Handler) {
        self.connection = connection
        self.handler = handler
    }

    func start() {
        connection.stateUpdateHandler = { [self] state in
            switch state {
            case .failed, .cancelled: connection.stateUpdateHandler = nil
            default: break
            }
        }
        connection.start(queue: queue)
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, isComplete, error in
            if let data, !data.isEmpty { buffer.append(data) }
            switch parse() {
            case .request(let request, let consumed, let keepAlive):
                buffer.removeSubrange(0..<consumed)
                HTTPConnection.work.async { [self] in
                    var response = handler(request)
                    send(&response, keepAlive: keepAlive) { [self] in
                        if keepAlive { receive() } else { connection.cancel() }
                    }
                }
            case .incomplete:
                if isComplete || error != nil { connection.cancel() } else { receive() }
            case .bad(let status):
                var response = HTTPResponse.text(HTTPResponse.reason(status), status: status)
                send(&response, keepAlive: false) { [self] in connection.cancel() }
            }
        }
    }

    private func send(_ response: inout HTTPResponse, keepAlive: Bool, then: @escaping () -> Void) {
        var head = "HTTP/1.1 \(response.status) \(HTTPResponse.reason(response.status))\r\n"
        for (name, value) in response.headers {
            // Header values never carry line breaks (response splitting).
            let clean = value.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
            head += "\(name): \(clean)\r\n"
        }
        head += "Content-Length: \(response.body.count)\r\n"
        head += "Connection: \(keepAlive ? "keep-alive" : "close")\r\n\r\n"
        var data = Data(head.utf8)
        data.append(response.body)
        connection.send(content: data, completion: .contentProcessed { error in
            if error != nil { self.connection.cancel() } else { then() }
        })
    }

    private enum Parsed {
        case request(HTTPRequest, consumed: Int, keepAlive: Bool)
        case incomplete
        case bad(Int)
    }

    private func parse() -> Parsed {
        let separator = Data("\r\n\r\n".utf8)
        guard let headEnd = buffer.range(of: separator) else {
            return buffer.count > HTTPServer.maxHeaderBytes ? .bad(413) : .incomplete
        }
        let headData = buffer[buffer.startIndex..<headEnd.lowerBound]
        guard headData.count <= HTTPServer.maxHeaderBytes else { return .bad(413) }
        let head = String(decoding: headData, as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return .bad(400) }
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count == 3 else { return .bad(400) }
        let method = String(requestLine[0]).uppercased()
        var target = String(requestLine[1])
        let version = String(requestLine[2])
        // An absolute target (http://host/path) is reduced to its path.
        if target.hasPrefix("http://") || target.hasPrefix("https://"), let url = URL(string: target) {
            target = url.path.isEmpty ? "/" : url.path + (url.query.map { "?" + $0 } ?? "")
        }

        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { return .bad(400) }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if let existing = headers[name] { headers[name] = existing + ", " + value } else { headers[name] = value }
        }

        let bodyStart = headEnd.upperBound
        var body = Data()
        var consumedEnd = bodyStart
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            // Chunked request body: <size in hex>\r\n<data>\r\n … 0\r\n\r\n
            var i = bodyStart
            let crlf = Data("\r\n".utf8)
            while true {
                guard let lineEnd = buffer.range(of: crlf, in: i..<buffer.endIndex) else { return .incomplete }
                let sizeText = String(decoding: buffer[i..<lineEnd.lowerBound], as: UTF8.self)
                guard let size = Int(sizeText.split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? "", radix: 16) else { return .bad(400) }
                i = lineEnd.upperBound
                if size == 0 {
                    // Skip trailers up to the empty line.
                    guard let end = buffer.range(of: crlf, in: i..<buffer.endIndex) else { return .incomplete }
                    if end.lowerBound == i { consumedEnd = end.upperBound; break }
                    guard let trailersEnd = buffer.range(of: separator, in: i..<buffer.endIndex) else { return .incomplete }
                    consumedEnd = trailersEnd.upperBound
                    break
                }
                guard body.count + size <= HTTPServer.maxBodyBytes else { return .bad(413) }
                guard buffer.endIndex - i >= size + 2 else { return .incomplete }
                body.append(buffer[i..<(i + size)])
                i += size + 2
            }
        } else if let lengthText = headers["content-length"] {
            guard let length = Int(lengthText), length >= 0 else { return .bad(400) }
            guard length <= HTTPServer.maxBodyBytes else { return .bad(413) }
            guard buffer.endIndex - bodyStart >= length else { return .incomplete }
            body = buffer[bodyStart..<(bodyStart + length)]
            consumedEnd = bodyStart + length
        }

        var path = target
        var query: [String: String] = [:]
        if let q = target.firstIndex(of: "?") {
            path = String(target[..<q])
            query = HTTPRequest.parseForm(String(target[target.index(after: q)...]))
        }
        let connectionHeader = headers["connection"]?.lowercased() ?? ""
        let keepAlive = version == "HTTP/1.1" ? !connectionHeader.contains("close") : connectionHeader.contains("keep-alive")
        let request = HTTPRequest(method: method, path: path, query: query, headers: headers, body: Data(body))
        return .request(request, consumed: consumedEnd - buffer.startIndex, keepAlive: keepAlive)
    }
}
