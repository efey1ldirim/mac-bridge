import SwiftUI
import AppKit

// MARK: - App

/// The MacBridge window: connect Claude, connect apps, and allow reading and writing per app.
/// Opens when MacBridge.app is opened from Finder; Claude starts the same binary as the MCP server.
struct MacBridgeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = BridgeModel()

    var body: some Scene {
        Window("MacBridge", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 540, idealWidth: 1093, minHeight: 420, idealHeight: 615)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    model.refresh()
                }
        }
        .defaultSize(width: 1093, height: 615)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .sidebar) {
                Button("Refresh Status") { model.refresh() }
                    .keyboardShortcut("r")
            }
            CommandGroup(replacing: .help) {
                Button("Welcome to MacBridge") { model.showWelcome = true }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // The bundle is a background app (LSUIElement) so the server never shows in the Dock;
        // the window is a regular app.
        NSApp.setActivationPolicy(.regular)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

// MARK: - Model

@MainActor
final class BridgeModel: ObservableObject {
    @Published private(set) var config = AccessConfig.current()
    @Published private(set) var permissions: [BridgeApp: Permissions.State] = [:]
    @Published private(set) var clients: [ClaudeClients.Client: ClaudeClients.Status] = [:]
    /// Rows with an action in progress (app or client id).
    @Published private(set) var busy: Set<String> = []
    /// The last failure per row, shown under the row's name.
    @Published private(set) var errors: [String: String] = [:]
    /// Clients just connected: they must be restarted to load MacBridge.
    @Published private(set) var needsRestart: Set<ClaudeClients.Client> = []
    /// The welcome screen: shown once, on the first launch; Help shows it again.
    @Published var showWelcome = !UserDefaults.standard.bool(forKey: BridgeModel.welcomeSeenKey)

    private static let welcomeSeenKey = "welcomeSeen"

    // Remote access (RemoteUI.swift)
    @Published var remote = RemoteConfig.current()
    /// What the background remote server last reported; nil while it is starting.
    @Published var remoteState: RemoteState? = RemoteState.read()
    @Published var remoteBusy = false
    @Published var remoteError: String?
    @Published var remoteTunnelInstalled: [RemoteConfig.Tunnel: Bool] = [:]
    var remoteTimer: Timer?

    /// Whether Claude (either client) has MacBridge; nil until both statuses are known.
    var claudeConnected: Bool? {
        guard clients.count == ClaudeClients.Client.allCases.count else { return nil }
        return clients.values.contains { $0 == .connected || $0 == .outdated }
    }

    /// Whether either Claude client is installed on this Mac.
    var claudeInstalled: Bool { clients.values.contains { $0 != .unavailable } }

    init() {
        refresh()
        startRemotePolling()
    }

    func finishWelcome() {
        UserDefaults.standard.set(true, forKey: BridgeModel.welcomeSeenKey)
        showWelcome = false
    }

    func refresh() {
        config = AccessConfig.current()
        pollRemote()
        DispatchQueue.global(qos: .userInitiated).async {
            var perms: [BridgeApp: Permissions.State] = [:]
            for app in BridgeApp.allCases { perms[app] = Permissions.state(for: app) }
            var cl: [ClaudeClients.Client: ClaudeClients.Status] = [:]
            for c in ClaudeClients.Client.allCases { cl[c] = ClaudeClients.status(c) }
            DispatchQueue.main.async {
                self.permissions = perms
                self.clients = cl
            }
        }
    }

    // Apps

    func connect(_ app: BridgeApp) {
        errors[app.id] = nil
        busy.insert(app.id)
        DispatchQueue.global(qos: .userInitiated).async {
            let state = Permissions.request(for: app)
            DispatchQueue.main.async {
                self.busy.remove(app.id)
                self.permissions[app] = state
                // Connecting allows reading; writing is a separate, explicit choice.
                self.update(app) { $0.read = true }
            }
        }
    }

    func setRead(_ app: BridgeApp, _ on: Bool) {
        update(app) { $0.read = on }
    }

    func setWrite(_ app: BridgeApp, _ on: Bool) {
        update(app) { $0.write = on }
        if on {
            DispatchQueue.global(qos: .userInitiated).async {
                Permissions.requestWrite(for: app)
                let state = Permissions.state(for: app)
                DispatchQueue.main.async { self.permissions[app] = state }
            }
        }
    }

    private func update(_ app: BridgeApp, _ change: (inout AccessConfig.Access) -> Void) {
        var next = AccessConfig.current()
        change(&next[app])
        do {
            try next.save()
            errors[app.id] = nil
        } catch {
            errors[app.id] = String(localized: "Couldn't save the setting: \(error.localizedDescription)")
        }
        config = AccessConfig.current()
    }

    func openSettings(_ need: Permissions.Need) {
        NSWorkspace.shared.open(need.settingsURL)
    }

    // Claude

    func connect(_ client: ClaudeClients.Client) {
        errors[client.id] = nil
        busy.insert(client.id)
        DispatchQueue.global(qos: .userInitiated).async {
            var failure: String?
            do { try ClaudeClients.connect(client) } catch {
                failure = (error as? BridgeError)?.message ?? error.localizedDescription
            }
            let status = ClaudeClients.status(client)
            DispatchQueue.main.async {
                self.busy.remove(client.id)
                self.clients[client] = status
                if let failure { self.errors[client.id] = failure } else { self.needsRestart.insert(client) }
            }
        }
    }
}

// MARK: - Views

/// Two Claude cards side by side (wide: logo, title and status in one line), then the apps as square cards
/// (large logo, title, a very short description, then Okuma / Yazma), laid out in a grid.
struct ContentView: View {
    @ObservedObject var model: BridgeModel
    @Environment(\.colorScheme) private var scheme

    private var claudeMissing: Bool { model.claudeConnected == false }

    /// Square cards, as many per row as the window allows (five at the default width).
    private let columns = [GridItem(.adaptive(minimum: 180, maximum: 220), spacing: 16, alignment: .top)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                CardSection(title: "Claude") {
                    if ClaudeClients.executable.contains("/AppTranslocation/") {
                        // Opened straight from a download: macOS runs a temporary copy, so connecting would break.
                        Label {
                            Text("Move MacBridge to the Applications folder, open it from there, then connect again.")
                        } icon: {
                            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    HStack(spacing: 16) {
                        ForEach(ClaudeClients.Client.allCases) { client in
                            ClientCard(model: model, client: client)
                        }
                    }
                }

                CardSection(title: String(localized: "Apps")) {
                    if claudeMissing {
                        ClaudeFirstNote(installed: model.claudeInstalled)
                    }
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                        ForEach(BridgeApp.allCases) { app in
                            AppCard(model: model, app: app)
                        }
                    }
                    // Apps do nothing until Claude can reach MacBridge, so they wait, dimmed, until it is connected.
                    .disabled(claudeMissing)
                    .opacity(claudeMissing ? 0.4 : 1)
                    .animation(.easeOut(duration: 0.25), value: claudeMissing)
                    Text("When Read is on, Claude can see the data in that app. When Write is on, it can add, edit or send. No app allows deleting, and no data leaves this Mac unless you turn on Remote Access below.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 640)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 6)
                }

                CardSection(title: String(localized: "Remote Access")) {
                    RemoteSection(model: model)
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Light: Apple's off-white canvas so the white cards lift off it. Dark: the system window background.
        .background(scheme == .dark ? Color(nsColor: .windowBackgroundColor) : Color(red: 0xF5 / 255, green: 0xF5 / 255, blue: 0xF7 / 255))
        .sheet(isPresented: $model.showWelcome, onDismiss: model.finishWelcome) {
            WelcomeView(onContinue: model.finishWelcome)
                .interactiveDismissDisabled()
        }
    }
}

/// Shown above the apps while Claude is not connected: the step to take first.
private struct ClaudeFirstNote: View {
    let installed: Bool
    var body: some View {
        Label {
            Text(installed
                 ? String(localized: "Connect Claude above before connecting apps.")
                 : String(localized: "Claude wasn't found on this Mac. Install Claude for Mac or Claude Code first."))
                .font(.body)
        } icon: {
            Image(systemName: installed ? "arrow.up.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(installed ? Color.accentColor : .orange)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct CardSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.title.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            content
        }
    }
}

/// The card surface shared by every card: a solid rounded block lifted by a soft shadow (light)
/// or a lighter tone and a faint edge (dark).
struct CardSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    // Dark Mode: a raised surface is lighter than the window behind it.
                    .fill(scheme == .dark ? Color.white.opacity(0.06) : Color(nsColor: .controlBackgroundColor))
                    .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.08), radius: 10, y: 3)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.10 : 0.05), lineWidth: 1)
            )
            .accessibilityElement(children: .contain)
    }
}

/// A square app card.
private struct Card<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) { content }
            .padding(.horizontal, 14)
            .padding(.top, 18)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .aspectRatio(1, contentMode: .fit)
            .modifier(CardSurface())
    }
}

/// An app's own icon, so each card is recognisable at a glance.
struct AppIcon: View {
    let bundleIDs: [String]
    var size: CGFloat = 64
    var body: some View {
        Image(nsImage: Self.icon(bundleIDs))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    static func icon(_ ids: [String]) -> NSImage {
        for id in ids {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                return NSWorkspace.shared.icon(forFile: url.path)
            }
        }
        return NSWorkspace.shared.icon(for: .application)
    }
}

/// Logo, title and description: the top of every card.
private struct CardHeading: View {
    let bundleIDs: [String]
    let title: String
    let tagline: String
    /// When something is wrong: a large badge sits on the logo and the problem takes the description's place,
    /// so the card keeps its size.
    var problem: Problem? = nil

    struct Problem {
        let text: String
        let tint: Color
        var help: String? = nil
    }

    var body: some View {
        VStack(spacing: 6) {
            AppIcon(bundleIDs: bundleIDs, size: 80)
                .overlay(alignment: .bottomTrailing) {
                    if let problem { WarningBadge(tint: problem.tint).offset(x: 10, y: 8) }
                }
                .padding(.bottom, 2)
            Text(title)
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
            if let problem {
                // The hue lives on the badge; the text stays in the label colour.
                Text(problem.text)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(problem.help ?? problem.text)
            } else {
                Text(tagline)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// A large exclamation mark that sits on a card's logo, ringed in the card colour so it reads against any icon.
private struct WarningBadge: View {
    @Environment(\.colorScheme) private var scheme
    let tint: Color
    var body: some View {
        Image(systemName: "exclamationmark")
            .font(.system(size: 20, weight: .heavy))
            .foregroundStyle(.white)
            .frame(width: 38, height: 38)
            .background(Circle().fill(tint))
            .overlay(Circle().strokeBorder(scheme == .dark ? Color(white: 0.17) : Color(nsColor: .controlBackgroundColor), lineWidth: 3))
            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
            .accessibilityHidden(true)
    }
}

/// A status line: a symbol carrying the colour, and text in the secondary label colour.
struct StatusLine: View {
    let symbol: String
    let tint: Color
    let text: String
    var body: some View {
        Label {
            Text(text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(tint)
        }
        .font(.callout)
        .multilineTextAlignment(.center)
    }
}

private struct Busy: View {
    var body: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text("Connecting…").foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct AppCard: View {
    @ObservedObject var model: BridgeModel
    let app: BridgeApp

    private var access: AccessConfig.Access { model.config[app] }

    var body: some View {
        Card {
            CardHeading(bundleIDs: app.bundleIDs, title: app.name, tagline: app.tagline, problem: problem)
            Spacer(minLength: 10)
            controls
                .frame(minHeight: 28)
        }
        .accessibilityValue(problem?.text ?? "")
    }

    /// A permission the app is missing (it has to be turned on in System Settings).
    private var missing: Permissions.Need? {
        if access.connected, case .needed(let need)? = model.permissions[app] { return need }
        return nil
    }

    private var problem: CardHeading.Problem? {
        if let error = model.errors[app.id] {
            return .init(text: error, tint: .red)
        }
        if let need = missing {
            return .init(text: need.label, tint: .orange, help: need.help)
        }
        return nil
    }

    @ViewBuilder private var controls: some View {
        if model.busy.contains(app.id) {
            Busy()
        } else if let need = missing {
            // Okuma / Yazma do nothing until the permission is on, so the way to fix it takes their place.
            Button("Open System Settings…") { model.openSettings(need) }
                .buttonStyle(.link)
                .help(need.help)
        } else if !access.connected {
            Button("Connect") { model.connect(app) }
                .controlSize(.large)
                .help(String(localized: "Connects \(app.name) to Claude.") + " " + app.readSummary)
        } else {
            HStack(spacing: 18) {
                Toggle("Read", isOn: Binding(get: { access.read }, set: { model.setRead(app, $0) }))
                    .help(app.readSummary)
                if let write = app.writeSummary {
                    Toggle("Write", isOn: Binding(get: { access.write }, set: { model.setWrite(app, $0) }))
                        .help(write)
                } else {
                    // Shown disabled so every card has the same controls; the tooltip says why it is off.
                    Toggle("Write", isOn: .constant(false))
                        .disabled(true)
                        .help(String(localized: "Writing to \(app.name) isn't supported: Apple doesn't offer a way to do it."))
                }
            }
            .toggleStyle(.checkbox)
        }
    }
}

/// Claude orange, as in Claude's logo.
private let claudeOrange = Color(red: 0.851, green: 0.467, blue: 0.341)

/// Claude's logo on its own: the orange mark, lifted out of the Claude app's icon on this Mac (the icon's dark
/// tile is dropped), so it can be drawn large without the tile. Nil when Claude for Mac is not installed.
@MainActor private enum ClaudeMark {
    static let image: NSImage? = make()

    private static func make() -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") else { return nil }
        let side = 1024
        var rect = CGRect(x: 0, y: 0, width: side, height: side)
        guard let icon = NSWorkspace.shared.icon(forFile: url.path).cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return nil }
        ctx.draw(icon, in: rect)
        let px = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
        var minX = side, minY = side, maxX = -1, maxY = -1
        for y in 0..<side {
            for x in 0..<side {
                let i = (y * side + x) * 4
                let a = Int(px[i + 3])
                // How orange the pixel is: the mark is warm (red well above blue), the tile is a neutral grey,
                // and an edge pixel mixes the two, so red minus blue gives its coverage.
                var k = 0.0
                if a > 0 {
                    let r = Int(px[i]) * 255 / a, b = Int(px[i + 2]) * 255 / a
                    k = min(max(Double(r - b - 10) / 110, 0), 1) * Double(a) / 255
                }
                // Keep only a white mask; the view tints it.
                let v = UInt8(k * 255)
                px[i] = v; px[i + 1] = v; px[i + 2] = v; px[i + 3] = v
                if k > 0.1 { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) }
            }
        }
        guard maxX > minX, maxY > minY, let mask = ctx.makeImage(),
              let cropped = mask.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
        else { return nil }
        return NSImage(cgImage: cropped, size: NSSize(width: cropped.width, height: cropped.height))
    }
}

/// The logo a Claude card shows at its leading edge, which hides the logo's left half.
private struct ClientLogo: View {
    let client: ClaudeClients.Client
    let size: CGFloat
    var body: some View {
        if client == .desktop, let mark = ClaudeMark.image {
            Image(nsImage: mark)
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .foregroundStyle(claudeOrange)
                .frame(width: size, height: size)
        } else if client == .desktop {
            AppIcon(bundleIDs: ["com.anthropic.claudefordesktop"], size: size)
        } else {
            // Claude Code: the prompt in Claude orange, placed so the edge cuts only the chevron
            // and the prompt still reads.
            Text(">_")
                .font(.system(size: size * 0.5, weight: .heavy, design: .monospaced))
                .tracking(-size * 0.07)
                .foregroundStyle(claudeOrange)
                .fixedSize()
                .offset(x: size * 0.2, y: -size * 0.03)
                .frame(width: size, height: size)
        }
    }
}

/// A wide Claude card: a large logo half hidden by the leading edge, the name and a one-line description,
/// and the connection status on the trailing side.
private struct ClientCard: View {
    @ObservedObject var model: BridgeModel
    let client: ClaudeClients.Client

    private var status: ClaudeClients.Status? { model.clients[client] }

    /// The logo is drawn large and cut by the card's leading edge, so only its right half shows.
    private let logoSize: CGFloat = 190

    var body: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: logoSize / 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(client.name)
                    .font(.title.weight(.semibold))
                Text(client == .desktop ? String(localized: "Connect to your desktop app") : String(localized: "Connect to Claude in Terminal"))
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .padding(.leading, 24)
            .layoutPriority(1)
            Spacer(minLength: 12)
            trailing
        }
        .padding(.trailing, 24)
        .frame(maxWidth: .infinity, minHeight: 150)
        .background(alignment: .leading) {
            ClientLogo(client: client, size: logoSize)
                .offset(x: -logoSize / 2)
            .accessibilityHidden(true)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .modifier(CardSurface())
    }

    @ViewBuilder private var trailing: some View {
        if model.busy.contains(client.id) {
            Busy()
        } else if let error = model.errors[client.id] {
            VStack(alignment: .trailing, spacing: 6) {
                StatusLine(symbol: "xmark.octagon.fill", tint: .red, text: String(localized: "Couldn't connect"))
                    .help(error)
                Button("Try Again") { model.connect(client) }
            }
        } else {
            switch status {
            case .connected?:
                VStack(alignment: .trailing, spacing: 2) {
                    StatusLine(symbol: "checkmark.circle.fill", tint: .green, text: String(localized: "Connected"))
                    if model.needsRestart.contains(client) {
                        Text(client == .desktop ? String(localized: "Restart Claude") : String(localized: "Applies to new sessions"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            case .outdated?:
                VStack(alignment: .trailing, spacing: 6) {
                    StatusLine(symbol: "exclamationmark.triangle.fill", tint: .orange, text: String(localized: "Another copy"))
                        .help("Claude is using a copy of MacBridge in another location.")
                    Button("Update") { model.connect(client) }
                        .help("Makes Claude use this copy.")
                }
            case .notConnected?:
                if client == .desktop {
                    Button("Connect") { model.connect(client) }
                        .controlSize(.large)
                        .buttonStyle(.borderedProminent)
                        .help("Adds MacBridge to Claude for Mac's settings. The previous settings file is backed up.")
                } else {
                    Button("Connect") { model.connect(client) }
                        .controlSize(.large)
                        .help("Adds MacBridge to Claude Code for all projects.")
                }
            case .unavailable?:
                StatusLine(symbol: "minus.circle", tint: .secondary, text: String(localized: "Not installed"))
            case nil:
                ProgressView().controlSize(.small)
            }
        }
    }
}
