import Foundation
import AppKit

/// Adding MacBridge to Claude (the desktop app and Claude Code), and checking whether it is there.
enum ClaudeClients {
    enum Client: String, CaseIterable, Identifiable {
        case desktop, code
        var id: String { rawValue }
        var name: String { self == .desktop ? "Claude for Mac" : "Claude Code" }
    }

    enum Status: Equatable {
        case connected
        /// Added, but pointing at an older copy of MacBridge.
        case outdated
        case notConnected
        /// The client is not installed on this Mac.
        case unavailable
    }

    static let serverName = "mac-bridge"
    static var executable: String { Bundle.main.executablePath ?? CommandLine.arguments[0] }

    // MARK: Status

    static func status(_ client: Client) -> Status {
        switch client {
        case .desktop:
            guard desktopInstalled else { return .unavailable }
            let servers = (readJSON(desktopConfigURL)?["mcpServers"] as? JSON) ?? [:]
            return status(of: servers[serverName] as? JSON)
        case .code:
            guard claudeCLI != nil else { return .unavailable }
            let home = FileManager.default.homeDirectoryForCurrentUser
            let servers = (readJSON(home.appendingPathComponent(".claude.json"))?["mcpServers"] as? JSON) ?? [:]
            return status(of: servers[serverName] as? JSON)
        }
    }

    private static func status(of entry: JSON?) -> Status {
        guard let entry, let command = entry["command"] as? String else { return .notConnected }
        let same = URL(fileURLWithPath: command).standardizedFileURL.path == URL(fileURLWithPath: executable).standardizedFileURL.path
        return same ? .connected : .outdated
    }

    // MARK: Connecting

    /// Adds (or updates) MacBridge in the client's settings. Throws a readable error.
    static func connect(_ client: Client) throws {
        // An app opened straight from a download runs from a temporary copy (App Translocation);
        // Claude would be pointed at a path that disappears.
        if executable.contains("/AppTranslocation/") {
            throw BridgeError(String(localized: "Move MacBridge to the Applications folder, open it from there, then connect again."))
        }
        switch client {
        case .desktop: try connectDesktop()
        case .code: try connectCode()
        }
    }

    static var desktopConfigURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Claude/claude_desktop_config.json")
    }

    static var desktopInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") != nil
            || FileManager.default.fileExists(atPath: desktopConfigURL.deletingLastPathComponent().path)
    }

    private static func connectDesktop() throws {
        let url = desktopConfigURL
        let fm = FileManager.default
        var config: JSON = [:]
        if fm.fileExists(atPath: url.path) {
            guard let existing = readJSON(url) else {
                throw BridgeError(String(localized: "Couldn't read Claude's settings file (not valid JSON): \(url.path). Fix the file and try again."))
            }
            config = existing
            // Keep a copy of the file as it was.
            let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withYear, .withMonth, .withDay, .withTime])
                .replacingOccurrences(of: ":", with: "")
            try? fm.copyItem(at: url, to: url.deletingLastPathComponent().appendingPathComponent("claude_desktop_config.json.backup-\(stamp)"))
        } else {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        var servers = config["mcpServers"] as? JSON ?? [:]
        var entry = servers[serverName] as? JSON ?? [:]
        entry["command"] = executable
        entry["args"] = entry["args"] ?? ["serve"]
        entry["env"] = entry["env"] ?? [:] as JSON
        servers[serverName] = entry
        config["mcpServers"] = servers
        let data = try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: url, options: .atomic)
    }

    /// The `claude` command-line tool, looked up in the usual places (a GUI app has a minimal PATH).
    static var claudeCLI: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["/opt/homebrew/bin/claude", "/usr/local/bin/claude", "\(home)/.local/bin/claude",
                          "\(home)/.claude/local/claude", "\(home)/.npm-global/bin/claude", "\(home)/.bun/bin/claude"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func connectCode() throws {
        guard let cli = claudeCLI else { throw BridgeError(String(localized: "Claude Code (the claude command) wasn't found on this Mac.")) }
        // Replace an older entry, then add this copy for every project (user scope).
        _ = try? runProcess(cli, ["mcp", "remove", "--scope", "user", serverName], timeout: 30)
        let (code, out, err) = try runProcess(cli, ["mcp", "add", "--scope", "user", serverName, "--", executable, "serve"], timeout: 30)
        guard code == 0 else {
            let message = [err, out].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? String(localized: "exit code \(String(code))")
            throw BridgeError(String(localized: "Couldn't add MacBridge to Claude Code: \(message)"))
        }
    }

    private static func readJSON(_ url: URL) -> JSON? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? JSON
    }
}
