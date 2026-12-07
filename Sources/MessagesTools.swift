import Foundation
import Contacts

/// Messages. Reading: the local chat.db (needs Full Disk Access). Sending: the Messages app's AppleScript
/// "send" command (needs Automation → Messages).
enum MessagesTools {
    static let dbPath = NSString(string: "~/Library/Messages/chat.db").expandingTildeInPath
    static func db() throws -> SQLiteDB { try SnapshotStore.shared.open(dbPath, what: "Messages") }

    static let tools: [Tool] = [
        Tool("messages_list_chats",
             "List Messages conversations, most recent first, with participants (names from Contacts), the last message and the unread count.",
             properties: [
                "limit": int("Most chats (default 30)."),
                "since": str("Only chats with a message on or after this date. " + dateHint),
                "unread_only": bool("Only chats with unread messages."),
             ]) { a in
            let db = try db()
            var sql = """
                SELECT c.ROWID AS cid, c.guid, c.chat_identifier, c.display_name, c.service_name, c.style, MAX(m.date) AS last
                FROM chat c JOIN chat_message_join j ON j.chat_id = c.ROWID JOIN message m ON m.ROWID = j.message_id
                """
            var params: [Any] = []
            if let s = a.string("since") { sql += " WHERE m.date >= ?"; params.append(appleTime(try Dates.start(s))) }
            sql += " GROUP BY c.ROWID ORDER BY last DESC"
            var chats = try db.query(sql, params)
            let unread = Dictionary(uniqueKeysWithValues: try db.query("""
                SELECT j.chat_id AS cid, COUNT(*) AS n FROM message m JOIN chat_message_join j ON j.message_id = m.ROWID
                WHERE m.is_from_me = 0 AND m.is_read = 0 AND m.item_type = 0 AND m.associated_message_type = 0 AND m.is_system_message = 0
                GROUP BY j.chat_id
                """).compactMap { r -> (Int, Int)? in
                    guard let c = r["cid"] as? Int, let n = r["n"] as? Int else { return nil }
                    return (c, n)
                })
            if a.bool("unread_only") == true { chats = chats.filter { (unread[$0["cid"] as? Int ?? -1] ?? 0) > 0 } }
            let limit = a.int("limit") ?? 30
            let out = try chats.prefix(limit).map { c -> JSON in
                let cid = c["cid"] as? Int ?? 0
                var j = try chatInfo(db, c)
                j["unread"] = unread[cid] ?? 0
                if let last = try db.query(messageSQL + " WHERE j.chat_id = ? AND m.associated_message_type = 0 AND m.item_type = 0 ORDER BY m.date DESC LIMIT 1", [cid]).first {
                    var m = messageJSON(last, db: db, withAttachments: false)
                    if let t = m["text"] as? String, t.count > 160 { m["text"] = String(t.prefix(160)) + "…" }
                    j["last_message"] = m
                }
                return j
            }
            return ["count": chats.count, "truncated": chats.count > limit, "chats": out] as JSON
        },

        Tool("messages_read",
             "Read messages from one conversation, oldest first. Pick the chat by chat_id (from messages_list_chats) or by contact (a name, phone number or e-mail; all chats with that person are merged).",
             properties: [
                "chat_id": str("Chat id from messages_list_chats."),
                "contact": str("Name, phone number or e-mail address of the other person."),
                "start": str("Only messages on or after this date. " + dateHint),
                "end": str("Only messages on or before this date."),
                "limit": int("Most messages, counted back from the newest (default 50)."),
             ]) { a in
            let db = try db()
            let chats = try findChats(db, chatId: a.string("chat_id"), contact: a.string("contact"))
            var sql = messageSQL + " WHERE j.chat_id IN (\(chats.compactMap { $0["cid"] as? Int }.map(String.init).joined(separator: ","))) AND m.associated_message_type = 0 AND m.item_type = 0"
            var params: [Any] = []
            if let s = a.string("start") { sql += " AND m.date >= ?"; params.append(appleTime(try Dates.start(s))) }
            if let s = a.string("end") { sql += " AND m.date <= ?"; params.append(appleTime(try Dates.end(s))) }
            let limit = a.int("limit") ?? 50
            sql += " ORDER BY m.date DESC LIMIT \(limit + 1)"
            let rows = try db.query(sql, params)
            return [
                "chats": try chats.map { try chatInfo(db, $0) },
                "more_before": rows.count > limit,
                "messages": rows.prefix(limit).reversed().map { messageJSON($0, db: db, withAttachments: true) },
            ] as JSON
        },

        Tool("messages_search",
             "Search the text of all messages (case- and accent-insensitive), newest first.",
             properties: [
                "query": str("Text to look for."),
                "chat_id": str("Only this chat."),
                "contact": str("Only chats with this person (name, phone or e-mail)."),
                "start": str("Only messages on or after this date. " + dateHint),
                "end": str("Only messages on or before this date."),
                "limit": int("Most results (default 30)."),
             ], required: ["query"]) { a in
            let db = try db()
            let q = try a.requireString("query")
            var sql = messageSQL + " WHERE m.associated_message_type = 0 AND m.item_type = 0 AND (m.text IS NOT NULL OR m.attributedBody IS NOT NULL)"
            var params: [Any] = []
            if a.string("chat_id") != nil || a.string("contact") != nil {
                let chats = try findChats(db, chatId: a.string("chat_id"), contact: a.string("contact"))
                sql += " AND j.chat_id IN (\(chats.compactMap { $0["cid"] as? Int }.map(String.init).joined(separator: ",")))"
            }
            if let s = a.string("start") { sql += " AND m.date >= ?"; params.append(appleTime(try Dates.start(s))) }
            if let s = a.string("end") { sql += " AND m.date <= ?"; params.append(appleTime(try Dates.end(s))) }
            sql += " ORDER BY m.date DESC"
            let limit = a.int("limit") ?? 30
            let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
            var hits: [JSON] = []
            var total = 0
            var chatNames: [Int: String] = [:]
            for r in try db.query(sql, params) {
                guard let text = text(of: r), text.range(of: q, options: opts, locale: Locale(identifier: "tr_TR")) != nil else { continue }
                total += 1
                if hits.count < limit {
                    var m = messageJSON(r, db: db, withAttachments: false)
                    let cid = r["chat_id"] as? Int ?? 0
                    if chatNames[cid] == nil, let c = try db.query("SELECT ROWID AS cid, guid, chat_identifier, display_name, service_name, style FROM chat WHERE ROWID = ?", [cid]).first {
                        let info = try chatInfo(db, c)
                        chatNames[cid] = info["name"] as? String ?? ""
                    }
                    m["chat"] = chatNames[cid]
                    m["chat_id"] = r["chat_guid"]
                    hits.append(m)
                }
            }
            return ["query": q, "count": total, "messages": hits] as JSON
        },

        Tool("messages_send",
             "Send a message with the Messages app (iMessage, or SMS through a paired iPhone). Sends immediately.",
             writes: true,
             properties: [
                "to": str("Phone number or e-mail, or a chat_id from messages_list_chats (use chat_id for group chats). A contact name works when it matches exactly one person."),
                "text": str("Message text."),
                "service": str("imessage (default) or sms. Ignored when \"to\" is a chat_id.", enum: ["imessage", "sms"]),
             ], required: ["to", "text"]) { a in
            let to = try a.requireString("to")
            let text = try a.requireString("text")
            var target = to
            var targetName: String? = nil
            let isChat = to.contains(";")
            if !isChat && !to.contains("@") && to.filter(\.isNumber).count < 7 {
                // A name: resolve to exactly one phone/e-mail.
                let handles = ContactNames.handles(matching: to)
                let people = Set(handles.compactMap { ContactNames.name(for: $0) })
                guard people.count == 1, let name = people.first else {
                    throw BridgeError(people.isEmpty ? "No contact called \"\(to)\" with a phone number or e-mail. Pass a number or e-mail instead."
                                                     : "\"\(to)\" matches more than one person (\(people.sorted().joined(separator: ", "))). Pass a number, e-mail or chat_id.")
                }
                let db = try db()
                let chats = try findChats(db, chatId: nil, contact: to)
                guard let guid = chats.first?["guid"] as? String else {
                    throw BridgeError("You have no conversation with \(name) yet. Pass their phone number or e-mail.")
                }
                target = guid
                targetName = name
            }
            let esc = { (s: String) in s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
            let script: String
            if target.contains(";") {
                script = "tell application \"Messages\" to send \"\(esc(text))\" to chat id \"\(esc(target))\""
            } else {
                let svc = a.string("service") == "sms" ? "SMS" : "iMessage"
                script = """
                tell application "Messages"
                    set acc to 1st account whose service type = \(svc)
                    send "\(esc(text))" to participant "\(esc(target))" of acc
                end tell
                """
            }
            _ = try OSA.appleScript(script, app: "Messages")
            return ["sent": ["to": target, "name": targetName ?? ContactNames.name(for: target) ?? NSNull(), "text": text, "at": Dates.iso(Date())] as JSON,
                    "note": "Messages accepted the message. Delivery shows in messages_read."] as JSON
        },
    ]

    // MARK: - Helpers

    static let messageSQL = """
        SELECT m.ROWID AS mid, m.guid AS mguid, m.text, m.attributedBody, m.date, m.date_read, m.is_from_me, m.is_read,
               m.service, m.cache_has_attachments, m.is_audio_message, m.date_edited, m.date_retracted, m.error, m.subject,
               h.id AS handle, j.chat_id, c.guid AS chat_guid
        FROM message m
        JOIN chat_message_join j ON j.message_id = m.ROWID
        JOIN chat c ON c.ROWID = j.chat_id
        LEFT JOIN handle h ON h.ROWID = m.handle_id
        """

    /// chat.db times are nanoseconds (older: seconds) since 2001-01-01.
    static func date(_ v: Any?) -> Date? {
        guard let n = v as? Int, n != 0 else { return nil }
        let secs = n > 1_000_000_000_000 ? Double(n) / 1e9 : Double(n)
        return Date(timeIntervalSinceReferenceDate: secs)
    }
    static func appleTime(_ d: Date) -> Int { Int(d.timeIntervalSinceReferenceDate * 1e9) }

    nonisolated(unsafe) private static var textCache: [Int: String] = [:]

    /// Newer messages keep their text only in attributedBody (an NSAttributedString in the old "typedstream" archive format).
    static func text(of r: JSON) -> String? {
        if let t = r["text"] as? String, !t.isEmpty { return t.replacingOccurrences(of: "\u{FFFC}", with: "") }
        guard let id = r["mid"] as? Int else { return nil }
        if let t = textCache[id] { return t }
        guard let data = r["attributedBody"] as? Data, !data.isEmpty else { return nil }
        let t = typedStreamString(data)?.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        textCache[id] = t ?? ""
        return t
    }

    /// Reads the first NSString out of a typedstream archive without unarchiving it (unarchiving bad data would crash).
    /// Layout after the class name "NSString": a few header bytes, then '+' (0x2B), a length, and UTF-8 bytes.
    /// The length is one byte, or 0x81 + 2 bytes / 0x82 + 4 bytes (little-endian).
    static func typedStreamString(_ data: Data) -> String? {
        let b = [UInt8](data)
        let marker = Array("NSString".utf8)
        guard b.count > marker.count, let at = (0...(b.count - marker.count)).first(where: { Array(b[$0..<$0 + marker.count]) == marker }) else { return nil }
        var i = at + marker.count
        let stop = min(b.count, i + 12)
        while i < stop && b[i] != 0x2B { i += 1 }
        guard i < b.count - 1, b[i] == 0x2B else { return nil }
        i += 1
        var len = 0
        switch b[i] {
        case 0x81:
            guard i + 2 < b.count else { return nil }
            len = Int(b[i + 1]) | Int(b[i + 2]) << 8; i += 3
        case 0x82:
            guard i + 4 < b.count else { return nil }
            len = Int(b[i + 1]) | Int(b[i + 2]) << 8 | Int(b[i + 3]) << 16 | Int(b[i + 4]) << 24; i += 5
        default:
            len = Int(b[i]); i += 1
        }
        guard len > 0, i + len <= b.count else { return nil }
        return String(bytes: b[i..<i + len], encoding: .utf8)
    }

    static func messageJSON(_ r: JSON, db: SQLiteDB, withAttachments: Bool) -> JSON {
        let fromMe = (r["is_from_me"] as? Int ?? 0) != 0
        let handle = r["handle"] as? String
        var j: JSON = ["date": Dates.iso(date(r["date"])), "from_me": fromMe]
        j["from"] = fromMe ? "me" : (handle.flatMap { ContactNames.name(for: $0) } ?? handle ?? "unknown")
        if !fromMe, let h = handle { j["handle"] = h }
        let t = text(of: r) ?? ""
        j["text"] = t
        if (r["is_audio_message"] as? Int ?? 0) != 0 { j["audio_message"] = true }
        if date(r["date_edited"]) != nil { j["edited"] = true }
        if date(r["date_retracted"]) != nil { j["unsent"] = true }
        if let s = r["subject"] as? String, !s.isEmpty { j["subject"] = s }
        if fromMe, let e = r["error"] as? Int, e != 0 { j["failed"] = true }
        if let svc = r["service"] as? String, svc != "iMessage" { j["service"] = svc }
        if (r["cache_has_attachments"] as? Int ?? 0) != 0 {
            if withAttachments, let mid = r["mid"] as? Int,
               let atts = try? db.query("SELECT a.transfer_name, a.mime_type, a.total_bytes FROM attachment a JOIN message_attachment_join x ON x.attachment_id = a.ROWID WHERE x.message_id = ?", [mid]) {
                j["attachments"] = atts.map { ["name": $0["transfer_name"] ?? NSNull(), "type": $0["mime_type"] ?? NSNull(), "bytes": $0["total_bytes"] ?? NSNull()] as JSON }
            } else { j["has_attachments"] = true }
        }
        return j
    }

    static func participants(_ db: SQLiteDB, _ cid: Int) throws -> [JSON] {
        try db.query("SELECT h.id FROM handle h JOIN chat_handle_join x ON x.handle_id = h.ROWID WHERE x.chat_id = ?", [cid]).compactMap { r -> JSON? in
            guard let h = r["id"] as? String else { return nil }
            return ["handle": h, "name": ContactNames.name(for: h) ?? NSNull()]
        }
    }

    static func chatInfo(_ db: SQLiteDB, _ c: JSON) throws -> JSON {
        let cid = c["cid"] as? Int ?? 0
        let people = try participants(db, cid)
        let isGroup = (c["style"] as? Int) == 43 || people.count > 1
        let display = (c["display_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let names = people.map { ($0["name"] as? String) ?? ($0["handle"] as? String ?? "") }
        var j: JSON = [
            "chat_id": c["guid"] ?? NSNull(),
            "name": display ?? (names.isEmpty ? (c["chat_identifier"] as? String ?? "") : names.joined(separator: ", ")),
            "is_group": isGroup,
            "participants": people,
        ]
        if let s = c["service_name"] as? String { j["service"] = s }
        if let l = c["last"] { j["last_date"] = Dates.iso(date(l)) }
        return j
    }

    static func findChats(_ db: SQLiteDB, chatId: String?, contact: String?) throws -> [JSON] {
        let base = "SELECT DISTINCT c.ROWID AS cid, c.guid, c.chat_identifier, c.display_name, c.service_name, c.style FROM chat c"
        if let chatId {
            let r = try db.query(base + " WHERE c.guid = ? OR c.chat_identifier = ?", [chatId, chatId])
            guard !r.isEmpty else { throw BridgeError("No chat with id \"\(chatId)\". Get ids from messages_list_chats.") }
            return r
        }
        guard let contact else { throw BridgeError("Pass chat_id or contact.") }
        var keys: [String] = []
        if contact.contains("@") { keys = [contact.lowercased()] }
        else if let k = CT.phoneKey(contact) { keys = [k] }
        else { keys = ContactNames.handles(matching: contact) }
        guard !keys.isEmpty else {
            throw BridgeError("No contact matches \"\(contact)\". Pass a phone number or e-mail, or a chat_id from messages_list_chats." +
                              (CNContactStore.authorizationStatus(for: .contacts) == .authorized ? "" : " (Contacts access is off, so names cannot be looked up.)"))
        }
        let handles = try db.query("SELECT ROWID, id FROM handle").filter { r in
            guard let id = r["id"] as? String else { return false }
            return id.contains("@") ? keys.contains(id.lowercased()) : CT.phoneKey(id).map(keys.contains) ?? false
        }.compactMap { $0["ROWID"] as? Int }
        guard !handles.isEmpty else { throw BridgeError("No conversation with \"\(contact)\".") }
        // Only one-to-one chats with that person.
        let rows = try db.query(base + """
             JOIN chat_handle_join x ON x.chat_id = c.ROWID
             WHERE x.handle_id IN (\(handles.map(String.init).joined(separator: ",")))
               AND (SELECT COUNT(*) FROM chat_handle_join y WHERE y.chat_id = c.ROWID) = 1
            """)
        guard !rows.isEmpty else { throw BridgeError("No one-to-one conversation with \"\(contact)\" (group chats: use chat_id).") }
        return rows
    }
}
