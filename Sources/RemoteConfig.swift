import Foundation

/// Remote access: Claude in the cloud (claude.ai, the Claude apps, Claude Duet) reaching this Mac through a tunnel.
/// Off until the person turns it on, and then only the apps chosen here are shared (and only as far as the
/// normal Read / Write settings already allow).
///
/// Stored in ~/Library/Application Support/MacBridge/remote.json, readable only by this user (it holds the access code).
struct RemoteConfig: Codable, Equatable {
    enum Tunnel: String, Codable, CaseIterable, Identifiable {
        /// Tailscale Funnel: a free Tailscale account, a fixed https://<mac>.<tailnet>.ts.net address.
        case tailscale
        /// A Cloudflare quick tunnel: no account, but a new https://….trycloudflare.com address on every start.
        case cloudflare
        /// The person runs their own reverse proxy and writes its address in `publicURL`.
        case custom

        var id: String { rawValue }
        var name: String {
            switch self {
            case .tailscale: return "Tailscale Funnel"
            case .cloudflare: return "Cloudflare"
            case .custom: return String(localized: "My own address")
            }
        }
    }

    var enabled = false
    var tunnel: Tunnel = .tailscale
    /// The local port the HTTP server listens on (127.0.0.1 only); the tunnel forwards to it.
    var port = 8787
    /// Only for `.custom`: the https address that reaches 127.0.0.1:port.
    var publicURL: String? = nil
    /// The code the person types on the sign-in page to prove the Mac is theirs. Changing it signs every
    /// connected Claude out.
    var accessCode = ""
    /// Per app: what remote Claude may do. Never more than the app's normal Read / Write settings.
    var apps: [String: AccessConfig.Access] = [:]
    /// Hosts that may receive sign-in codes (the OAuth redirect). Loopback addresses are always allowed.
    /// nil means the default: Claude's own hosts.
    var allowedRedirectHosts: [String]? = nil

    static let defaultRedirectHosts = ["claude.ai", "claude.com"]

    init() {}

    // Every field is optional in the file, so older or hand-edited files still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        tunnel = (try? c.decodeIfPresent(Tunnel.self, forKey: .tunnel)) ?? .tailscale
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 8787
        publicURL = try c.decodeIfPresent(String.self, forKey: .publicURL)
        accessCode = try c.decodeIfPresent(String.self, forKey: .accessCode) ?? ""
        apps = try c.decodeIfPresent([String: AccessConfig.Access].self, forKey: .apps) ?? [:]
        allowedRedirectHosts = try c.decodeIfPresent([String].self, forKey: .allowedRedirectHosts)
    }

    subscript(app: BridgeApp) -> AccessConfig.Access {
        get { apps[app.rawValue] ?? AccessConfig.Access() }
        set { apps[app.rawValue] = newValue }
    }

    /// Whether remote Claude may use this app (reading or writing). The normal settings are checked separately.
    func allows(_ app: BridgeApp, write: Bool) -> Bool {
        write ? self[app].write : self[app].read
    }

    var redirectHosts: [String] { allowedRedirectHosts ?? Self.defaultRedirectHosts }

    // MARK: Access code

    /// 12 characters from an alphabet without look-alikes (0/O, 1/I/L), shown as XXXX-XXXX-XXXX: 60 random bits.
    static func newAccessCode() -> String {
        let alphabet = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
        var rng = SystemRandomNumberGenerator()
        let chars = (0..<12).map { _ in alphabet[Int(rng.next(upperBound: UInt64(alphabet.count)))] }
        return stride(from: 0, to: 12, by: 4).map { String(chars[$0..<$0 + 4]) }.joined(separator: "-")
    }

    /// Codes are compared without case, spaces or dashes.
    static func normalize(_ code: String) -> String {
        code.uppercased().filter { $0.isLetter || $0.isNumber }
    }

    // MARK: Storage

    static var directory: URL { AccessConfig.fileURL.deletingLastPathComponent() }
    static var fileURL: URL { directory.appendingPathComponent("remote.json") }

    nonisolated(unsafe) private static var cache: (date: Date?, config: RemoteConfig)?
    private static let lock = NSLock()

    /// The current settings; re-read whenever the file changes.
    static func current() -> RemoteConfig {
        lock.lock(); defer { lock.unlock() }
        let date = (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
        if let cache, cache.date == date { return cache.config }
        var config = RemoteConfig()
        if let data = try? Data(contentsOf: fileURL), let decoded = try? JSONDecoder().decode(RemoteConfig.self, from: data) {
            config = decoded
        }
        for app in BridgeApp.allCases where !app.hasWrite { config[app].write = false }
        cache = (date, config)
        return config
    }

    func save() throws {
        try FileManager.default.createDirectory(at: RemoteConfig.directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try writePrivate(try encoder.encode(self), to: RemoteConfig.fileURL)
    }
}

/// Writes a file that only this user can read (mode 600).
func writePrivate(_ data: Data, to url: URL) throws {
    try data.write(to: url, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
}

/// What the remote server is doing, for the MacBridge window. Written by `mac-bridge remote`
/// to ~/Library/Application Support/MacBridge/remote-state.json.
struct RemoteState: Codable, Equatable {
    enum Status: String, Codable {
        case starting
        /// The tunnel needs the person's approval in a browser (Tailscale asks once to turn on Funnel).
        case needsApproval
        case running
        case error
        case stopped
    }

    var status: Status
    /// The public base address, e.g. https://my-mac.tail1234.ts.net (no trailing slash).
    var url: String? = nil
    var message: String? = nil
    /// Where to approve the tunnel (only for .needsApproval).
    var approvalURL: String? = nil
    var pid: Int32 = getpid()
    var updated = Date()

    /// The address to add in Claude as a custom connector.
    var connectorURL: String? { url.map { $0 + "/mcp" } }

    static var fileURL: URL { RemoteConfig.directory.appendingPathComponent("remote-state.json") }

    static func read() -> RemoteState? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(RemoteState.self, from: data)
    }

    func write() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(at: RemoteConfig.directory, withIntermediateDirectories: true)
            try writePrivate(try encoder.encode(self), to: RemoteState.fileURL)
        } catch {
            log("couldn't write remote-state.json: \(error.localizedDescription)")
        }
    }

    /// Whether the process that wrote this state is still alive.
    var processAlive: Bool { kill(pid, 0) == 0 || errno == EPERM }
}
