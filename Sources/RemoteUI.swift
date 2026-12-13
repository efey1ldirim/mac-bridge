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

// MARK: - Shared pieces

extension BridgeModel {
    /// Whether the background server is up and reachable through its tunnel.
    var remoteRunning: Bool {
        guard remote.enabled, !remoteBusy, let state = remoteState else { return false }
        return state.status == .running && state.processAlive
    }

    /// The address to paste into Claude, once the tunnel has one.
    var remoteConnectorURL: String? { remoteRunning ? remoteState?.connectorURL : nil }

    /// The Tailscale page that allows Funnel, when the server is waiting for it.
    var remoteApprovalURL: URL? {
        guard remote.enabled, let state = remoteState, state.status == .needsApproval,
              let link = state.approvalURL, Tunnel.isTrustedApprovalURL(link) else { return nil }
        return URL(string: link)
    }
}

/// How the background server is doing, as one line: a symbol carrying the colour and a short text.
struct RemoteStatus: View {
    @ObservedObject var model: BridgeModel

    var body: some View {
        let state = model.remoteState
        if let error = model.remoteError {
            StatusLine(symbol: "xmark.octagon.fill", tint: .red, text: error)
        } else if !model.remote.enabled {
            Text("Claude on the web, on your phone and in Claude Duet can use the apps you share.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if model.remoteBusy || state == nil || state?.status == .starting {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(state?.message ?? String(localized: "Starting…"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } else if let state, state.status != .stopped, !state.processAlive {
            // The server stopped without saying so (for example it was killed); launchd normally starts it again.
            StatusLine(symbol: "pause.circle.fill", tint: .orange, text: String(localized: "Not running"))
        } else if let state {
            switch state.status {
            case .running:
                HStack(spacing: 6) {
                    Circle().fill(Color.green).frame(width: 8, height: 8)
                    Text(String(localized: "On") + " · " + model.remote.tunnel.name)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            case .needsApproval:
                StatusLine(symbol: "hand.raised.fill", tint: .orange, text: String(localized: "Waiting for your approval in Tailscale"))
            case .error:
                StatusLine(symbol: "xmark.octagon.fill", tint: .red, text: state.message ?? String(localized: "Something went wrong."))
            case .stopped, .starting:
                StatusLine(symbol: "pause.circle.fill", tint: .orange, text: String(localized: "Not running"))
            }
        }
    }
}

/// A small icon button that copies a value and shows a check mark for a moment.
struct CopyButton: View {
    let value: String
    let model: BridgeModel
    @State private var copied = false

    var body: some View {
        Button {
            model.copyToClipboard(value)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .frame(width: 16)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.borderless)
        .help(copied ? String(localized: "Copied") : String(localized: "Copy"))
        .accessibilityLabel(copied ? String(localized: "Copied") : String(localized: "Copy"))
    }
}

/// The access code, hidden until the eye is pressed, so it doesn't show up in screenshots.
struct AccessCodeText: View {
    let code: String
    @Binding var revealed: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(revealed ? code : String(code.map { $0 == "-" ? "-" : "•" }))
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(1)
            Button {
                revealed.toggle()
            } label: {
                Image(systemName: revealed ? "eye.slash" : "eye").frame(width: 16)
            }
            .buttonStyle(.borderless)
            .help(revealed ? String(localized: "Hide") : String(localized: "Show"))
            .accessibilityLabel(revealed ? String(localized: "Hide") : String(localized: "Show"))
        }
    }
}

/// The apps Claude may use remotely: a quiet list of the connected apps with Read and Write checkboxes.
struct SharedAppsList: View {
    @ObservedObject var model: BridgeModel

    var body: some View {
        let connected = BridgeApp.allCases.filter { model.config[$0].connected }
        if connected.isEmpty {
            Label {
                Text("Connect apps in the MacBridge window first; then choose here which ones Claude may use remotely.")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
            }
            .foregroundStyle(.secondary)
        } else {
            VStack(spacing: 0) {
                ForEach(Array(connected.enumerated()), id: \.element.id) { index, app in
                    if index > 0 { Divider().padding(.leading, 46) }
                    row(app)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
            )
            .toggleStyle(.checkbox)
        }
    }

    private func row(_ app: BridgeApp) -> some View {
        let local = model.config[app]
        let remote = model.remote[app]
        return HStack(spacing: 12) {
            AppIcon(bundleIDs: app.bundleIDs, size: 24)
            Text(app.name)
            Spacer(minLength: 12)
            Toggle("Read", isOn: Binding(get: { local.read && remote.read }, set: { model.setRemoteRead(app, $0) }))
                .disabled(!local.read)
                .help(app.readSummary)
            Group {
                if let write = app.writeSummary {
                    Toggle("Write", isOn: Binding(get: { local.write && remote.write }, set: { model.setRemoteWrite(app, $0) }))
                        .disabled(!local.write)
                        .help(write)
                } else {
                    Toggle("Write", isOn: .constant(false))
                        .disabled(true)
                        .help(String(localized: "Writing to \(app.name) isn't supported: Apple doesn't offer a way to do it."))
                }
            }
            .frame(width: 80, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

// MARK: - The Remote Access card

/// The Remote Access card. Off: one line and a Set Up button. On: the status, the two values Claude needs,
/// and the shared apps. Everything that needs explaining happens in the setup guide (RemoteSetup.swift).
struct RemoteSection: View {
    @ObservedObject var model: BridgeModel
    @State private var guide: RemoteSetupStep?
    @State private var showSharedApps = false
    @State private var revealCode = false
    @State private var confirmNewCode = false

    private var remote: RemoteConfig { model.remote }
    /// Set up before: the access code is made the first time remote access is turned on.
    private var setUpBefore: Bool { !remote.accessCode.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
            if remote.enabled {
                Divider()
                details
                    .padding(.vertical, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CardSurface())
        .animation(.easeInOut(duration: 0.2), value: remote.enabled)
        .sheet(item: $guide) { step in
            RemoteSetupView(model: model, start: step) { guide = nil }
        }
        .sheet(isPresented: $showSharedApps) {
            SharedAppsSheet(model: model) { showSharedApps = false }
        }
        .confirmationDialog(String(localized: "Make a new access code?"), isPresented: $confirmNewCode) {
            Button("New Code", role: .destructive) { model.newAccessCode() }
        } message: {
            Text("Every Claude connected now is signed out and has to sign in again with the new code.")
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(model.remoteRunning ? Color.accentColor : Color.secondary.opacity(0.18))
                Image(systemName: "globe")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(model.remoteRunning ? Color.white : Color.secondary)
            }
            .frame(width: 40, height: 40)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text("Use from Anywhere")
                    .font(.headline)
                RemoteStatus(model: model)
            }

            Spacer(minLength: 12)

            if model.remoteBusy {
                ProgressView().controlSize(.small)
            }
            if remote.enabled {
                moreMenu
                Toggle("Remote Access", isOn: Binding(get: { true }, set: { if !$0 { model.turnOffRemote() } }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .disabled(model.remoteBusy)
                    .help(String(localized: "Turns remote access off. The address stops working until you turn it on again."))
            } else if setUpBefore {
                moreMenu
                Button("Turn On") { model.turnOnRemote() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.remoteBusy || !tunnelInstalled)
                    .help(tunnelInstalled ? "" : missingTunnelText)
            } else {
                Button("Set Up…") { guide = .intro }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
        }
    }

    private var tunnelInstalled: Bool {
        remote.tunnel == .custom || (model.remoteTunnelInstalled[remote.tunnel] ?? false)
    }

    private var missingTunnelText: String {
        remote.tunnel == .tailscale
            ? String(localized: "Tailscale isn't installed. Install it, sign in, then come back.")
            : String(localized: "cloudflared isn't installed. In Terminal: brew install cloudflared")
    }

    private var moreMenu: some View {
        Menu {
            Button("Setup Guide…") { guide = .intro }
            Button("How to Add to Claude…") { guide = .claude }
                .disabled(model.remoteConnectorURL == nil)
            Divider()
            Button("New Access Code…") { confirmNewCode = true }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(String(localized: "More"))
    }

    // MARK: Details (on)

    @ViewBuilder private var details: some View {
        if let url = model.remoteApprovalURL {
            DetailRow(label: String(localized: "Tailscale")) {
                Text("Allow Funnel once in your browser; MacBridge continues by itself.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Allow Funnel…") { NSWorkspace.shared.open(url) }
                    .buttonStyle(.borderedProminent)
            }
            Divider().padding(.leading, 20)
        } else if !model.remoteRunning, !model.remoteBusy, let state = model.remoteState,
                  state.status == .error || state.status == .stopped || !state.processAlive {
            DetailRow(label: String(localized: "Tunnel")) {
                Text("The tunnel isn't running.")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("Try Again") { model.turnOnRemote() }
            }
            Divider().padding(.leading, 20)
        }

        DetailRow(label: String(localized: "Connector address")) {
            if let url = model.remoteConnectorURL {
                Text(url)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                CopyButton(value: url, model: model)
            } else {
                Text("Appears when the tunnel is ready.")
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 8)
            }
        }
        Divider().padding(.leading, 20)

        DetailRow(label: String(localized: "Access code")) {
            AccessCodeText(code: remote.accessCode, revealed: $revealCode)
            Spacer(minLength: 8)
            CopyButton(value: remote.accessCode, model: model)
        }
        Divider().padding(.leading, 20)

        DetailRow(label: String(localized: "Shared apps")) {
            sharedSummary
            Spacer(minLength: 8)
            Button("Edit…") { showSharedApps = true }
        }

        if let note = model.remoteRunning ? model.remoteState?.message : nil {
            Text(note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .padding(.bottom, 8)
        }
    }

    @ViewBuilder private var sharedSummary: some View {
        let shared = BridgeApp.allCases.filter { app in
            let local = model.config[app]
            return local.connected && ((local.read && remote[app].read) || (local.write && remote[app].write))
        }
        if shared.isEmpty {
            Text("None yet").foregroundStyle(.secondary)
        } else {
            HStack(spacing: -4) {
                ForEach(shared) { app in
                    AppIcon(bundleIDs: app.bundleIDs, size: 22)
                        .help(app.name)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(shared.map(\.name).joined(separator: ", "))
        }
    }
}

/// A row of the card: a label on the left, then the content.
private struct DetailRow<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 12) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 150, alignment: .leading)
            content
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .frame(minHeight: 44)
    }
}

/// The shared apps, edited in a sheet so the card stays short.
struct SharedAppsSheet: View {
    @ObservedObject var model: BridgeModel
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Shared Apps")
                .font(.title2.weight(.bold))
            Text("Claude can use only the apps you tick here, and never more than their own Read and Write allow.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                SharedAppsList(model: model)
            }
            .frame(maxHeight: 380)
            HStack {
                Spacer()
                Button("Done", action: onDone)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 500)
    }
}
