import Foundation

/// Opening a public https address that forwards to the local remote server.
/// Both tunnels are free and need nothing from MacBridge's authors: each person uses their own.
enum Tunnel {
    /// The tunnel program for a kind, looked up in the usual places (a background app has a minimal PATH).
    static func binary(_ kind: RemoteConfig.Tunnel) -> String? {
        let candidates: [String]
        switch kind {
        case .tailscale:
            // The Mac App Store and standalone Tailscale apps carry the command-line tool inside the app.
            candidates = ["/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale"]
        case .cloudflare:
            candidates = ["/opt/homebrew/bin/cloudflared", "/usr/local/bin/cloudflared"]
        case .custom:
            return "" // nothing to run
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func installHelpURL(_ kind: RemoteConfig.Tunnel) -> URL? {
        switch kind {
        case .tailscale: return URL(string: "https://tailscale.com/download/mac")
        case .cloudflare: return URL(string: "https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/downloads/")
        case .custom: return nil
        }
    }

    /// The Tailscale funnel URL a page may send the person to; anything else is ignored.
    static func isTrustedApprovalURL(_ s: String) -> Bool {
        guard let url = URL(string: s), url.scheme == "https", let host = url.host?.lowercased() else { return false }
        return host == "login.tailscale.com"
    }
}

/// Runs the tunnel for `mac-bridge remote` and reports its state.
final class TunnelRunner: @unchecked Sendable {
    let kind: RemoteConfig.Tunnel
    let port: Int
    let config: RemoteConfig
    /// Called on every change: (status, public URL, message, approval URL).
    let report: (RemoteState.Status, String?, String?, String?) -> Void

    private let lock = NSLock()
    private var process: Process?
    private var stopping = false
    private var url: String?

    var publicURL: String? { lock.withLock { url } }

    init(config: RemoteConfig, report: @escaping (RemoteState.Status, String?, String?, String?) -> Void) {
        self.kind = config.tunnel
        self.port = config.port
        self.config = config
        self.report = report
    }

    func start() {
        switch kind {
        case .custom:
            guard let raw = config.publicURL?.trimmingCharacters(in: .whitespaces), raw.hasPrefix("https://"),
                  let base = URL(string: raw), base.host != nil else {
                report(.error, nil, String(localized: "Set publicURL (an https address) in remote.json to use your own address."), nil)
                return
            }
            setURL(raw.hasSuffix("/") ? String(raw.dropLast()) : raw)
            report(.running, publicURL, nil, nil)
        case .tailscale:
            DispatchQueue.global().async { self.startTailscale() }
        case .cloudflare:
            DispatchQueue.global().async { self.startCloudflare() }
        }
    }

    /// Stops the tunnel. Tailscale's funnel setting is turned off so the address stops answering.
    func stop() {
        lock.withLock { stopping = true }
        let p = lock.withLock { process }
        if let p, p.isRunning { p.terminate() }
        if kind == .tailscale, let bin = Tunnel.binary(.tailscale) {
            _ = try? runProcess(bin, ["funnel", "--https=443", "off"], timeout: 20)
        }
    }

    private func setURL(_ s: String?) { lock.withLock { url = s } }
    private var isStopping: Bool { lock.withLock { stopping } }

    // MARK: Tailscale Funnel

    private func startTailscale() {
        guard let bin = Tunnel.binary(.tailscale) else {
            report(.error, nil, String(localized: "Tailscale isn't installed. Install it from tailscale.com/download and sign in."), nil)
            return
        }
        // 1. Tailscale must be running and signed in; its name on the tailnet gives the address.
        guard let dnsName = tailscaleDNSName(bin) else { return }
        let base = "https://" + dnsName
        report(.starting, nil, String(localized: "Turning on Tailscale Funnel…"), nil)

        // 2. Forward https://<name>:443 to the local server, in the background (the setting stays in Tailscale).
        //    The first time, Tailscale prints a link where the person allows Funnel for the tailnet, and waits.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = ["funnel", "--bg", "--https=443", "http://127.0.0.1:\(port)"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        let collected = OutputCollector()
        out.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            let text = collected.append(data)
            if let link = Self.firstMatch(#"https://login\.tailscale\.com/[^\s"']+"#, in: text), Tunnel.isTrustedApprovalURL(link) {
                self?.report(.needsApproval, nil, String(localized: "Tailscale asks you to allow Funnel for your tailnet (once)."), link)
            }
        }
        do { try p.run() } catch {
            report(.error, nil, String(localized: "Couldn't run Tailscale: \(error.localizedDescription)"), nil)
            return
        }
        lock.withLock { process = p }
        // Approval can take a while; give up after 15 minutes.
        let deadline = DispatchTime.now() + 15 * 60
        DispatchQueue.global().asyncAfter(deadline: deadline) { if p.isRunning { p.terminate() } }
        p.waitUntilExit()
        out.fileHandleForReading.readabilityHandler = nil
        lock.withLock { process = nil }
        if isStopping { return }

        let text = collected.text
        guard p.terminationStatus == 0 else {
            let detail = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").suffix(3).joined(separator: " ")
            report(.error, nil, detail.isEmpty ? String(localized: "Tailscale couldn't turn on Funnel.") : String(localized: "Tailscale couldn't turn on Funnel: \(detail)"), nil)
            return
        }
        setURL(base)
        log("tunnel ready: \(base)")
        report(.running, base, nil, nil)
    }

    /// The Mac's MagicDNS name (e.g. my-mac.tail1234.ts.net), or nil after reporting what is wrong.
    private func tailscaleDNSName(_ bin: String) -> String? {
        let result = try? runProcess(bin, ["status", "--json"], timeout: 20)
        guard let result, let json = (try? JSONSerialization.jsonObject(with: Data(result.1.utf8))) as? JSON else {
            report(.error, nil, String(localized: "Tailscale isn't running. Open Tailscale and sign in, then turn remote access on again."), nil)
            log("tailscale status failed: \(result?.2 ?? "no output")")
            return nil
        }
        guard (json["BackendState"] as? String) == "Running" else {
            let state = json["BackendState"] as? String ?? "?"
            report(.error, nil, String(localized: "Tailscale isn't connected (\(state)). Open Tailscale and sign in."), nil)
            return nil
        }
        guard let me = json["Self"] as? JSON, var name = me["DNSName"] as? String, !name.isEmpty else {
            report(.error, nil, String(localized: "Tailscale didn't give this Mac a name. Turn on MagicDNS and HTTPS in the Tailscale admin console."), nil)
            return nil
        }
        if name.hasSuffix(".") { name.removeLast() }
        return name.lowercased()
    }

    // MARK: Cloudflare quick tunnel

    private func startCloudflare() {
        guard let bin = Tunnel.binary(.cloudflare) else {
            report(.error, nil, String(localized: "cloudflared isn't installed. In Terminal: brew install cloudflared"), nil)
            return
        }
        var delay: TimeInterval = 2
        while !isStopping {
            report(.starting, nil, String(localized: "Starting the Cloudflare tunnel…"), nil)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: bin)
            p.arguments = ["tunnel", "--no-autoupdate", "--url", "http://127.0.0.1:\(port)"]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = out
            p.standardInput = FileHandle.nullDevice
            let collected = OutputCollector()
            out.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty else { handle.readabilityHandler = nil; return }
                let text = collected.append(data)
                guard let self, self.publicURL == nil else { return }
                // cloudflared prints the new address in a box; api.trycloudflare.com is the service it asks.
                let urls = Self.allMatches(#"https://[a-z0-9-]+\.trycloudflare\.com"#, in: text).filter { !$0.hasPrefix("https://api.") }
                if let found = urls.first {
                    self.setURL(found)
                    log("tunnel ready: \(found)")
                    self.report(.running, found, String(localized: "This address changes every time the tunnel starts again."), nil)
                }
            }
            do { try p.run() } catch {
                report(.error, nil, String(localized: "Couldn't run cloudflared: \(error.localizedDescription)"), nil)
                return
            }
            lock.withLock { process = p }
            let started = Date()
            p.waitUntilExit()
            out.fileHandleForReading.readabilityHandler = nil
            lock.withLock { process = nil }
            setURL(nil)
            if isStopping { return }
            // Ran for a while: start again quickly. Failed at once: back off, up to a minute.
            delay = Date().timeIntervalSince(started) > 60 ? 2 : min(delay * 2, 60)
            let tail = collected.text.split(separator: "\n").suffix(2).joined(separator: " ")
            report(.error, nil, String(localized: "The Cloudflare tunnel stopped; starting it again.") + (tail.isEmpty ? "" : " (\(tail))"), nil)
            Thread.sleep(forTimeInterval: delay)
        }
    }

    // MARK: Helpers

    static func firstMatch(_ pattern: String, in text: String) -> String? { allMatches(pattern, in: text).first }

    static func allMatches(_ pattern: String, in text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }
}

/// Collects a child process's output from its readability handler (another thread).
private final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    /// Adds data and returns everything so far (kept to the last 64 KB).
    func append(_ more: Data) -> String {
        lock.withLock {
            data.append(more)
            if data.count > 64 * 1024 { data = data.suffix(64 * 1024) }
            return String(decoding: data, as: UTF8.self)
        }
    }

    var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
}
