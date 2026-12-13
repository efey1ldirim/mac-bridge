import Foundation

/// Keeps `mac-bridge remote` running in the background with launchd while remote access is on: it starts at login,
/// starts again if it stops, and keeps working after the MacBridge window is closed.
///
/// ~/Library/LaunchAgents/local.mac-bridge.remote.plist; its log is ~/Library/Logs/MacBridge/remote.log.
enum RemoteAgent {
    static let label = "local.mac-bridge.remote"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent(label + ".plist")
    }

    static var logURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/MacBridge/remote.log")
    }

    private static var domain: String { "gui/\(getuid())" }

    static var installed: Bool { FileManager.default.fileExists(atPath: plistURL.path) }

    /// Writes the launch agent for this copy of MacBridge and (re)starts it.
    static func install() throws {
        let executable = ClaudeClients.executable
        if executable.contains("/AppTranslocation/") {
            throw BridgeError(String(localized: "Move MacBridge to the Applications folder, open it from there, then connect again."))
        }
        let fm = FileManager.default
        try fm.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executable, "remote"],
            "RunAtLoad": true,
            // Started again after a crash or a settings change (non-zero exit); not after Turn Off (exit 0).
            "KeepAlive": ["SuccessfulExit": false],
            "ThrottleInterval": 10,
            // Only in the logged-in session, where macOS's privacy permissions for MacBridge apply.
            "LimitLoadToSessionType": "Aqua",
            "StandardOutPath": logURL.path,
            "StandardErrorPath": logURL.path,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        // Replace a running copy (for example from an older location).
        _ = try? runProcess("/bin/launchctl", ["bootout", "\(domain)/\(label)"], timeout: 20)
        try data.write(to: plistURL, options: .atomic)
        let (code, out, err) = try runProcess("/bin/launchctl", ["bootstrap", domain, plistURL.path], timeout: 20)
        guard code == 0 else {
            let detail = [err, out].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? "exit code \(code)"
            throw BridgeError(String(localized: "Couldn't start remote access in the background: \(detail)"))
        }
    }

    /// Stops the background server and removes the launch agent. The server turns the tunnel off as it stops.
    static func remove() {
        _ = try? runProcess("/bin/launchctl", ["bootout", "\(domain)/\(label)"], timeout: 30)
        try? FileManager.default.removeItem(at: plistURL)
    }

    /// Restarts the background server (after its settings changed).
    static func restart() {
        _ = try? runProcess("/bin/launchctl", ["kickstart", "-k", "\(domain)/\(label)"], timeout: 20)
    }
}
