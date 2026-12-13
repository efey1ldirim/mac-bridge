import SwiftUI
import AppKit

/// The steps of the remote access setup guide.
enum RemoteSetupStep: Int, Identifiable, CaseIterable {
    case intro, tunnel, apps, turnOn, claude
    var id: Int { rawValue }
}

/// The setup guide for remote access, in the style of Apple's own setup sheets: one thing per page,
/// a large symbol and title, a short explanation, and one Continue button.
struct RemoteSetupView: View {
    @ObservedObject var model: BridgeModel
    let onClose: () -> Void
    @State private var step: RemoteSetupStep
    @State private var revealCode = false

    init(model: BridgeModel, start: RemoteSetupStep, onClose: @escaping () -> Void) {
        self.model = model
        self.onClose = onClose
        _step = State(initialValue: start)
    }

    private var remote: RemoteConfig { model.remote }

    var body: some View {
        VStack(spacing: 0) {
            PageDots(count: RemoteSetupStep.allCases.count, current: step.rawValue)
                .padding(.bottom, 26)

            Group {
                switch step {
                case .intro: intro
                case .tunnel: tunnel
                case .apps: apps
                case .turnOn: turnOn
                case .claude: claude
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .transition(.opacity)
            .id(step)

            footer
                .padding(.top, 20)
        }
        .padding(.horizontal, 48)
        .padding(.top, 24)
        .padding(.bottom, 26)
        .frame(width: 580, height: 640)
        .animation(.easeInOut(duration: 0.2), value: step)
    }

    // MARK: Footer

    @ViewBuilder private var footer: some View {
        VStack(spacing: 10) {
            Button(action: primaryAction) {
                Text(primaryTitle)
                    .frame(maxWidth: 260)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.extraLarge)
            .keyboardShortcut(.defaultAction)
            .disabled(!canContinue)

            Button(secondaryTitle, action: secondaryAction)
                .buttonStyle(.link)
                .keyboardShortcut(step == .intro ? .cancelAction : nil)
        }
    }

    private var primaryTitle: String {
        step == .claude ? String(localized: "Done") : String(localized: "Continue")
    }

    private var secondaryTitle: String {
        step == .intro ? String(localized: "Not Now") : String(localized: "Back")
    }

    private var canContinue: Bool {
        switch step {
        case .tunnel: return tunnelInstalled(remote.tunnel)
        case .turnOn: return model.remoteRunning
        default: return true
        }
    }

    private func primaryAction() {
        switch step {
        case .claude: onClose()
        case .apps:
            step = .turnOn
            if !remote.enabled { model.turnOnRemote() }
        default:
            if let next = RemoteSetupStep(rawValue: step.rawValue + 1) { step = next }
        }
    }

    private func secondaryAction() {
        if step == .intro { onClose(); return }
        if let previous = RemoteSetupStep(rawValue: step.rawValue - 1) { step = previous }
    }

    private func tunnelInstalled(_ tunnel: RemoteConfig.Tunnel) -> Bool {
        tunnel == .custom || (model.remoteTunnelInstalled[tunnel] ?? false)
    }

    // MARK: 1. Intro

    private var intro: some View {
        VStack(spacing: 0) {
            StepHeader(symbol: "globe",
                       title: String(localized: "Use MacBridge from Anywhere"),
                       detail: String(localized: "Let Claude on the web, on your phone and in Claude Duet work with the apps on this Mac."))
                .padding(.bottom, 30)

            VStack(alignment: .leading, spacing: 22) {
                SetupPoint(symbol: "checklist",
                      title: String(localized: "Only what you choose"),
                      detail: String(localized: "You pick which apps are shared, and never more than their own Read and Write allow."))
                SetupPoint(symbol: "key.fill",
                      title: String(localized: "Protected by an access code"),
                      detail: String(localized: "Only someone who types this Mac's access code can connect. You can change it at any time."))
                SetupPoint(symbol: "moon.zzz.fill",
                      title: String(localized: "Works while this Mac is awake"),
                      detail: String(localized: "If the Mac sleeps or goes offline, Claude can't reach it until it's back."))
            }
            .frame(maxWidth: 420, alignment: .leading)
        }
    }

    // MARK: 2. Tunnel

    private var tunnel: some View {
        VStack(spacing: 0) {
            StepHeader(symbol: "point.3.connected.trianglepath.dotted",
                       title: String(localized: "Choose a Tunnel"),
                       detail: String(localized: "A tunnel gives this Mac a secure internet address that Claude can reach. Both are free."))
                .padding(.bottom, 24)

            VStack(spacing: 12) {
                TunnelOption(model: model, tunnel: .tailscale,
                             title: String(localized: "Tailscale Funnel"),
                             badge: String(localized: "Recommended"),
                             detail: String(localized: "The address stays the same, so you add it to Claude only once. Needs a free Tailscale account."),
                             installed: tunnelInstalled(.tailscale))
                TunnelOption(model: model, tunnel: .cloudflare,
                             title: String(localized: "Cloudflare"),
                             badge: nil,
                             detail: String(localized: "No account needed, but the address changes each time the tunnel starts, and you add it to Claude again."),
                             installed: tunnelInstalled(.cloudflare))
                if remote.tunnel == .custom {
                    TunnelOption(model: model, tunnel: .custom,
                                 title: RemoteConfig.Tunnel.custom.name,
                                 badge: nil,
                                 detail: String(localized: "Uses the address set as publicURL in remote.json; your own proxy forwards it to this Mac."),
                                 installed: true)
                }
            }
            .frame(maxWidth: 460)
        }
    }

    // MARK: 3. Apps

    private var apps: some View {
        VStack(spacing: 0) {
            StepHeader(symbol: "square.grid.2x2.fill",
                       title: String(localized: "Choose What to Share"),
                       detail: String(localized: "Claude can use only the apps you tick here. You can change this later."))
                .padding(.bottom, 22)

            ScrollView {
                SharedAppsList(model: model)
            }
            .frame(maxWidth: 460)
        }
    }

    // MARK: 4. Turn on

    @ViewBuilder private var turnOn: some View {
        let state = model.remoteState
        if let error = model.remoteError {
            failure(error)
        } else if model.remoteRunning {
            StepHeader(symbol: "checkmark.circle.fill", tint: .green,
                       title: String(localized: "Remote Access Is On"),
                       detail: String(localized: "This Mac now has its own address. One step left: add it to Claude."))
        } else if let url = model.remoteApprovalURL {
            VStack(spacing: 22) {
                StepHeader(symbol: "hand.raised.fill", tint: .orange,
                           title: String(localized: "Allow Funnel in Tailscale"),
                           detail: String(localized: "Tailscale asks once whether this Mac may use Funnel. Allow it in your browser, then come back here; MacBridge continues by itself."))
                Button("Open Tailscale…") { NSWorkspace.shared.open(url) }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
            }
        } else if !model.remoteBusy, let state, state.status == .error || state.status == .stopped || !state.processAlive {
            failure(state.message ?? String(localized: "The tunnel isn't running."))
        } else {
            VStack(spacing: 18) {
                StepHeader(symbol: "globe",
                           title: String(localized: "Turning On…"),
                           detail: String(localized: "MacBridge is starting the tunnel. This usually takes a few seconds."))
                ProgressView()
                    .controlSize(.large)
                if let message = state?.message {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func failure(_ message: String) -> some View {
        VStack(spacing: 22) {
            StepHeader(symbol: "exclamationmark.triangle.fill", tint: .orange,
                       title: String(localized: "The Tunnel Didn't Start"),
                       detail: message)
            Button("Try Again") { model.turnOnRemote() }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(model.remoteBusy)
        }
    }

    // MARK: 5. Add to Claude

    private var claude: some View {
        VStack(spacing: 0) {
            StepHeader(symbol: "link.badge.plus",
                       title: String(localized: "Add MacBridge to Claude"),
                       detail: String(localized: "Do this once on claude.ai. Claude on your phone and in Claude Duet use it too."))
                .padding(.bottom, 24)

            VStack(alignment: .leading, spacing: 18) {
                NumberedStep(number: 1, text: String(localized: "In Claude, open Settings → Connectors.")) {
                    if let url = URL(string: "https://claude.ai/settings/connectors") {
                        Button("Open Claude Settings") { NSWorkspace.shared.open(url) }
                            .controlSize(.small)
                    }
                }
                NumberedStep(number: 2, text: String(localized: "Click Add custom connector and name it MacBridge.")) { EmptyView() }
                NumberedStep(number: 3, text: String(localized: "Paste this address and click Add:")) {
                    ValueBox {
                        Text(model.remoteConnectorURL ?? "—")
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        if let url = model.remoteConnectorURL { CopyButton(value: url, model: model) }
                    }
                }
                NumberedStep(number: 4, text: String(localized: "When MacBridge's sign-in page opens, type this code and click Approve:")) {
                    ValueBox {
                        AccessCodeText(code: remote.accessCode, revealed: $revealCode)
                        Spacer(minLength: 8)
                        CopyButton(value: remote.accessCode, model: model)
                    }
                }
            }
            .frame(maxWidth: 440, alignment: .leading)

            Text(remote.tunnel == .cloudflare
                 ? String(localized: "With Cloudflare the address changes when the tunnel restarts; then add it to Claude again.")
                 : String(localized: "Then ask Claude something like “What's on my calendar tomorrow?”"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 22)
        }
    }
}

// MARK: - Pieces

/// The large symbol, title and explanation at the top of each page.
private struct StepHeader: View {
    let symbol: String
    var tint: Color = .accentColor
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 48, weight: .regular))
                .foregroundStyle(tint)
                .frame(height: 58)
                .accessibilityHidden(true)
            Text(title)
                .font(.title.weight(.bold))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 440)
        }
    }
}

/// A point on the first page, as on the welcome screen.
private struct SetupPoint: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 24))
                .foregroundStyle(Color.accentColor)
                .frame(width: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The dots above each page that show how far along the guide is.
private struct PageDots: View {
    let count: Int
    let current: Int

    var body: some View {
        HStack(spacing: 7) {
            ForEach(0..<count, id: \.self) { index in
                Capsule()
                    .fill(index == current ? Color.accentColor : Color.secondary.opacity(0.3))
                    .frame(width: index == current ? 18 : 7, height: 7)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: current)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Step \(current + 1) of \(count)"))
    }
}

/// A tunnel to choose: a selectable card that also says whether the tunnel is installed and how to get it.
private struct TunnelOption: View {
    @ObservedObject var model: BridgeModel
    let tunnel: RemoteConfig.Tunnel
    let title: String
    let badge: String?
    let detail: String
    let installed: Bool

    private var selected: Bool { model.remote.tunnel == tunnel }

    var body: some View {
        Button {
            model.setRemoteTunnel(tunnel)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(title).font(.headline)
                        if let badge {
                            Text(badge)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                        }
                    }
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if tunnel != .custom { install.padding(.top, 4) }
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1.5)
        )
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var install: some View {
        if installed {
            Label(tunnel == .tailscale ? String(localized: "Installed. Make sure you're signed in to Tailscale.")
                                       : String(localized: "Installed"),
                  systemImage: "checkmark.circle.fill")
                .font(.callout)
                .foregroundStyle(.green)
        } else if tunnel == .tailscale {
            HStack(spacing: 8) {
                Label(String(localized: "Not installed"), systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.orange)
                if let url = Tunnel.installHelpURL(tunnel) {
                    Link(String(localized: "Download Tailscale"), destination: url)
                }
            }
            .font(.callout)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Label(String(localized: "Not installed. In Terminal:"), systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.orange)
                ValueBox {
                    Text(verbatim: "brew install cloudflared")
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                    Spacer(minLength: 8)
                    CopyButton(value: "brew install cloudflared", model: model)
                }
            }
            .font(.callout)
        }
    }
}

/// A numbered instruction with optional content under it, like the steps in Apple's setup guides.
private struct NumberedStep<Extra: View>: View {
    let number: Int
    let text: String
    @ViewBuilder let extra: Extra

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(String(number))
                .font(.callout.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.accentColor))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(text)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                extra
            }
        }
    }
}

/// A value to copy, in a quiet rounded box.
private struct ValueBox<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 8) { content }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )
    }
}
