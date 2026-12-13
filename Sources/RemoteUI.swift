import SwiftUI
import AppKit

// MARK: - Model: remote access

extension BridgeModel {
    /// The background server writes its state to a file; the window reads it every two seconds.
    func startRemotePolling() {
        remoteTimer?.invalidate()
        remoteTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollRemote() }
        }
    }

    func pollRemote() {
        let config = RemoteConfig.current()
        if config != remote { remote = config }
        let state = RemoteState.read()
        if state != remoteState { remoteState = state }
        var installed: [RemoteConfig.Tunnel: Bool] = [:]
        for tunnel in RemoteConfig.Tunnel.allCases { installed[tunnel] = Tunnel.binary(tunnel) != nil }
        if installed != remoteTunnelInstalled { remoteTunnelInstalled = installed }
    }

    func turnOnRemote() {
        remoteError = nil
        var next = RemoteConfig.current()
        if next.accessCode.isEmpty { next.accessCode = RemoteConfig.newAccessCode() }
        next.enabled = true
        guard saveRemote(next) else { return }
        // Forget the last run's state, so the window shows "Starting…" until the new server reports.
        try? FileManager.default.removeItem(at: RemoteState.fileURL)
        remoteState = nil
        remoteBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            var failure: String?
            do { try RemoteAgent.install() } catch {
                failure = (error as? BridgeError)?.message ?? error.localizedDescription
            }
            DispatchQueue.main.async {
                self.remoteBusy = false
                if let failure {
                    self.remoteError = failure
                    var off = RemoteConfig.current()
                    off.enabled = false
                    self.saveRemote(off)
                }
                self.pollRemote()
            }
        }
    }

    func turnOffRemote() {
        remoteError = nil
        var next = RemoteConfig.current()
        next.enabled = false
        saveRemote(next)
        remoteBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            RemoteAgent.remove()
            DispatchQueue.main.async {
                self.remoteBusy = false
                self.pollRemote()
            }
        }
    }

    func setRemoteTunnel(_ tunnel: RemoteConfig.Tunnel) {
        var next = RemoteConfig.current()
        next.tunnel = tunnel
        saveRemote(next)
    }

    func setRemoteRead(_ app: BridgeApp, _ on: Bool) {
        var next = RemoteConfig.current()
        next[app].read = on
        saveRemote(next)
    }

    func setRemoteWrite(_ app: BridgeApp, _ on: Bool) {
        var next = RemoteConfig.current()
        next[app].write = on
        saveRemote(next)
    }

    /// A new access code: every Claude connected with the old one is signed out at once.
    func newAccessCode() {
        var next = RemoteConfig.current()
        next.accessCode = RemoteConfig.newAccessCode()
        saveRemote(next)
    }

    func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @discardableResult
    private func saveRemote(_ next: RemoteConfig) -> Bool {
        do {
            try next.save()
            remote = RemoteConfig.current()
            return true
        } catch {
            remoteError = String(localized: "Couldn't save the setting: \(error.localizedDescription)")
            return false
        }
    }
}

// MARK: - View

/// The Remote Access card: turn it on, see the connector address and the access code, choose what is shared.
struct RemoteSection: View {
    @ObservedObject var model: BridgeModel
    @State private var confirmNewCode = false

    private var remote: RemoteConfig { model.remote }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Use your Mac's apps from Claude on the web, on your phone and in Claude Duet, through a secure tunnel. Only the apps you share below are available, only while this Mac is awake, and only to someone who types this Mac's access code.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let error = model.remoteError {
                StatusLine(symbol: "xmark.octagon.fill", tint: .red, text: error)
            }

            if remote.enabled { onView } else { offView }

            Divider()
            sharedApps
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CardSurface())
        .confirmationDialog(String(localized: "Make a new access code?"), isPresented: $confirmNewCode) {
            Button("New Code", role: .destructive) { model.newAccessCode() }
        } message: {
            Text("Every Claude connected now is signed out and has to sign in again with the new code.")
        }
    }

    // MARK: Off

    private var tunnelInstalled: Bool { model.remoteTunnelInstalled[remote.tunnel] ?? false }

    @ViewBuilder private var offView: some View {
        Picker("Tunnel", selection: Binding(get: { remote.tunnel }, set: { model.setRemoteTunnel($0) })) {
            Text("Tailscale Funnel (recommended)").tag(RemoteConfig.Tunnel.tailscale)
            Text("Cloudflare (no account)").tag(RemoteConfig.Tunnel.cloudflare)
            if remote.tunnel == .custom {
                Text(RemoteConfig.Tunnel.custom.name).tag(RemoteConfig.Tunnel.custom)
            }
        }
        .pickerStyle(.radioGroup)

        Text(tunnelDescription)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

        if !tunnelInstalled && remote.tunnel != .custom {
            HStack(spacing: 10) {
                StatusLine(symbol: "exclamationmark.circle.fill", tint: .orange, text: missingTunnelText)
                if let url = Tunnel.installHelpURL(remote.tunnel) {
                    Link(String(localized: "How to install"), destination: url)
                }
            }
        }

        HStack {
            Button("Turn On Remote Access") { model.turnOnRemote() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.remoteBusy || (!tunnelInstalled && remote.tunnel != .custom))
            if model.remoteBusy { ProgressView().controlSize(.small) }
        }
    }

    private var tunnelDescription: String {
        switch remote.tunnel {
        case .tailscale:
            return String(localized: "Needs a free Tailscale account, signed in on this Mac. The address stays the same. The first time, Tailscale asks you in the browser to allow Funnel.")
        case .cloudflare:
            return String(localized: "No account needed, but the address changes every time the tunnel starts (for example after a restart), and you add the connector in Claude again.")
        case .custom:
            return String(localized: "Uses the address set as publicURL in remote.json; your own proxy forwards it to this Mac.")
        }
    }

    private var missingTunnelText: String {
        remote.tunnel == .tailscale
            ? String(localized: "Tailscale isn't installed. Install it, sign in, then come back.")
            : String(localized: "cloudflared isn't installed. In Terminal: brew install cloudflared")
    }

    // MARK: On

    @ViewBuilder private var onView: some View {
        status

        if let state = model.remoteState, state.status == .needsApproval,
           let link = state.approvalURL, Tunnel.isTrustedApprovalURL(link), let url = URL(string: link) {
            Button("Allow Funnel in Tailscale…") { NSWorkspace.shared.open(url) }
                .buttonStyle(.borderedProminent)
                .help("Opens Tailscale's page in your browser. Allow Funnel there once; MacBridge continues by itself.")
        }

        if let connector = model.remoteState?.status == .running ? model.remoteState?.connectorURL : nil {
            CopyRow(label: String(localized: "Connector address"), value: connector, model: model)
        }
        CopyRow(label: String(localized: "Access code"), value: remote.accessCode, model: model) {
            Button("New Code…") { confirmNewCode = true }
                .help("Makes a new code and signs out every Claude that is connected now.")
        }

        Text("In Claude: Settings → Connectors → Add custom connector. Paste the connector address; when the sign-in page opens, type the access code.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

        HStack {
            Button("Turn Off") { model.turnOffRemote() }
                .disabled(model.remoteBusy)
            if model.remoteBusy { ProgressView().controlSize(.small) }
            Spacer()
            Text(remote.tunnel.name)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var status: some View {
        let state = model.remoteState
        if model.remoteBusy || state == nil || state?.status == .starting {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(state?.message ?? String(localized: "Starting…")).foregroundStyle(.secondary)
            }
        } else if let state, state.status != .stopped, !state.processAlive {
            // The server stopped without saying so (for example it was killed); launchd normally starts it again.
            HStack(spacing: 10) {
                StatusLine(symbol: "pause.circle.fill", tint: .orange, text: String(localized: "Not running"))
                Button("Start Again") { model.turnOnRemote() }
            }
        } else if let state {
            switch state.status {
            case .running:
                StatusLine(symbol: "checkmark.circle.fill", tint: .green, text: String(localized: "On"))
                if let note = state.message {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            case .needsApproval:
                StatusLine(symbol: "hand.raised.fill", tint: .orange, text: String(localized: "Waiting for your approval in Tailscale"))
            case .error:
                StatusLine(symbol: "xmark.octagon.fill", tint: .red, text: state.message ?? String(localized: "Something went wrong."))
            case .stopped, .starting:
                HStack(spacing: 10) {
                    StatusLine(symbol: "pause.circle.fill", tint: .orange, text: String(localized: "Not running"))
                    Button("Start Again") { model.turnOnRemote() }
                }
            }
        }
    }

    // MARK: Shared apps

    @ViewBuilder private var sharedApps: some View {
        Text("Shared remotely")
            .font(.headline)
        let connected = BridgeApp.allCases.filter { model.config[$0].connected }
        if connected.isEmpty {
            Text("Connect apps above first; then choose here which ones Claude may use remotely.")
                .foregroundStyle(.secondary)
        } else {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                ForEach(connected) { app in
                    let local = model.config[app]
                    GridRow {
                        HStack(spacing: 8) {
                            AppIcon(bundleIDs: app.bundleIDs, size: 22)
                            Text(app.name)
                        }
                        Toggle("Read", isOn: Binding(get: { local.read && remote[app].read },
                                                     set: { model.setRemoteRead(app, $0) }))
                            .disabled(!local.read)
                            .help(app.readSummary)
                        if let write = app.writeSummary {
                            Toggle("Write", isOn: Binding(get: { local.write && remote[app].write },
                                                          set: { model.setRemoteWrite(app, $0) }))
                                .disabled(!local.write)
                                .help(write)
                        } else {
                            Color.clear.frame(width: 1, height: 1)
                        }
                    }
                }
            }
            .toggleStyle(.checkbox)
            Text("Nothing is shared until you tick it here, and never more than the app's own Read and Write allow.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// A label, a value in monospaced text that can be selected, and a Copy button.
private struct CopyRow<Extra: View>: View {
    let label: String
    let value: String
    let model: BridgeModel
    let extra: Extra

    init(label: String, value: String, model: BridgeModel, @ViewBuilder extra: () -> Extra = { EmptyView() }) {
        self.label = label
        self.value = value
        self.model = model
        self.extra = extra()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.subheadline.weight(.semibold))
            HStack(spacing: 10) {
                Text(value)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button("Copy") { model.copyToClipboard(value) }
                extra
            }
        }
    }
}
