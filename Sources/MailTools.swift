import Foundation

/// Apple Mail. Reading: Mail's own index ("Envelope Index", SQLite) for lists and search, and the .emlx files
/// for message bodies (both need Full Disk Access; Mail does not have to be running). Writing: Mail's AppleScript
/// (save a draft, or send), which needs Automation → Mail.
enum MailTools {
    static var mailRoot: String {
        let base = NSString(string: "~/Library/Mail").expandingTildeInPath
        let versions = ((try? FileManager.default.contentsOfDirectory(atPath: base)) ?? [])
            .filter { $0.hasPrefix("V") && Int($0.dropFirst()) != nil }
            .sorted { Int($0.dropFirst())! > Int($1.dropFirst())! }
        return base + "/" + (versions.first ?? "V10")
    }
    static func db() throws -> SQLiteDB { try SnapshotStore.shared.open(mailRoot + "/MailData/Envelope Index", what: "Mail") }

    static let tools: [Tool] = [
        Tool("mail_list_accounts",
             "List Mail accounts and their mailboxes (with message and unread counts).") { _ in
            let accounts = try accountsInfo()
            let boxes = try mailboxes()
            return accounts.map { acc -> JSON in
                var j: JSON = ["id": acc.key, "name": acc.value.name]
                if let e = acc.value.email { j["email"] = e }
                j["mailboxes"] = boxes.values.filter { $0.account == acc.key }.sorted { $0.path < $1.path }.map {
                    ["id": $0.id, "name": $0.path, "messages": $0.total, "unread": $0.unread] as JSON
                }
                return j
            }.sorted { ($0["name"] as? String ?? "") < ($1["name"] as? String ?? "") }
        },

        Tool("mail_list_messages",
             "List e-mails, newest first. By default the inboxes of all accounts.",
             properties: [
                "account": str("Account name, e-mail address or id."),
                "mailbox": str("Mailbox name or id, e.g. INBOX, Sent, Gönderilmiş, Archive. \"all\" means every mailbox. Default: inbox."),
                "start": str("Received on or after this date. " + dateHint),
                "end": str("Received on or before this date."),
                "unread_only": bool("Only unread."),
                "flagged_only": bool("Only flagged."),
                "limit": int("Most messages (default 30)."),
             ]) { a in
            let (sql, params) = try filterSQL(a)
            let limit = a.int("limit") ?? 30
            let rows = try db().query(selectSQL + sql + " ORDER BY m.date_received DESC LIMIT \(limit + 1)", params)
            return ["truncated": rows.count > limit, "messages": try rows.prefix(limit).map { try summaryJSON($0) }] as JSON
        },

        Tool("mail_search",
             "Search e-mails by subject, sender, recipients and the preview text Mail keeps for each message. With deep: true it also reads full bodies (slower; at most the 3000 newest messages in the filter).",
             properties: [
                "query": str("Text to look for (case-insensitive)."),
                "in": str("subject, from, to, body or all (default all).", enum: ["subject", "from", "to", "body", "all"]),
                "account": str("Account name, e-mail or id."),
                "mailbox": str("Mailbox name or id. Default: all mailboxes."),
                "start": str("Received on or after this date. " + dateHint),
                "end": str("Received on or before this date."),
                "deep": bool("Also search full message bodies."),
                "limit": int("Most results (default 30)."),
             ], required: ["query"]) { a in
            let q = try a.requireString("query")
            var f = a
            if f.string("mailbox") == nil { f["mailbox"] = "all" }
            var (sql, params) = try filterSQL(f)
            let field = a.string("in") ?? "all"
            let like = "%" + q.replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_") + "%"
            var ors: [String] = []
            if field == "subject" || field == "all" { ors.append("s.subject LIKE ? ESCAPE '\\'") }
            if field == "from" || field == "all" { ors += ["a.address LIKE ? ESCAPE '\\'", "a.comment LIKE ? ESCAPE '\\'"] }
            if field == "to" || field == "all" { ors.append("m.ROWID IN (SELECT r.message FROM recipients r JOIN addresses ra ON ra.ROWID = r.address WHERE ra.address LIKE ? ESCAPE '\\' OR ra.comment LIKE ? ESCAPE '\\')") }
            if field == "body" || field == "all" { ors.append("su.summary LIKE ? ESCAPE '\\'") }
            let limit = a.int("limit") ?? 30
            let db = try db()
            let quick = try db.query(selectSQL + sql + " AND (" + ors.joined(separator: " OR ") + ") ORDER BY m.date_received DESC LIMIT \(limit + 1)",
                                     params + Array(repeating: like, count: ors.joined().components(separatedBy: "?").count - 1))
            var results = try quick.prefix(limit).map { try summaryJSON($0) }
            var scanned = 0
            if a.bool("deep") == true && results.count < limit && (field == "body" || field == "all") {
                let have = Set(results.compactMap { $0["id"] as? Int })
                sql += " ORDER BY m.date_received DESC LIMIT 3000"
                for r in try db.query(selectSQL + sql, params) {
                    guard results.count < limit else { break }
                    guard let id = r["id"] as? Int, !have.contains(id) else { continue }
                    scanned += 1
                    guard let body = try? loadBody(id: id, row: r), body.text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil else { continue }
                    results.append(try summaryJSON(r))
                }
            }
            var out: JSON = ["query": q, "count": results.count, "messages": results]
            if a.bool("deep") == true { out["bodies_scanned"] = scanned }
            return out
        },

        Tool("mail_read",
             "Read one e-mail: headers, text body (HTML is turned into text) and attachment names.",
             properties: [
                "id": int("Message id (from mail_list_messages or mail_search)."),
                "max_chars": int("Cut the body after this many characters (default 20000)."),
             ], required: ["id"]) { a in
            guard let id = a.int("id") else { throw BridgeError("Missing required argument \"id\".") }
            let db = try db()
            guard let r = try db.query(selectSQL + " WHERE m.ROWID = ?", [id]).first else {
                throw BridgeError("No e-mail with id \(id). Get ids from mail_list_messages or mail_search.")
            }
            var j = try summaryJSON(r)
            j.removeValue(forKey: "preview")
            let recips = try db.query("SELECT r.type, ra.address, ra.comment FROM recipients r JOIN addresses ra ON ra.ROWID = r.address WHERE r.message = ? ORDER BY r.type, r.position", [id])
            for (t, key) in [(0, "to"), (1, "cc"), (2, "bcc")] {
                let list = recips.filter { ($0["type"] as? Int) == t }.map { person($0["address"] as? String, $0["comment"] as? String) }
                if !list.isEmpty { j[key] = list }
            }
            let max = a.int("max_chars") ?? 20000
            if let body = try loadBody(id: id, row: r) {
                j["text"] = body.text.count > max ? String(body.text.prefix(max)) + "\n…[cut at \(max) characters]" : body.text
                if !body.attachments.isEmpty { j["attachments"] = body.attachments }
                if body.partial { j["note"] = "Some parts (usually attachments) are not downloaded on this Mac." }
            } else {
                j["text"] = r["summary"] as? String ?? ""
                j["note"] = "The full message is not downloaded on this Mac; this is Mail's preview text. Open the message in Mail once to download it."
            }
            return j
        },

        Tool("mail_create_draft",
             "Save a new e-mail in Drafts (not sent). Returns when Mail has saved it.",
             writes: true,
             properties: composeSchema, required: ["to", "subject", "body"]) { a in
            try compose(a, send: false)
        },

        Tool("mail_send",
             "Send an e-mail with Mail. Sends immediately.",
             writes: true,
             properties: composeSchema, required: ["to", "subject", "body"]) { a in
            try compose(a, send: true)
        },
    ]

    // MARK: - Accounts & mailboxes

    struct Account { let name: String; let email: String? }
    struct Mailbox { let id: Int; let account: String; let path: String; let total: Int; let unread: Int }

    nonisolated(unsafe) private static var accountCache: [String: Account]?

    /// Account names from the system account store (the same ids Mail uses in its mailbox URLs).
    static func accountsInfo() throws -> [String: Account] {
        if let accountCache { return accountCache }
        var out: [String: Account] = [:]
        let ids = Set(try mailboxes().values.map(\.account))
        let accDB = try? SnapshotStore.shared.open(NSString(string: "~/Library/Accounts/Accounts4.sqlite").expandingTildeInPath, what: "Accounts")
        for id in ids {
            let r = try? accDB?.query("""
                SELECT a.ZACCOUNTDESCRIPTION AS d, a.ZUSERNAME AS u, p.ZACCOUNTDESCRIPTION AS pd, p.ZUSERNAME AS pu
                FROM ZACCOUNT a LEFT JOIN ZACCOUNT p ON p.Z_PK = a.ZPARENTACCOUNT WHERE a.ZIDENTIFIER = ?
                """, [id]).first
            let email = [r?["u"], r?["pu"]].compactMap { $0 as? String }.first { $0.contains("@") }
            let name = [r?["d"], r?["pd"]].compactMap { $0 as? String }.first { !$0.isEmpty } ?? email ?? id
            out[id] = Account(name: name == email || email == nil ? name : "\(name) (\(email!))", email: email)
        }
        accountCache = out
        return out
    }

    static func mailboxes() throws -> [Int: Mailbox] {
        var out: [Int: Mailbox] = [:]
        for r in try db().query("SELECT ROWID, url, total_count, unread_count FROM mailboxes") {
            guard let id = r["ROWID"] as? Int, let url = r["url"] as? String, let u = URL(string: url), let host = u.host else { continue }
            let path = (u.path.removingPercentEncoding ?? u.path).precomposedStringWithCanonicalMapping.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            out[id] = Mailbox(id: id, account: host, path: path, total: r["total_count"] as? Int ?? 0, unread: r["unread_count"] as? Int ?? 0)
        }
        return out
    }

    static func isInbox(_ path: String) -> Bool {
        ["inbox", "gelen kutusu"].contains(path.lowercased())
    }

    static func resolveAccounts(_ ref: String?) throws -> [String]? {
        guard let ref else { return nil }
        let accs = try accountsInfo()
        let hits = accs.filter { $0.key == ref || $0.value.email?.lowercased() == ref.lowercased() || $0.value.name.range(of: ref, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        guard !hits.isEmpty else { throw BridgeError("No Mail account matches \"\(ref)\". Accounts: \(accs.values.map(\.name).sorted().joined(separator: ", "))") }
        return Array(hits.keys)
    }

    // MARK: - Queries

    static let selectSQL = """
        SELECT m.ROWID AS id, m.subject_prefix, s.subject, a.address, a.comment, m.date_received, m.date_sent,
               m.read, m.flagged, m.mailbox, m.conversation_id, su.summary,
               (SELECT COUNT(*) FROM attachments t WHERE t.message = m.ROWID) AS n_attach,
               (SELECT group_concat(l.mailbox_id) FROM labels l WHERE l.message_id = m.ROWID) AS label_ids
        FROM messages m
        LEFT JOIN subjects s ON s.ROWID = m.subject
        LEFT JOIN addresses a ON a.ROWID = m.sender
        LEFT JOIN summaries su ON su.ROWID = m.summary
        """

    static func filterSQL(_ a: JSON) throws -> (String, [Any]) {
        var sql = " WHERE m.deleted = 0"
        var params: [Any] = []
        let boxes = try mailboxes()
        var chosen = Array(boxes.values)
        if let accs = try resolveAccounts(a.string("account")) { chosen = chosen.filter { accs.contains($0.account) } }
        let mb = a.string("mailbox") ?? "inbox"
        if mb.lowercased() != "all" {
            if let id = Int(mb), boxes[id] != nil { chosen = chosen.filter { $0.id == id } }
            else if mb.lowercased() == "inbox" || mb.lowercased() == "gelen kutusu" { chosen = chosen.filter { isInbox($0.path) } }
            else {
                let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
                let exact = chosen.filter { $0.path.compare(mb, options: opts) == .orderedSame || ($0.path as NSString).lastPathComponent.compare(mb, options: opts) == .orderedSame }
                chosen = exact.isEmpty ? chosen.filter { $0.path.range(of: mb, options: opts) != nil } : exact
            }
            guard !chosen.isEmpty else {
                throw BridgeError("No mailbox matches \"\(mb)\". Mailboxes: \(Set(boxes.values.map(\.path)).sorted().joined(separator: ", "))")
            }
            let ids = chosen.map { String($0.id) }.joined(separator: ",")
            // Gmail keeps each message once (in All Mail) and shows it in other mailboxes through labels.
            sql += " AND (m.mailbox IN (\(ids)) OR m.ROWID IN (SELECT message_id FROM labels WHERE mailbox_id IN (\(ids))))"
        } else if a.string("account") != nil {
            sql += " AND m.mailbox IN (\(chosen.map { String($0.id) }.joined(separator: ",")))"
        }
        if let s = a.string("start") { sql += " AND m.date_received >= ?"; params.append(Int(try Dates.start(s).timeIntervalSince1970)) }
        if let s = a.string("end") { sql += " AND m.date_received <= ?"; params.append(Int(try Dates.end(s).timeIntervalSince1970)) }
        if a.bool("unread_only") == true { sql += " AND m.read = 0" }
        if a.bool("flagged_only") == true { sql += " AND m.flagged = 1" }
        return (sql, params)
    }

    static func person(_ address: String?, _ name: String?) -> JSON {
        var j: JSON = ["address": address ?? ""]
        if let n = name, !n.isEmpty { j["name"] = n }
        else if let a = address, let n = ContactNames.name(for: a) { j["name"] = n }
        return j
    }

    static func summaryJSON(_ r: JSON) throws -> JSON {
        let boxes = try mailboxes()
        let accs = try accountsInfo()
        let box = (r["mailbox"] as? Int).flatMap { boxes[$0] }
        var j: JSON = [
            "id": r["id"] ?? NSNull(),
            "subject": ((r["subject_prefix"] as? String) ?? "") + ((r["subject"] as? String) ?? ""),
            "from": person(r["address"] as? String, r["comment"] as? String),
            "date": Dates.iso((r["date_received"] as? Int).map { Date(timeIntervalSince1970: Double($0)) }),
            "read": (r["read"] as? Int ?? 0) != 0,
        ]
        if (r["flagged"] as? Int ?? 0) != 0 { j["flagged"] = true }
        if let box {
            // Gmail: show the labels (INBOX, Sent…) rather than the physical "All Mail" folder.
            let labels = ((r["label_ids"] as? String) ?? "").split(separator: ",").compactMap { Int($0) }.compactMap { boxes[$0]?.path }
            let hidden: Set<String> = ["[gmail]/all mail", "[gmail]/tüm postalar", "[gmail]/important", "[gmail]/önemli"]
            let shown = labels.filter { !hidden.contains($0.lowercased()) }
            j["mailbox"] = shown.first ?? box.path
            if shown.count > 1 { j["labels"] = shown }
            j["account"] = accs[box.account]?.name ?? box.account
        }
        if let n = r["n_attach"] as? Int, n > 0 { j["attachments"] = n }
        if let s = r["summary"] as? String, !s.isEmpty {
            let flat = s.replacingOccurrences(of: "\n", with: " ")
            j["preview"] = flat.count > 200 ? String(flat.prefix(200)) + "…" : flat
        }
        return j
    }

    // MARK: - Message bodies (.emlx)

    /// Mail stores message N as …/<mailbox>.mbox/<uuid>/Data/<digits of N/1000, reversed>/Messages/N.emlx
    static func emlxPath(id: Int, row: JSON) -> String? {
        let fm = FileManager.default
        let names = ["\(id).emlx", "\(id).partial.emlx"]
        guard let boxID = row["mailbox"] as? Int, let box = try? mailboxes()[boxID] else { return nil }
        var dir = mailRoot + "/" + box.account
        for part in box.path.split(separator: "/") { dir += "/\(part).mbox" }
        var sub = ""
        var n = id / 1000
        while n > 0 { sub += "/\(n % 10)"; n /= 10 }
        for store in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where store.count == 36 {
            for name in names {
                let p = "\(dir)/\(store)/Data\(sub)/Messages/\(name)"
                if fm.fileExists(atPath: p) { return p }
            }
        }
        // Fallback: look through the account folder.
        let en = fm.enumerator(atPath: mailRoot + "/" + box.account)
        while let f = en?.nextObject() as? String {
            if names.contains((f as NSString).lastPathComponent) { return mailRoot + "/" + box.account + "/" + f }
        }
        return nil
    }

    static func loadBody(id: Int, row: JSON) throws -> MIME.Body? {
        guard let path = emlxPath(id: id, row: row) else { return nil }
        guard let data = FileManager.default.contents(atPath: path) else {
            throw BridgeError("Could not read the message file. \(PermissionHint.fullDisk)")
        }
        // emlx = "<byte count>\n" + RFC 822 message + XML plist
        guard let nl = data.firstIndex(of: 0x0A), let len = Int(String(decoding: data[..<nl], as: UTF8.self).trimmingCharacters(in: .whitespaces)) else { return nil }
        let start = data.index(after: nl)
        let raw = data[start..<min(data.endIndex, start + len)]
        var body = MIME.parse(Data(raw))
        body.partial = path.hasSuffix(".partial.emlx")
        return body
    }

    // MARK: - Writing

    static let composeSchema: JSON = [
        "to": strArray("Recipients (e-mail addresses)."),
        "cc": strArray("Cc."),
        "bcc": strArray("Bcc."),
        "subject": str("Subject."),
        "body": str("Plain-text body."),
        "from": str("Sender address (one of your Mail accounts). Default: Mail's default."),
    ]

    static func compose(_ a: JSON, send: Bool) throws -> Any {
        let to = a.stringArray("to") ?? []
        guard !to.isEmpty else { throw BridgeError("Give at least one recipient in \"to\".") }
        for addr in to + (a.stringArray("cc") ?? []) + (a.stringArray("bcc") ?? []) where !addr.contains("@") {
            throw BridgeError("\"\(addr)\" is not an e-mail address.")
        }
        let esc = { (s: String) in s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
        var lines = [
            "tell application \"Mail\"",
            "set m to make new outgoing message with properties {subject:\"\(esc(try a.requireString("subject")))\", content:\"\(esc(try a.requireString("body")))\", visible:false}",
        ]
        if let from = a.string("from") { lines.append("set sender of m to \"\(esc(from))\"") }
        lines.append("tell m")
        for (key, cls) in [("to", "to recipient"), ("cc", "cc recipient"), ("bcc", "bcc recipient")] {
            for addr in a.stringArray(key) ?? [] {
                lines.append("make new \(cls) at end of \(cls)s with properties {address:\"\(esc(addr))\"}")
            }
        }
        lines.append("end tell")
        lines.append(send ? "send m" : "save m")
        if !send { lines.append("close m saving yes") }
        lines.append("end tell")
        _ = try OSA.appleScript(lines.joined(separator: "\n"), app: "Mail")
        return [send ? "sent" : "draft_saved": [
            "to": to, "cc": a.stringArray("cc") ?? [], "subject": a.string("subject") ?? "", "at": Dates.iso(Date()),
        ] as JSON] as JSON
    }
}

/// A small MIME reader: enough to get the text and the attachment names out of an e-mail.
enum MIME {
    struct Body { var text: String; var attachments: [String]; var partial = false }

    static func parse(_ raw: Data) -> Body {
        var plain: [String] = [], html: [String] = [], attachments: [String] = []
        walk(raw, &plain, &html, &attachments, depth: 0)
        // Mail wraps text sent by scripts in a "URL share" quote block: its plain-text part then starts with "> ",
        // while the HTML part shows it as normal text. Prefer the HTML for those.
        let scripted = html.contains { $0.contains("Apple-Mail-URLShareWrapperClass") }
        let usePlain = !plain.isEmpty && !scripted && plain.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let text = usePlain ? plain.joined(separator: "\n\n") : html.map(htmlToText).joined(separator: "\n\n")
        return Body(text: text.trimmingCharacters(in: .whitespacesAndNewlines), attachments: attachments)
    }

    private static func walk(_ data: Data, _ plain: inout [String], _ html: inout [String], _ atts: inout [String], depth: Int) {
        guard depth < 12 else { return }
        let (headers, body) = split(data)
        let ctype = headers["content-type"] ?? "text/plain"
        let mime = ctype.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? "text/plain"
        let disposition = headers["content-disposition"]?.lowercased() ?? ""
        let filename = param(headers["content-disposition"], "filename") ?? param(ctype, "name")

        if mime.hasPrefix("multipart/"), let boundary = param(ctype, "boundary") {
            for part in parts(body, boundary: boundary) { walk(part, &plain, &html, &atts, depth: depth + 1) }
            return
        }
        if mime == "message/rfc822" { walk(body, &plain, &html, &atts, depth: depth + 1); return }
        if disposition.hasPrefix("attachment") || (filename != nil && !mime.hasPrefix("text/")) {
            atts.append(decodeWords(filename ?? "(unnamed \(mime))"))
            return
        }
        guard mime == "text/plain" || mime == "text/html" else {
            if let filename { atts.append(decodeWords(filename)) }
            return
        }
        let decoded = transferDecode(body, headers["content-transfer-encoding"]?.lowercased().trimmingCharacters(in: .whitespaces))
        let text = string(decoded, charset: param(ctype, "charset"))
        if mime == "text/plain" { plain.append(text) } else { html.append(text) }
    }

    static func split(_ data: Data) -> ([String: String], Data) {
        let bytes = [UInt8](data)
        var end = bytes.count, bodyStart = bytes.count
        var i = 0
        while i < bytes.count - 1 {
            if bytes[i] == 0x0A && bytes[i + 1] == 0x0A { end = i; bodyStart = i + 2; break }
            if i < bytes.count - 3 && bytes[i] == 0x0D && bytes[i + 1] == 0x0A && bytes[i + 2] == 0x0D && bytes[i + 3] == 0x0A { end = i; bodyStart = i + 4; break }
            i += 1
        }
        let headerText = String(decoding: bytes[0..<end], as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        var headers: [String: String] = [:]
        var current: (String, String)?
        for line in headerText.components(separatedBy: "\n") {
            if line.first == " " || line.first == "\t", let c = current { current = (c.0, c.1 + " " + line.trimmingCharacters(in: .whitespaces)); continue }
            if let c = current, headers[c.0] == nil { headers[c.0] = c.1 }
            if let colon = line.firstIndex(of: ":") {
                current = (line[..<colon].lowercased(), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
            }
        }
        if let c = current, headers[c.0] == nil { headers[c.0] = c.1 }
        return (headers, bodyStart < bytes.count ? Data(bytes[bodyStart...]) : Data())
    }

    static func param(_ header: String?, _ name: String) -> String? {
        guard let header else { return nil }
        for piece in header.split(separator: ";").dropFirst() {
            let kv = piece.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard kv.count == 2 else { continue }
            let key = kv[0].lowercased()
            if key == name || key == name + "*" || key == name + "*0" || key == name + "*0*" {
                var v = kv[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                if key.hasSuffix("*"), let q = v.range(of: "''") { v = String(v[q.upperBound...]).removingPercentEncoding ?? v } // RFC 2231
                return v
            }
        }
        return nil
    }

    /// Splits a multipart body on its boundary, working on bytes (parts may be in any charset).
    static func parts(_ body: Data, boundary: String) -> [Data] {
        let marker = Data(("--" + boundary).utf8)
        var out: [Data] = []
        var searchFrom = body.startIndex
        var partStart: Data.Index?
        while let r = body.range(of: marker, options: [], in: searchFrom..<body.endIndex) {
            if let ps = partStart {
                var pe = r.lowerBound
                if pe > ps && body[pe - 1] == 0x0A { pe -= 1 }
                if pe > ps && body[pe - 1] == 0x0D { pe -= 1 }
                out.append(Data(body[ps..<pe]))
            }
            var next = r.upperBound
            if next + 1 < body.endIndex && body[next] == 0x2D && body[next + 1] == 0x2D { break } // closing --boundary--
            while next < body.endIndex && (body[next] == 0x20 || body[next] == 0x09) { next += 1 }
            if next < body.endIndex && body[next] == 0x0D { next += 1 }
            if next < body.endIndex && body[next] == 0x0A { next += 1 }
            partStart = next
            searchFrom = next
        }
        return out
    }

    static func transferDecode(_ data: Data, _ enc: String?) -> Data {
        switch enc {
        case "base64":
            let clean = String(decoding: data, as: UTF8.self).components(separatedBy: .whitespacesAndNewlines).joined()
            return Data(base64Encoded: clean, options: .ignoreUnknownCharacters) ?? data
        case "quoted-printable":
            return quotedPrintable([UInt8](data), underscoreIsSpace: false)
        default:
            return data
        }
    }

    static func quotedPrintable(_ b: [UInt8], underscoreIsSpace: Bool) -> Data {
        var out = [UInt8](); out.reserveCapacity(b.count)
        var i = 0
        func hex(_ c: UInt8) -> UInt8? {
            switch c { case 48...57: return c - 48; case 65...70: return c - 55; case 97...102: return c - 87; default: return nil }
        }
        while i < b.count {
            let c = b[i]
            if c == 61 /* = */ {
                if i + 1 < b.count && b[i + 1] == 10 { i += 2; continue }
                if i + 2 < b.count && b[i + 1] == 13 && b[i + 2] == 10 { i += 3; continue }
                if i + 2 < b.count, let h = hex(b[i + 1]), let l = hex(b[i + 2]) { out.append(h << 4 | l); i += 3; continue }
            }
            out.append(underscoreIsSpace && c == 95 ? 32 : c)
            i += 1
        }
        return Data(out)
    }

    static func encoding(_ charset: String?) -> String.Encoding {
        guard let cs = charset?.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")), !cs.isEmpty else { return .utf8 }
        let cf = CFStringConvertIANACharSetNameToEncoding(cs as CFString)
        guard cf != kCFStringEncodingInvalidId else { return .utf8 }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
    }

    static func string(_ data: Data, charset: String?) -> String {
        String(data: data, encoding: encoding(charset)) ?? String(data: data, encoding: .windowsCP1254) ?? String(decoding: data, as: UTF8.self)
    }

    /// RFC 2047 encoded words: =?charset?B|Q?text?=
    static func decodeWords(_ s: String) -> String {
        guard s.contains("=?") else { return s }
        let re = try! NSRegularExpression(pattern: "=\\?([^?]+)\\?([bBqQ])\\?([^?]*)\\?=")
        var out = s
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
            guard let r = Range(m.range, in: s), let cs = Range(m.range(at: 1), in: s), let e = Range(m.range(at: 2), in: s), let t = Range(m.range(at: 3), in: s) else { continue }
            let text = String(s[t])
            let data = s[e].lowercased() == "b" ? (Data(base64Encoded: text, options: .ignoreUnknownCharacters) ?? Data()) : quotedPrintable([UInt8](text.utf8), underscoreIsSpace: true)
            out.replaceSubrange(Range(m.range, in: out) ?? r, with: string(data, charset: String(s[cs])))
        }
        return out.replacingOccurrences(of: "?= =?", with: "")
    }

    static func htmlToText(_ html: String) -> String {
        var s = html
        for pat in ["(?is)<(script|style|head)[^>]*>.*?</\\1>", "(?is)<!--.*?-->"] {
            s = s.replacingOccurrences(of: pat, with: "", options: .regularExpression)
        }
        s = s.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)</(p|div|tr|li|h[1-6]|table|blockquote)>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)<li[^>]*>", with: "• ", options: .regularExpression)
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&zwnj;": "", "&shy;": ""]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        let numeric = try! NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);")
        for m in numeric.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
            guard let r = Range(m.range, in: s), let hx = Range(m.range(at: 1), in: s), let num = Range(m.range(at: 2), in: s),
                  let code = UInt32(s[num], radix: s[hx].isEmpty ? 10 : 16), let u = Unicode.Scalar(code) else { continue }
            s.replaceSubrange(r, with: String(Character(u)))
        }
        s = s.replacingOccurrences(of: "[ \\t\\u00A0]+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n[ \\t]+", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
