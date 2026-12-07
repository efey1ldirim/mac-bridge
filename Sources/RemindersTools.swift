import Foundation
import EventKit

enum RemindersTools {
    static var store: EKEventStore { EK.store }

    static let tools: [Tool] = [
        Tool("reminders_list_lists",
             "List reminder lists (id, name, account, colour, number of open reminders).") { _ in
            try EK.ensureAccess(.reminder)
            let lists = store.calendars(for: .reminder)
            let open = fetch(store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: lists))
            var counts: [String: Int] = [:]
            for r in open { counts[r.calendar.calendarIdentifier, default: 0] += 1 }
            return lists.sorted { (EK.sourceName($0), $0.title) < (EK.sourceName($1), $1.title) }.map { c -> JSON in [
                "id": c.calendarIdentifier, "name": c.title, "account": EK.sourceName(c),
                "color": EK.color(c.cgColor), "open_count": counts[c.calendarIdentifier] ?? 0,
                "is_default": c.calendarIdentifier == store.defaultCalendarForNewReminders()?.calendarIdentifier,
            ] }
        },

        Tool("reminders_get",
             "List reminders. status: open (default), completed or all. For open reminders the date range filters by due date; for completed ones, by completion date. Open reminders without a due date are included only when no date range is given.",
             properties: [
                "status": str("open, completed or all. Default: open.", enum: ["open", "completed", "all"]),
                "lists": strArray("Only these lists (names or ids)."),
                "start": str("Range start. " + dateHint),
                "end": str("Range end (a date alone includes that whole day)."),
                "query": str("Only reminders whose title or notes contain this text."),
                "limit": int("Most reminders to return (default 200)."),
             ]) { a in
            try EK.ensureAccess(.reminder)
            let lists = try EK.calendars(a.stringArray("lists"), type: .reminder)
            let start = try a.string("start").map(Dates.start)
            let end = try a.string("end").map(Dates.end)
            let status = a.string("status") ?? "open"
            var items: [EKReminder] = []
            if status == "open" || status == "all" {
                items += fetch(store.predicateForIncompleteReminders(withDueDateStarting: start, ending: end, calendars: lists))
            }
            if status == "completed" || status == "all" {
                items += fetch(store.predicateForCompletedReminders(withCompletionDateStarting: start, ending: end, calendars: lists))
            }
            if let q = a.string("query") {
                items = items.filter { r in [r.title, r.notes].compactMap { $0 }.contains { $0.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil } }
            }
            // Open: soonest due first (no due date last). Completed: latest completed first.
            items.sort { x, y in
                if x.isCompleted != y.isCompleted { return !x.isCompleted }
                if x.isCompleted { return (x.completionDate ?? .distantPast) > (y.completionDate ?? .distantPast) }
                return (dueDate(x) ?? .distantFuture, x.title ?? "") < (dueDate(y) ?? .distantFuture, y.title ?? "")
            }
            let limit = a.int("limit") ?? 200
            return ["count": items.count, "truncated": items.count > limit, "reminders": items.prefix(limit).map(reminderJSON)] as JSON
        },

        Tool("reminders_create",
             "Add a reminder.",
             writes: true,
             properties: [
                "title": str("Reminder title."),
                "list": str("List name or id. Default: the default list."),
                "due": str("Due date, with or without a time. " + dateHint),
                "notes": str("Notes."),
                "priority": str("none, low, medium or high.", enum: ["none", "low", "medium", "high"]),
                "url": str("URL."),
                "alert": bool("When due has a time, also alert at that time (default true)."),
             ], required: ["title"]) { a in
            try EK.ensureAccess(.reminder)
            let r = EKReminder(eventStore: store)
            r.title = try a.requireString("title")
            if let ref = a.string("list") { r.calendar = try EK.calendar(ref, type: .reminder) }
            else {
                guard let def = store.defaultCalendarForNewReminders() else { throw BridgeError("There is no default reminder list; pass \"list\".") }
                r.calendar = def
            }
            if let v = a.string("notes") { r.notes = v }
            if let v = a.string("url") { r.url = URL(string: v) }
            if let p = a.string("priority") { r.priority = try priority(p) }
            if let d = a.string("due") { try setDue(r, d, alert: a.bool("alert") ?? true) }
            do { try store.save(r, commit: true) }
            catch { throw BridgeError("Reminders could not save: \(error.localizedDescription)") }
            return ["created": reminderJSON(r)] as JSON
        },

        Tool("reminders_update",
             "Change a reminder: mark it completed or not, or change title, due date, notes, priority or list. Only the fields you pass change.",
             writes: true,
             properties: [
                "id": str("Reminder id (from reminders_get)."),
                "completed": bool("true marks it completed, false re-opens it."),
                "title": str("New title."),
                "due": str("New due date (\"none\" removes it). " + dateHint),
                "notes": str("New notes (empty string clears them)."),
                "priority": str("none, low, medium or high.", enum: ["none", "low", "medium", "high"]),
                "list": str("Move to this list (name or id)."),
                "url": str("New URL (empty string clears it)."),
             ], required: ["id"]) { a in
            try EK.ensureAccess(.reminder)
            let id = try a.requireString("id")
            guard let r = store.calendarItem(withIdentifier: id) as? EKReminder else {
                throw BridgeError("No reminder with id \"\(id)\". Get ids from reminders_get.")
            }
            if let v = a.string("title") { r.title = v }
            if a.has("notes") { r.notes = a.string("notes") }
            if a.has("url") { r.url = a.string("url").flatMap { URL(string: $0) } }
            if let p = a.string("priority") { r.priority = try priority(p) }
            if let ref = a.string("list") { r.calendar = try EK.calendar(ref, type: .reminder) }
            if let d = a.string("due") {
                if d.lowercased() == "none" || d.lowercased() == "yok" {
                    r.dueDateComponents = nil
                    r.alarms?.filter { $0.absoluteDate != nil }.forEach { r.removeAlarm($0) }
                } else {
                    r.alarms?.filter { $0.absoluteDate != nil }.forEach { r.removeAlarm($0) }
                    try setDue(r, d, alert: true)
                }
            }
            if let c = a.bool("completed") { r.isCompleted = c }
            do { try store.save(r, commit: true) }
            catch { throw BridgeError("Reminders could not save: \(error.localizedDescription)") }
            return ["updated": reminderJSON(r)] as JSON
        },
    ]

    static func fetch(_ pred: NSPredicate) -> [EKReminder] {
        let sem = DispatchSemaphore(value: 0)
        var out: [EKReminder] = []
        store.fetchReminders(matching: pred) { r in out = r ?? []; sem.signal() }
        sem.wait()
        return out
    }

    static func setDue(_ r: EKReminder, _ raw: String, alert: Bool) throws {
        let p = try Dates.parse(raw)
        var comps: Set<Calendar.Component> = [.year, .month, .day]
        if p.hasTime { comps.formUnion([.hour, .minute]) }
        var dc = Dates.cal.dateComponents(comps, from: p.date)
        dc.calendar = Dates.cal
        if p.hasTime {
            dc.timeZone = Dates.tz
            if alert { r.addAlarm(EKAlarm(absoluteDate: p.date)) }
        }
        r.dueDateComponents = dc
    }

    static func priority(_ s: String) throws -> Int {
        switch s.lowercased() {
        case "none", "yok": return 0
        case "high", "yüksek": return 1
        case "medium", "orta": return 5
        case "low", "düşük": return 9
        default: throw BridgeError("priority must be none, low, medium or high.")
        }
    }

    static func priorityName(_ p: Int) -> String {
        switch p {
        case 0: return "none"
        case 1...4: return "high"
        case 5: return "medium"
        default: return "low"
        }
    }

    static func dueDate(_ r: EKReminder) -> Date? {
        guard var dc = r.dueDateComponents else { return nil }
        dc.calendar = dc.calendar ?? Dates.cal
        return dc.date
    }

    static func reminderJSON(_ r: EKReminder) -> JSON {
        var j: JSON = [
            "id": r.calendarItemIdentifier,
            "title": r.title ?? "",
            "list": r.calendar?.title ?? NSNull(),
            "completed": r.isCompleted,
            "priority": priorityName(r.priority),
        ]
        if let dc = r.dueDateComponents, let d = dueDate(r) {
            let hasTime = dc.hour != nil
            j["due"] = hasTime ? Dates.iso(d) : Dates.day(d)
            j["due_has_time"] = hasTime
            if !r.isCompleted && d < (hasTime ? Date() : Dates.cal.startOfDay(for: Date())) { j["overdue"] = true }
        }
        if let d = r.completionDate { j["completed_at"] = Dates.iso(d) }
        if let v = r.notes, !v.isEmpty { j["notes"] = v }
        if let v = r.url { j["url"] = v.absoluteString }
        if let d = r.creationDate { j["created_at"] = Dates.iso(d) }
        if let d = r.lastModifiedDate { j["modified_at"] = Dates.iso(d) }
        if r.hasRecurrenceRules, let rule = r.recurrenceRules?.first { j["recurrence"] = CalendarTools.describe(rule) }
        return j
    }
}
