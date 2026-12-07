import Foundation
import OSAKit

/// Runs JavaScript for Automation inside this process, so the Automation permission belongs to MacBridge.
/// The body gets the tool arguments as `A` and returns a value, which comes back as parsed JSON.
enum JXA {
    static func run(_ body: String, _ args: JSON, app: String) throws -> Any {
        let argData = try JSONSerialization.data(withJSONObject: args, options: [.withoutEscapingSlashes])
        let wrapped = "JSON.stringify((() => {\nconst A = \(String(decoding: argData, as: UTF8.self));\n\(body)\n})());\n"
        guard let lang = OSALanguage(forName: "JavaScript") else { throw BridgeError("JavaScript for Automation is not available on this Mac.") }
        let script = OSAScript(source: wrapped, language: lang)
        var errInfo: NSDictionary?
        let result = script.executeAndReturnError(&errInfo)
        if let errInfo { throw error(errInfo, app: app) }
        guard let text = result?.stringValue, let data = text.data(using: .utf8) else { return NSNull() }
        return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    static func error(_ info: NSDictionary, app: String) -> BridgeError {
        let num = (info[OSAScriptErrorNumberKey] as? NSNumber)?.intValue ?? 0
        var msg = (info[OSAScriptErrorMessageKey] as? String) ?? (info[OSAScriptErrorBriefMessageKey] as? String) ?? "Unknown error"
        msg = msg.replacingOccurrences(of: "Error: Error: ", with: "").replacingOccurrences(of: "Error: ", with: "")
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
    /// Runs AppleScript inside this process and returns the result as text.
    @discardableResult
    static func appleScript(_ source: String, app: String) throws -> String? {
        let script = OSAScript(source: source, language: OSALanguage(forName: "AppleScript"))
        var errInfo: NSDictionary?
        let result = script.executeAndReturnError(&errInfo)
        if let errInfo { throw JXA.error(errInfo, app: app) }
        return result?.stringValue
    }
}
