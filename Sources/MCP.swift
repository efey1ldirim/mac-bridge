import Foundation

struct Tool {
    let name: String
    let description: String
    let schema: JSON
    let writes: Bool
    let handler: (JSON) throws -> Any

    init(_ name: String, _ description: String, writes: Bool = false, properties: JSON = [:], required: [String] = [], handler: @escaping (JSON) throws -> Any) {
        self.name = name
        self.description = description
        self.writes = writes
        var schema: JSON = ["type": "object", "properties": properties, "additionalProperties": false]
        if !required.isEmpty { schema["required"] = required }
        self.schema = schema
        self.handler = handler
    }
}

// Schema helpers
func str(_ d: String, enum values: [String]? = nil) -> JSON {
    var j: JSON = ["type": "string", "description": d]
    if let values { j["enum"] = values }
    return j
}
func int(_ d: String) -> JSON { ["type": "integer", "description": d] }
func bool(_ d: String) -> JSON { ["type": "boolean", "description": d] }
func strArray(_ d: String) -> JSON { ["type": "array", "items": ["type": "string"], "description": d] }

let dateHint = "Local time (\(TimeZone.current.identifier)), ISO format: 2026-12-07 or 2026-12-07T14:30. Also: today, tomorrow, yesterday."

enum Registry {
    static let readOnly = ProcessInfo.processInfo.environment["MAC_BRIDGE_READONLY"] == "1"

    static let all: [Tool] = NotesTools.tools + RemindersTools.tools + CalendarTools.tools + JournalTools.tools
        + ContactsTools.tools + MessagesTools.tools + MailTools.tools + PhoneTools.tools + ShortcutsTools.tools

    /// Tools Claude may see: the apps connected in the MacBridge window, read and/or write as allowed there,
    /// and never write tools in read-only mode.
    static var visible: [Tool] { visible(remote: false) }

    /// Remote Claude (over the tunnel) sees only the tools allowed both normally and under Remote Access.
    static func visible(remote: Bool) -> [Tool] {
        let config = AccessConfig.current()
        let remoteConfig = remote ? RemoteConfig.current() : nil
        return all.filter { allowed($0, config, remote: remoteConfig) }
    }

    static func allowed(_ tool: Tool, _ config: AccessConfig, remote: RemoteConfig? = nil) -> Bool {
        if tool.writes && readOnly { return false }
        guard let app = BridgeApp.of(tool: tool.name) else { return false }
        if let remote, !remote.allows(app, write: tool.writes) { return false }
        return config.allows(app, write: tool.writes)
    }

    static func call(_ name: String, _ args: JSON, remote: Bool = false) throws -> Any {
        guard let tool = all.first(where: { $0.name == name }) else {
            throw BridgeError("Unknown tool \"\(name)\".")
        }
        if tool.writes && readOnly {
            throw BridgeError("\"\(name)\" changes data, and mac-bridge is running read-only (MAC_BRIDGE_READONLY=1).")
        }
        if let app = BridgeApp.of(tool: name), !AccessConfig.current().allows(app, write: tool.writes) {
            let what = tool.writes ? "writing to" : "reading from"
            throw BridgeError("\"\(name)\" is turned off: \(what) \(app.name) is not allowed. Turn it on in the MacBridge app (open MacBridge.app → \(app.name) → \(tool.writes ? String(localized: "Write") : String(localized: "Read"))).")
        }
        if remote, let app = BridgeApp.of(tool: name), !RemoteConfig.current().allows(app, write: tool.writes) {
            let what = tool.writes ? "writing to" : "reading from"
            throw BridgeError("\"\(name)\" is turned off for remote access: \(what) \(app.name) isn't shared. The Mac's owner can turn it on in the MacBridge app, under Remote Access.")
        }
        return try tool.handler(args)
    }
}

/// MCP over stdio: one JSON-RPC message per line. `handle` also answers remote requests (RemoteServer).
enum MCPServer {
    static let serverVersion = "1.0.0"
    static let supportedProtocols = ["2025-06-18", "2025-03-26", "2024-11-05"]

    private static let outputLock = NSLock()
    nonisolated(unsafe) private static var initialized = false

    static func run() {
        setvbuf(stdout, nil, _IOLBF, 0)
        log("started (read-only: \(Registry.readOnly ? "yes" : "no"), tools: \(Registry.visible.count))")
        watchAccessChanges()
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            guard let data = trimmed.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) else {
                send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
                continue
            }
            if let batch = obj as? [JSON] {
                let replies = batch.compactMap { handle($0) }
                if !replies.isEmpty { send(replies) }
            } else if let msg = obj as? JSON, let reply = handle(msg) {
                send(reply)
            }
        }
        log("stdin closed, exiting")
    }

    static func send(_ obj: Any) {
        guard var data = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else { return }
        data.append(0x0A)
        outputLock.lock(); defer { outputLock.unlock() }
        FileHandle.standardOutput.write(data)
    }

    /// When the person changes access in the MacBridge window, tell the client that the tool list changed.
    static func watchAccessChanges() {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        var last = AccessConfig.current()
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler {
            let now = AccessConfig.current()
            guard now != last else { return }
            last = now
            log("access settings changed, tools: \(Registry.visible.count)")
            if initialized { send(["jsonrpc": "2.0", "method": "notifications/tools/list_changed"]) }
        }
        timer.resume()
        accessTimer = timer
    }
    nonisolated(unsafe) private static var accessTimer: DispatchSourceTimer?

    /// Answers one JSON-RPC message; nil for notifications. `remote`: the request came over the tunnel.
    static func handle(_ msg: JSON, remote: Bool = false) -> JSON? {
        let method = msg["method"] as? String ?? ""
        if method == "notifications/initialized" && !remote { initialized = true }
        guard let id = msg["id"], !(id is NSNull) else { return nil } // notification: no reply
        let params = msg["params"] as? JSON ?? [:]
        func result(_ r: Any) -> JSON { ["jsonrpc": "2.0", "id": id, "result": r] }
        func error(_ code: Int, _ m: String) -> JSON { ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": m]] }

        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            let version = supportedProtocols.contains(asked) ? asked : supportedProtocols[0]
            return result([
                "protocolVersion": version,
                // Over HTTP there is no stream to announce changes on; the client lists the tools again when it needs them.
                "capabilities": ["tools": ["listChanged": !remote]],
                "serverInfo": ["name": "mac-bridge", "version": serverVersion],
                "instructions": (remote
                    ? "Remote access to Apple Notes, Reminders, Calendar, Journal, Contacts, Messages, Mail, Phone (call history) and Shortcuts on the person's Mac, through MacBridge. The Mac must be awake. Dates are the Mac's local time (\(TimeZone.current.identifier)) in ISO 8601."
                    : "Local access to Apple Notes, Reminders, Calendar, Journal, Contacts, Messages, Mail, Phone (call history) and Shortcuts on this Mac. Dates are local time (\(TimeZone.current.identifier)) in ISO 8601. Nothing leaves the Mac.")
                    + (Registry.readOnly ? " Read-only mode: no tool changes data." : " There is no delete tool.")
                    + " Which apps are connected, and whether reading and writing are allowed in each, is set by the person in the MacBridge app.",
            ])
        case "ping":
            return result([:] as JSON)
        case "tools/list":
            return result(["tools": Registry.visible(remote: remote).map { t -> JSON in
                var j: JSON = ["name": t.name, "description": t.description, "inputSchema": t.schema]
                j["annotations"] = ["readOnlyHint": !t.writes, "destructiveHint": false, "openWorldHint": false]
                return j
            }])
        case "tools/call":
            guard let name = params["name"] as? String else { return error(-32602, "Missing tool name") }
            let args = params["arguments"] as? JSON ?? [:]
            do {
                let value = try Registry.call(name, args, remote: remote)
                return result(["content": [["type": "text", "text": jsonText(value)]], "isError": false])
            } catch {
                let text = (error as? BridgeError)?.message ?? "\(error)"
                return result(["content": [["type": "text", "text": "Error: " + text]], "isError": true])
            }
        case "resources/list": return result(["resources": [] as [Any]])
        case "prompts/list": return result(["prompts": [] as [Any]])
        default:
            return error(-32601, "Method not found: \(method)")
        }
    }
}
