import Foundation
import Darwin

// MARK: - Become our own "responsible process"
//
// macOS asks for privacy permissions (Calendars, Reminders, Automation, Full Disk Access) on behalf of the
// "responsible" app: normally the app that started us (Claude, Terminal…). We re-launch ourselves with
// responsibility disclaimed so that permissions belong to MacBridge.app itself, and work the same whether
// Claude Desktop, Claude Code or a terminal started it.

private typealias SetDisclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32

private func relaunchDisclaimedIfNeeded() {
    let env = ProcessInfo.processInfo.environment
    if env["MAC_BRIDGE_DISCLAIMED"] == "1" || env["MAC_BRIDGE_NO_DISCLAIM"] == "1" { return }
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim") else { return } // RTLD_DEFAULT
    let setDisclaim = unsafeBitCast(sym, to: SetDisclaim.self)
    guard let exe = Bundle.main.executablePath else { return }

    var attr: posix_spawnattr_t? = nil
    posix_spawnattr_init(&attr)
    defer { posix_spawnattr_destroy(&attr) }
    guard setDisclaim(&attr, 1) == 0 else { return }

    var newEnv = env
    newEnv["MAC_BRIDGE_DISCLAIMED"] = "1"
    let envStrings = newEnv.map { "\($0.key)=\($0.value)" }
    let argStrings = CommandLine.arguments

    func cStrings(_ a: [String]) -> [UnsafeMutablePointer<CChar>?] { a.map { strdup($0) } + [nil] }
    var cArgs = cStrings(argStrings)
    var cEnv = cStrings(envStrings)
    defer { cArgs.forEach { free($0) }; cEnv.forEach { free($0) } }

    var pid: pid_t = 0
    guard posix_spawn(&pid, exe, nil, &attr, &cArgs, &cEnv) == 0 else { return } // fall back to running in place

    // Pass termination signals on to the child.
    for sig in [SIGTERM, SIGINT, SIGHUP] {
        signal(sig, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: sig, queue: .global())
        src.setEventHandler { kill(pid, sig) }
        src.resume()
        _keepAlive.append(src)
    }
    var status: Int32 = 0
    while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
    let exited = (status & 0x7f) == 0
    exit(exited ? (status >> 8) & 0xff : 1)
}
nonisolated(unsafe) private var _keepAlive: [Any] = []

// MARK: - Window or server?

/// Claude starts the server with stdin connected to a pipe; Finder (and `open`) start the app with stdin on
/// /dev/null, and a terminal on a tty. Those open the window.
private func stdinIsPipe() -> Bool {
    var st = stat()
    guard fstat(0, &st) == 0 else { return false }
    let type = st.st_mode & S_IFMT
    return type == S_IFIFO || type == S_IFSOCK
}

let args = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-psn_") }
// AppKit-style launch options (e.g. -NSRequiresAquaSystemAppearance YES) also mean the window.
if args.first == "app" || ((args.isEmpty || args.first!.hasPrefix("-")) && !stdinIsPipe()) {
    MacBridgeApp.main()
    exit(0)
}

relaunchDisclaimedIfNeeded()

// MARK: - Command line

func usage() -> Never {
    print("""
    mac-bridge — local MCP server for Apple apps (Notes, Reminders, Calendar, Journal, Contacts, Messages, Mail, Phone, Shortcuts).

      mac-bridge app                 open the MacBridge window (also: open MacBridge.app)
      mac-bridge serve               run the MCP server on stdin/stdout (what Claude starts;
                                     also the default when stdin is a pipe)
      mac-bridge remote              run the remote MCP server (HTTP + tunnel) while Remote Access
                                     is on; the MacBridge window starts it in the background
      mac-bridge tools               list the tools (respects MAC_BRIDGE_READONLY=1)
      mac-bridge call <tool> [json]  run one tool, e.g.  mac-bridge call calendar_list_calendars
      mac-bridge setup               ask macOS for permissions and show what is missing
    """)
    exit(0)
}

switch args.first {
case nil, "serve":
    MCPServer.run()
case "remote":
    RemoteServer.run()
case "tools":
    for t in Registry.visible {
        print("\(t.writes ? "[write]" : "[read] ") \(t.name)")
    }
case "call":
    guard args.count >= 2 else { usage() }
    var input: JSON = [:]
    if args.count >= 3 {
        guard let data = args[2].data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? JSON else {
            print("Error: the arguments must be a JSON object, e.g. '{\"limit\": 5}'")
            exit(2)
        }
        input = obj
    }
    do {
        let started = Date()
        let value = try Registry.call(args[1], input)
        print(jsonText(value))
        FileHandle.standardError.write(String(format: "(%.2fs)\n", Date().timeIntervalSince(started)).data(using: .utf8)!)
    } catch {
        print("Error: \((error as? BridgeError)?.message ?? "\(error)")")
        exit(1)
    }
case "setup", "doctor":
    Setup.run()
case "sql":
    // Debug: run a query on a snapshot of any SQLite file MacBridge can read; blobs are shown as size + first bytes.
    guard args.count >= 3 else { usage() }
    do {
        let path = args[1] == "journal" ? try JournalStore.shared.locate().path : NSString(string: args[1]).expandingTildeInPath
        let db = try SnapshotStore.shared.open(path, what: "Database")
        let blobDir = ProcessInfo.processInfo.environment["MAC_BRIDGE_BLOB_DIR"]
        for (n, row) in try db.query(args[2]).enumerated() {
            if let blobDir {
                for (k, v) in row { if let d = v as? Data { try d.write(to: URL(fileURLWithPath: "\(blobDir)/\(n)-\(k).bin")) } }
            }
            print(row.map { k, v -> String in
                if let d = v as? Data { return "\(k)=<\(d.count)B \(d.prefix(48).map { String(format: "%02x", $0) }.joined())>" }
                return "\(k)=\(v)"
            }.sorted().joined(separator: " | "))
        }
    } catch { print("Error: \((error as? BridgeError)?.message ?? "\(error)")"); exit(1) }
case "mail-raw":
    // Debug: print the start of an e-mail's .emlx file.
    guard args.count >= 2, let id = Int(args[1]) else { usage() }
    do {
        guard let row = try MailTools.db().query(MailTools.selectSQL + " WHERE m.ROWID = ?", [id]).first,
              let path = MailTools.emlxPath(id: id, row: row), let data = FileManager.default.contents(atPath: path) else { print("not found"); exit(1) }
        print(path); print(String(decoding: data.prefix(4000), as: UTF8.self))
    } catch { print("Error: \(error)"); exit(1) }
case "ls":
    // Debug: list a folder MacBridge can read (Full Disk Access).
    guard args.count >= 2 else { usage() }
    let p = NSString(string: args[1]).expandingTildeInPath
    do { for f in try FileManager.default.contentsOfDirectory(atPath: p).sorted() { print(f) } } catch { print("Error: \(error.localizedDescription)"); exit(1) }
case "journal-probe":
    do { try JournalTools.probe() } catch { print("Error: \((error as? BridgeError)?.message ?? "\(error)")"); exit(1) }
case "jxa":
    // Debug: run a JXA file inside MacBridge (uses MacBridge's Automation permission).
    guard args.count >= 2, let src = try? String(contentsOfFile: args[1], encoding: .utf8) else { usage() }
    do { print(jsonText(try NotesTools.runJXA(src, [:]))) } catch { print("Error: \(error)"); exit(1) }
case "-h", "--help", "help":
    usage()
default:
    usage()
}
