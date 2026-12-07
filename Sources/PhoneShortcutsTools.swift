import Foundation

/// Phone: call history from the shared Call History database (calls on the iPhone show up here through
/// iCloud / Continuity; needs Full Disk Access). Placing a call opens a tel: / FaceTime link, which the
/// Phone or FaceTime app handles (macOS may ask to confirm).
enum PhoneTools {
    static let dbPath = NSString(string: "~/Library/Application Support/CallHistoryDB/CallHistory.storedata").expandingTildeInPath

    static let tools: [Tool] = [
        Tool("phone_call_history",
             "List calls (phone and FaceTime), newest first: who, when, direction, missed or answered, duration.",
             properties: [
                "start": str("On or after this date. " + dateHint),
                "end": str("On or before this date."),
                "type": str("all (default), missed, incoming, outgoing.", enum: ["all", "missed", "incoming", "outgoing"]),
                "contact": str("Only calls with this person (name, phone number or e-mail)."),
                "limit": int("Most calls (default 50)."),
             ]) { a in
            let db = try SnapshotStore.shared.open(dbPath, what: "Call History")
            var sql = "SELECT ZDATE, ZDURATION, ZADDRESS, ZNAME, ZORIGINATED, ZANSWERED, ZCALLTYPE, ZSERVICE_PROVIDER, ZREAD, ZLOCATION, ZJUNKCONFIDENCE FROM ZCALLRECORD WHERE 1=1"
            var params: [Any] = []
            if let s = a.string("start") { sql += " AND ZDATE >= ?"; params.append(try Dates.start(s).timeIntervalSinceReferenceDate) }
            if let s = a.string("end") { sql += " AND ZDATE <= ?"; params.append(try Dates.end(s).timeIntervalSinceReferenceDate) }
            switch a.string("type") ?? "all" {
            case "missed": sql += " AND ZORIGINATED = 0 AND ZANSWERED = 0"
            case "incoming": sql += " AND ZORIGINATED = 0"
            case "outgoing": sql += " AND ZORIGINATED = 1"
            default: break
            }
            sql += " ORDER BY ZDATE DESC"
            var rows = try db.query(sql, params)
            if let c = a.string("contact") {
                var keys: Set<String> = []
                if c.contains("@") { keys = [c.lowercased()] }
                else if let k = CT.phoneKey(c) { keys = [k] }
                else { keys = Set(ContactNames.handles(matching: c)) }
                let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
                rows = rows.filter { r in
                    let addr = r["ZADDRESS"] as? String ?? ""
                    let key = addr.contains("@") ? addr.lowercased() : (CT.phoneKey(addr) ?? addr)
                    return keys.contains(key) || ((r["ZNAME"] as? String)?.range(of: c, options: opts) != nil)
                }
            }
            let limit = a.int("limit") ?? 50
            return ["count": rows.count, "truncated": rows.count > limit, "calls": rows.prefix(limit).map(callJSON)] as JSON
        },

        Tool("phone_call",
             "Start a call: a phone call (through a paired iPhone or the Phone app) or a FaceTime audio/video call. macOS may show a confirmation before dialing.",
             writes: true,
             properties: [
                "to": str("Phone number or e-mail. A contact name works when it matches exactly one person with one number."),
                "kind": str("phone (default), facetime_audio or facetime_video.", enum: ["phone", "facetime_audio", "facetime_video"]),
             ], required: ["to"]) { a in
            var to = try a.requireString("to")
            var name: String? = nil
            if !to.contains("@") && to.filter(\.isNumber).count < 7 {
                let handles = ContactNames.handles(matching: to).filter { !$0.contains("@") }
                let people = Set(handles.compactMap { ContactNames.name(for: $0) })
                guard people.count == 1, let n = people.first else {
                    throw BridgeError(people.isEmpty ? "No contact called \"\(to)\" with a phone number." : "\"\(to)\" matches more than one person (\(people.sorted().joined(separator: ", "))). Pass the number.")
                }
                try CT.ensureAccess()
                let numbers = try CT.all().filter { CT.name($0) == n }.flatMap { $0.phoneNumbers.map { $0.value.stringValue } }
                guard numbers.count == 1 else { throw BridgeError("\(n) has \(numbers.count) numbers (\(numbers.joined(separator: ", "))). Pass the one to call.") }
                to = numbers[0]
                name = n
            }
            let target = to.contains("@") ? to : to.filter { $0.isNumber || $0 == "+" }
            let scheme = ["facetime_audio": "facetime-audio", "facetime_video": "facetime"][a.string("kind") ?? "phone"] ?? "tel"
            guard let url = URL(string: "\(scheme):\(target)") else { throw BridgeError("\"\(to)\" is not a number or address that can be called.") }
            let (code, _, err) = try runProcess("/usr/bin/open", [url.absoluteString], timeout: 20)
            guard code == 0 else { throw BridgeError("macOS could not start the call: \(err.trimmingCharacters(in: .whitespacesAndNewlines))") }
            return ["calling": ["to": target, "name": name ?? ContactNames.name(for: target) ?? NSNull(), "kind": scheme] as JSON,
                    "note": "The call was handed to \(scheme == "tel" ? "the Phone app" : "FaceTime"); confirm on screen if macOS asks."] as JSON
        },
    ]

    static func callJSON(_ r: JSON) -> JSON {
        let out = (r["ZORIGINATED"] as? Int ?? 0) != 0
        let answered = (r["ZANSWERED"] as? Int ?? 0) != 0
        let addr = r["ZADDRESS"] as? String ?? ""
        var j: JSON = [
            "date": Dates.iso((r["ZDATE"] as? Double).map { Date(timeIntervalSinceReferenceDate: $0) }),
            "direction": out ? "outgoing" : "incoming",
            "number": addr,
            "name": ContactNames.name(for: addr) ?? (r["ZNAME"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? NSNull(),
            "duration_seconds": Int((r["ZDURATION"] as? Double) ?? 0),
        ]
        j["status"] = out ? (((r["ZDURATION"] as? Double) ?? 0) > 0 ? "connected" : "not_connected") : (answered ? "answered" : "missed")
        switch r["ZCALLTYPE"] as? Int {
        case 8: j["kind"] = "facetime_video"
        case 16: j["kind"] = "facetime_audio"
        default: j["kind"] = (r["ZSERVICE_PROVIDER"] as? String)?.contains("FaceTime") == true ? "facetime" : "phone"
        }
        if let l = r["ZLOCATION"] as? String, !l.isEmpty { j["location"] = l }
        if let jc = r["ZJUNKCONFIDENCE"] as? Int, jc > 0 { j["possible_spam"] = true }
        return j
    }
}

/// Shortcuts: listing and running the user's shortcuts with the `shortcuts` command-line tool.
enum ShortcutsTools {
    static let tools: [Tool] = [
        Tool("shortcuts_list",
             "List your shortcuts (name, id, folder).",
             properties: ["folder": str("Only this folder (name).")]) { a in
            let folders = try listing(["--folders"])
            var out: [JSON] = []
            let wanted = a.string("folder")
            for f in folders where wanted == nil || f.name.compare(wanted!, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame {
                out += try listing(["--folder-name", f.id ?? f.name]).map { ["name": $0.name, "id": $0.id ?? NSNull(), "folder": f.name] as JSON }
            }
            if wanted == nil {
                let inFolders = Set(out.compactMap { $0["id"] as? String })
                out += try listing([]).filter { !inFolders.contains($0.id ?? "") }.map { ["name": $0.name, "id": $0.id ?? NSNull(), "folder": NSNull()] as JSON }
            } else if folders.allSatisfy({ $0.name.compare(wanted!, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame }) {
                throw BridgeError("No Shortcuts folder called \"\(wanted!)\". Folders: \(folders.map(\.name).joined(separator: ", "))")
            }
            return ["count": out.count, "folders": folders.map(\.name), "shortcuts": out] as JSON
        },

        Tool("shortcuts_run",
             "Run one of your shortcuts, optionally with text input, and return its output. A shortcut can do anything it is built to do, so this counts as a change.",
             writes: true,
             properties: [
                "name": str("Shortcut name or id."),
                "input": str("Text to pass as the shortcut's input."),
                "timeout_seconds": int("Give up after this many seconds (default 120)."),
             ], required: ["name"]) { a in
            let name = try a.requireString("name")
            let all = try listing([])
            guard all.contains(where: { $0.name == name || $0.id == name }) else {
                let close = all.filter { $0.name.range(of: name, options: [.caseInsensitive, .diacriticInsensitive]) != nil }.map(\.name)
                throw BridgeError("No shortcut called \"\(name)\"." + (close.isEmpty ? "" : " Did you mean: \(close.joined(separator: ", "))?"))
            }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mac-bridge-sc-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: dir) }
            var args = ["run", name, "--output-path", dir.appendingPathComponent("output").path]
            if let input = a.string("input") {
                let f = dir.appendingPathComponent("input.txt")
                try input.write(to: f, atomically: true, encoding: .utf8)
                args += ["--input-path", f.path]
            }
            let started = Date()
            let (code, stdout, stderr) = try runProcess("/usr/bin/shortcuts", args, timeout: TimeInterval(a.int("timeout_seconds") ?? 120))
            guard code == 0 else {
                throw BridgeError("The shortcut \"\(name)\" failed: \(stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "exit code \(code)" : stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            var result: JSON = ["ran": name, "seconds": (Date().timeIntervalSince(started) * 10).rounded() / 10]
            let outFile = dir.appendingPathComponent("output")
            if let data = FileManager.default.contents(atPath: outFile.path), !data.isEmpty {
                if let text = String(data: data, encoding: .utf8) {
                    result["output"] = text.count > 50000 ? String(text.prefix(50000)) + "…" : text
                } else {
                    // Not text (an image, a PDF…): keep it so it can be opened.
                    let keep = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("mac-bridge/shortcut-output", isDirectory: true)
                    try FileManager.default.createDirectory(at: keep, withIntermediateDirectories: true)
                    let dest = keep.appendingPathComponent("\(name)-\(Int(Date().timeIntervalSince1970))")
                    try FileManager.default.copyItem(at: outFile, to: dest)
                    result["output_file"] = dest.path
                    result["output_bytes"] = data.count
                }
            } else if !stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result["output"] = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                result["output"] = NSNull()
            }
            return result
        },
    ]

    struct Item { let name: String; let id: String? }

    /// Parses `shortcuts list … --show-identifiers` lines of the form "Name (UUID)".
    static func listing(_ extra: [String]) throws -> [Item] {
        let (code, out, err) = try runProcess("/usr/bin/shortcuts", ["list", "--show-identifiers"] + extra, timeout: 30)
        guard code == 0 else { throw BridgeError("Could not list shortcuts: \(err.trimmingCharacters(in: .whitespacesAndNewlines))") }
        let re = try NSRegularExpression(pattern: "^(.*) \\(([0-9A-Fa-f-]{36})\\)$")
        return out.split(separator: "\n").map(String.init).filter { !$0.isEmpty }.map { line in
            if let m = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let n = Range(m.range(at: 1), in: line), let i = Range(m.range(at: 2), in: line) {
                return Item(name: String(line[n]), id: String(line[i]))
            }
            return Item(name: line, id: nil)
        }
    }
}
