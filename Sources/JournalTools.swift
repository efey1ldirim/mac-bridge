import Foundation
import AppKit

/// Apple Journal. Reading: from Journal's local Core Data store (moments.sqlite), which keeps entry titles and
/// text as plain (unencrypted) RTF on this Mac. Needs Full Disk Access. Read-only: Journal has no
/// scripting interface or API for writing, and its Shortcuts action cannot be installed automatically (see README).
enum JournalTools {
    static let tools: [Tool] = [
        Tool("journal_list_entries",
             "List Journal entries, newest first, optionally between two dates (by entry date). Each has id, date, title, an excerpt and its places.",
             properties: [
                "start": str("Range start. " + dateHint),
                "end": str("Range end (a date alone includes that whole day)."),
                "limit": int("Most entries (default 50)."),
             ]) { a in
            let start = try a.string("start").map(Dates.start)
            let end = try a.string("end").map(Dates.end)
            let entries = try load(start: start, end: end)
            let limit = a.int("limit") ?? 50
            return ["count": entries.count, "truncated": entries.count > limit,
                    "entries": entries.prefix(limit).map { $0.json(full: false) }] as JSON
        },

        Tool("journal_read_entry",
             "Read one Journal entry in full: title, text, dates, places and attachments.",
             properties: ["id": str("Entry id (from journal_list_entries or journal_search).")],
             required: ["id"]) { a in
            let id = try a.requireString("id")
            guard let e = try load(id: id).first else {
                throw BridgeError("No Journal entry with id \"\(id)\". Get ids from journal_list_entries or journal_search.")
            }
            return e.json(full: true)
        },

        Tool("journal_search",
             "Search Journal entries by text in the title or body (case- and accent-insensitive). Newest first, with an excerpt around the match.",
             properties: [
                "query": str("Text to look for."),
                "start": str("Only entries on or after this date. " + dateHint),
                "end": str("Only entries on or before this date."),
                "limit": int("Most results (default 20)."),
             ], required: ["query"]) { a in
            let q = try a.requireString("query")
            let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
            let locale = Locale(identifier: "tr_TR")
            let hits = try load(start: a.string("start").map(Dates.start), end: a.string("end").map(Dates.end)).filter {
                $0.title.range(of: q, options: opts, locale: locale) != nil || $0.text.range(of: q, options: opts, locale: locale) != nil
            }
            let limit = a.int("limit") ?? 20
            return ["query": q, "count": hits.count, "entries": hits.prefix(limit).map { e -> JSON in
                var j = e.json(full: false)
                if let r = e.text.range(of: q, options: opts, locale: locale) {
                    let from = e.text.index(r.lowerBound, offsetBy: -80, limitedBy: e.text.startIndex) ?? e.text.startIndex
                    let to = e.text.index(r.upperBound, offsetBy: 160, limitedBy: e.text.endIndex) ?? e.text.endIndex
                    j["excerpt"] = (from > e.text.startIndex ? "…" : "") + e.text[from..<to].replacingOccurrences(of: "\n", with: " ") + (to < e.text.endIndex ? "…" : "")
                }
                return j
            }] as JSON
        },
    ]

    // MARK: - Reading the store

    struct Entry {
        let id: String
        let date: Date
        let created: Date
        let updated: Date?
        let title: String
        let text: String
        let isDraft: Bool
        let bookmarked: Bool
        let places: [JSON]
        let attachments: [String: Int]

        func json(full: Bool) -> JSON {
            var j: JSON = ["id": id, "date": Dates.iso(date), "title": title]
            if full {
                j["text"] = text
                j["created"] = Dates.iso(created)
                j["updated"] = Dates.iso(updated)
            } else {
                let flat = text.replacingOccurrences(of: "\n", with: " ")
                j["excerpt"] = flat.count > 200 ? String(flat.prefix(200)) + "…" : flat
                j["characters"] = text.count
            }
            if isDraft { j["is_draft"] = true }
            if bookmarked { j["bookmarked"] = true }
            if !places.isEmpty { j["places"] = full ? places : places.compactMap { $0["name"] } }
            if !attachments.isEmpty { j["attachments"] = attachments }
            return j
        }
    }

    private static var textCache: [String: (String, String)] = [:] // id|updated → (title, text)

    static func load(start: Date? = nil, end: Date? = nil, id: String? = nil) throws -> [Entry] {
        let db = try JournalStore.shared.database()
        var sql = """
            SELECT Z_PK, hex(ZID) AS ID, ZENTRYDATE, ZCREATEDDATE, ZUPDATEDDATE, ZTITLE, ZTEXT, ZISDRAFT, ZFLAGGED
            FROM ZJOURNALENTRYMO
            WHERE IFNULL(ZRECENTLYDELETED, 0) = 0 AND IFNULL(ZISFULLYREMOVED, 0) = 0 AND IFNULL(ZISTIP, 0) = 0
            """
        var params: [Any] = []
        if let start { sql += " AND ZENTRYDATE >= ?"; params.append(start.timeIntervalSinceReferenceDate) }
        if let end { sql += " AND ZENTRYDATE <= ?"; params.append(end.timeIntervalSinceReferenceDate) }
        if let id {
            sql += " AND hex(ZID) = ?"
            params.append(id.replacingOccurrences(of: "-", with: "").uppercased())
        }
        sql += " ORDER BY ZENTRYDATE DESC"
        let rows = try db.query(sql, params)
        if rows.isEmpty { return [] }

        // Places and attachments, per entry.
        var places: [Int: [JSON]] = [:]
        var attachments: [Int: [String: Int]] = [:]
        let pks = rows.compactMap { $0["Z_PK"] as? Int }.map(String.init).joined(separator: ",")
        for a in try db.query("SELECT ZENTRY, ZASSETTYPE, ZASSETMETADATA FROM ZJOURNALENTRYASSETMO WHERE ZENTRY IN (\(pks)) AND IFNULL(ZISHIDDEN,0)=0 AND IFNULL(ZISFULLYREMOVED,0)=0 AND IFNULL(ZISUNDOABLYDELETED,0)=0") {
            guard let pk = a["ZENTRY"] as? Int, let type = a["ZASSETTYPE"] as? String else { continue }
            if type == "streakEvent" { continue }
            attachments[pk, default: [:]][type, default: 0] += 1
            if type == "multiPinMap" || type == "location", let meta = a["ZASSETMETADATA"] as? Data {
                places[pk, default: []] += parsePlaces(meta)
            }
        }

        return rows.compactMap { r -> Entry? in
            guard let pk = r["Z_PK"] as? Int, let hex = r["ID"] as? String, let date = r["ZENTRYDATE"] as? Double else { return nil }
            let id = uuidString(hex)
            let updated = r["ZUPDATEDDATE"] as? Double
            let key = "\(id)|\(updated ?? 0)"
            let (title, text): (String, String)
            if let cached = textCache[key] { (title, text) = cached }
            else {
                (title, text) = (plain(r["ZTITLE"] as? Data), plain(r["ZTEXT"] as? Data))
                textCache[key] = (title, text)
            }
            return Entry(
                id: id,
                date: Date(timeIntervalSinceReferenceDate: date),
                created: Date(timeIntervalSinceReferenceDate: r["ZCREATEDDATE"] as? Double ?? date),
                updated: updated.map { Date(timeIntervalSinceReferenceDate: $0) },
                title: title, text: text,
                isDraft: (r["ZISDRAFT"] as? Int ?? 0) != 0,
                bookmarked: (r["ZFLAGGED"] as? Int ?? 0) != 0,
                places: places[pk] ?? [],
                attachments: (attachments[pk] ?? [:]).filter { $0.key != "multiPinMap" && $0.key != "location" })
        }
    }

    /// Location assets: a version byte followed by JSON with visitsData[{placeName, city, latitude, longitude}].
    static func parsePlaces(_ data: Data) -> [JSON] {
        guard let start = data.firstIndex(of: UInt8(ascii: "{")),
              let obj = try? JSONSerialization.jsonObject(with: data[start...]) as? JSON,
              let visits = obj["visitsData"] as? [JSON] else { return [] }
        return visits.compactMap { v -> JSON? in
            let name = (v["placeName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (v["city"] as? String)
            guard let name else { return nil }
            var j: JSON = ["name": name]
            if let c = v["city"] as? String, !c.isEmpty, c != name { j["city"] = c }
            if let lat = v["latitude"] as? Double, let lon = v["longitude"] as? Double { j["latitude"] = lat; j["longitude"] = lon }
            return j
        }
    }

    static func plain(_ rtf: Data?) -> String {
        guard let rtf, !rtf.isEmpty else { return "" }
        let s: String
        if let a = try? NSAttributedString(data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) {
            s = a.string
        } else {
            s = String(decoding: rtf, as: UTF8.self)
        }
        return s.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func uuidString(_ hex: String) -> String {
        guard hex.count == 32 else { return hex }
        let c = Array(hex)
        return [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { String(c[$0]) }.joined(separator: "-")
    }

    /// Diagnostics: prints every SQLite file in Journal's containers with its tables, columns and row counts.
    static func probe() throws {
        for u in try JournalStore.shared.allStores() {
            print("== \(u.path)")
            let db = try JournalStore.shared.openSnapshot(of: u)
            for t in try db.tableNames() {
                let cols = try db.query("PRAGMA table_info('\(t)')").compactMap { r -> String? in
                    guard let n = r["name"] as? String else { return nil }
                    return "\(n):\(r["type"] as? String ?? "")"
                }
                let count = (try? db.query("SELECT COUNT(*) AS n FROM '\(t)'").first?["n"] as? Int) ?? -1
                print("  \(t) [\(count)] \(cols.joined(separator: ", "))")
            }
        }
    }
}
