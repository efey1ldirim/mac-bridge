import Foundation

/// Runs JavaScript for Automation and AppleScript in a child `osascript` process.
///
/// Not in this process: running OSA scripts in process makes macOS register the server as the MacBridge app
/// (LaunchServices check-in), and then double-clicking MacBridge.app only tries to bring that window-less server
/// forward ("MacBridge is no longer open", error -600) instead of opening the window.
/// The child inherits this process's responsibility, so the Automation permission is still MacBridge's.
enum JXA {
    /// The body gets the tool arguments as `A` and returns a value, which comes back as parsed JSON.
    static func run(_ body: String, _ args: JSON, app: String) throws -> Any {
        let argData = try JSONSerialization.data(withJSONObject: args, options: [.withoutEscapingSlashes])
        let wrapped = "JSON.stringify((() => {\nconst A = \(String(decoding: argData, as: UTF8.self));\n\(body)\n})());\n"
        let text = try OSA.run(wrapped, language: "JavaScript", app: app)
        guard let text, !text.isEmpty, text != "undefined", let data = text.data(using: .utf8) else { return NSNull() }
        return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    static func error(number num: Int, message: String, app: String) -> BridgeError {
        let msg = message.replacingOccurrences(of: "Error: Error: ", with: "").replacingOccurrences(of: "Error: ", with: "")
        let hint = "System Settings → Privacy & Security → Automation (Gizlilik ve Güvenlik → Otomasyon): under MacBridge, turn on \"\(app)\"."
        switch num {
        case -1743: return BridgeError("MacBridge is not allowed to control \(app). \(hint)")
        case -1744: return BridgeError("macOS is waiting for you to allow MacBridge to control \(app). Answer the dialog, or: \(hint)")
        case -1712: return BridgeError("\(app) took too long to answer (timeout).")
        case -600, -609: return BridgeError("Could not reach the \(app) app (\(msg)). Open \(app) once and try again.")
        default: return BridgeError("\(app): \(msg)" + (num != 0 && num != -2700 ? " (error \(num))" : ""))
        }
    }
}

enum OSA {
    /// Runs AppleScript and returns the result as text.
    @discardableResult
    static func appleScript(_ source: String, app: String) throws -> String? {
        try run(source, language: "AppleScript", app: app)
    }

    /// Runs a script with /usr/bin/osascript (the script goes in on standard input, never on the command line)
    /// and returns what it printed, or throws a readable error.
    static func run(_ source: String, language: String, app: String, timeout: TimeInterval = 180) throws -> String? {
        let (code, out, err) = try runProcess("/usr/bin/osascript", ["-l", language, "-"], input: Data(source.utf8), timeout: timeout)
        guard code == 0 else {
            // e.g. "-:120:180: execution error: Error: Error: No Notes folder called "x". (-2700)"
            var message = err.trimmingCharacters(in: .whitespacesAndNewlines)
            if let r = message.range(of: "execution error: ") { message = String(message[r.upperBound...]) }
            else if let r = message.range(of: "error: ") { message = String(message[r.upperBound...]) }
            var number = 0
            if let open = message.range(of: " (-", options: .backwards), message.hasSuffix(")"),
               let n = Int(message[message.index(open.lowerBound, offsetBy: 2)..<message.index(before: message.endIndex)]) {
                number = n
                message = String(message[..<open.lowerBound])
            }
            throw JXA.error(number: number, message: message.isEmpty ? "osascript failed (exit \(code))" : message, app: app)
        }
        var text = out
        if text.hasSuffix("\n") { text.removeLast() }
        return text
    }
}
