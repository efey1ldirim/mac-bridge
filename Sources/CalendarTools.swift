import Foundation
import EventKit

enum CalendarTools {
    static var store: EKEventStore { EK.store }

    static let tools: [Tool] = [
        Tool("calendar_list_calendars",
             "List all calendars (id, name, account, colour, whether events can be added).") { _ in
            try EK.ensureAccess(.event)
            return store.calendars(for: .event)
                .sorted { (EK.sourceName($0), $0.title) < (EK.sourceName($1), $1.title) }
                .map { c -> JSON in [
                    "id": c.calendarIdentifier, "name": c.title, "account": EK.sourceName(c),
                    "color": EK.color(c.cgColor), "writable": c.allowsContentModifications,
                    "is_default": c.calendarIdentifier == store.defaultCalendarForNewEvents?.calendarIdentifier,
                    "type": typeName(c.type),
                ] }
        },

        Tool("calendar_get_events",
             "Get events between two dates. Repeating events are expanded: each occurrence is returned separately with its own start/end and occurrence_start.",
             properties: [
                "start": str("Range start. " + dateHint),
                "end": str("Range end (a date alone includes that whole day). " + dateHint),
                "calendars": strArray("Only these calendars (names or ids)."),
                "query": str("Only events whose title, location or notes contain this text (case-insensitive)."),
                "limit": int("Most events to return (default 300)."),
             ], required: ["start", "end"]) { a in
            try EK.ensureAccess(.event)
            let start = try Dates.start(a.requireString("start"))
            let end = try Dates.end(a.requireString("end"))
            guard end > start else { throw BridgeError("\"end\" must be after \"start\".") }
            let cals = try EK.calendars(a.stringArray("calendars"), type: .event)
            var events = fetch(start, end, cals)
            if let q = a.string("query") {
                events = events.filter { e in
                    [e.title, e.location, e.notes].compactMap { $0 }.contains { $0.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
                }
            }
            let limit = a.int("limit") ?? 300
            return [
                "range": ["start": Dates.iso(start), "end": Dates.iso(end), "time_zone": Dates.tz.identifier],
                "count": events.count,
                "truncated": events.count > limit,
                "events": events.prefix(limit).map { eventJSON($0) },
            ] as JSON
        },

        Tool("calendar_create_event",
             "Create a calendar event. Returns the new event.",
             writes: true,
             properties: [
                "title": str("Event title."),
                "start": str("Start. " + dateHint),
                "end": str("End. Default: one hour after start (or the same day for all-day events)."),
                "all_day": bool("All-day event. Default: true when start has no time."),
                "calendar": str("Calendar name or id. Default: the default calendar."),
                "location": str("Location."),
                "notes": str("Notes."),
                "url": str("URL."),
                "alerts_minutes_before": ["type": "array", "items": ["type": "integer"], "description": "Alerts, in minutes before the start, e.g. [15, 60]."],
                "recurrence": recurrenceSchema,
             ], required: ["title", "start"]) { a in
            try EK.ensureAccess(.event)
            let e = EKEvent(eventStore: store)
            e.title = try a.requireString("title")
            if let ref = a.string("calendar") {
                e.calendar = try EK.calendar(ref, type: .event)
            } else {
                guard let def = store.defaultCalendarForNewEvents else { throw BridgeError("There is no default calendar; pass \"calendar\".") }
                e.calendar = def
            }
            guard e.calendar.allowsContentModifications else { throw BridgeError("The calendar \"\(e.calendar.title)\" is read-only.") }
            let s = try Dates.parse(a.requireString("start"))
            let allDay = a.bool("all_day") ?? !s.hasTime
            e.isAllDay = allDay
            e.startDate = allDay ? Dates.cal.startOfDay(for: s.date) : s.date
            if let endRaw = a.string("end") {
                e.endDate = allDay ? try Dates.end(endRaw) : try Dates.parse(endRaw).date
            } else {
                e.endDate = allDay ? Dates.cal.date(byAdding: DateComponents(day: 1, second: -1), to: e.startDate)! : e.startDate.addingTimeInterval(3600)
            }
            guard e.endDate >= e.startDate else { throw BridgeError("\"end\" is before \"start\".") }
            if let v = a.string("location") { e.location = v }
            if let v = a.string("notes") { e.notes = v }
            if let v = a.string("url") { e.url = URL(string: v) }
            if let mins = a["alerts_minutes_before"] as? [Any] {
                e.alarms = mins.compactMap { ($0 as? NSNumber)?.doubleValue }.map { EKAlarm(relativeOffset: -$0 * 60) }
            }
            if let r = a["recurrence"] as? JSON { e.recurrenceRules = [try recurrenceRule(r)] }
            do { try store.save(e, span: .futureEvents, commit: true) }
            catch { throw BridgeError("Calendar could not save the event: \(error.localizedDescription)") }
            return ["created": eventJSON(e)] as JSON
        },

        Tool("calendar_update_event",
             "Change an event. For a repeating event pass occurrence_start (from calendar_get_events) to pick the occurrence, and span \"this\" (only that occurrence, default) or \"future\" (that one and all later ones). Only the fields you pass change.",
             writes: true,
             properties: [
                "event_id": str("The event id (\"id\" from calendar_get_events)."),
                "occurrence_start": str("For repeating events: occurrence_start of the occurrence to change."),
                "span": str("this or future. Default: this.", enum: ["this", "future"]),
                "title": str("New title."),
                "start": str("New start. " + dateHint),
                "end": str("New end."),
                "all_day": bool("Make it all-day (true) or timed (false)."),
                "calendar": str("Move to this calendar (name or id)."),
                "location": str("New location (empty string clears it)."),
                "notes": str("New notes (empty string clears them)."),
                "url": str("New URL (empty string clears it)."),
                "alerts_minutes_before": ["type": "array", "items": ["type": "integer"], "description": "Replace alerts (minutes before start). [] removes all alerts."],
                "recurrence": recurrenceSchema,
             ], required: ["event_id"]) { a in
            try EK.ensureAccess(.event)
            let e = try findEvent(id: a.requireString("event_id"), occurrence: a.string("occurrence_start"))
            guard e.calendar.allowsContentModifications else { throw BridgeError("The calendar \"\(e.calendar.title)\" is read-only.") }
            let span: EKSpan = a.string("span") == "future" ? .futureEvents : .thisEvent
            let oldDuration = e.endDate.timeIntervalSince(e.startDate)
            if let v = a.string("title") { e.title = v }
            if let allDay = a.bool("all_day") { e.isAllDay = allDay }
            if let s = a.string("start") {
                let p = try Dates.parse(s)
                e.startDate = e.isAllDay ? Dates.cal.startOfDay(for: p.date) : p.date
                if a.string("end") == nil { e.endDate = e.startDate.addingTimeInterval(oldDuration) }
            }
            if let s = a.string("end") { e.endDate = e.isAllDay ? try Dates.end(s) : try Dates.parse(s).date }
            guard e.endDate >= e.startDate else { throw BridgeError("\"end\" is before \"start\".") }
            if let ref = a.string("calendar") { e.calendar = try EK.calendar(ref, type: .event) }
            if a.has("location") { e.location = a.string("location") }
            if a.has("notes") { e.notes = a.string("notes") }
            if a.has("url") { e.url = a.string("url").flatMap { URL(string: $0) } }
            if let mins = a["alerts_minutes_before"] as? [Any] {
                e.alarms = mins.compactMap { ($0 as? NSNumber)?.doubleValue }.map { EKAlarm(relativeOffset: -$0 * 60) }
            }
            if let r = a["recurrence"] as? JSON {
                guard !e.hasRecurrenceRules || span == .futureEvents else {
                    throw BridgeError("To change how an event repeats, pass span \"future\".")
                }
                e.recurrenceRules = [try recurrenceRule(r)]
            }
            do { try store.save(e, span: span, commit: true) }
            catch { throw BridgeError("Calendar could not save the change: \(error.localizedDescription)") }
            return ["updated": eventJSON(e), "span": span == .futureEvents ? "future" : "this"] as JSON
        },
    ]

    static let recurrenceSchema: JSON = [
        "type": "object",
        "description": "Repeat rule, e.g. {\"frequency\": \"weekly\", \"interval\": 1, \"days_of_week\": [\"mon\", \"wed\"], \"until\": \"2027-06-30\"} or {\"frequency\": \"daily\", \"count\": 10}.",
        "properties": [
            "frequency": str("daily, weekly, monthly or yearly", enum: ["daily", "weekly", "monthly", "yearly"]),
            "interval": int("Every N periods (default 1)."),
            "days_of_week": strArray("For weekly: mon, tue, wed, thu, fri, sat, sun."),
            "count": int("Stop after this many occurrences."),
            "until": str("Stop on this date."),
        ],
        "required": ["frequency"],
    ]

    static func recurrenceRule(_ r: JSON) throws -> EKRecurrenceRule {
        let freq: EKRecurrenceFrequency
        switch r.string("frequency")?.lowercased() {
        case "daily": freq = .daily
        case "weekly": freq = .weekly
        case "monthly": freq = .monthly
        case "yearly": freq = .yearly
        default: throw BridgeError("recurrence.frequency must be daily, weekly, monthly or yearly.")
        }
        var end: EKRecurrenceEnd?
        if let c = r.int("count") { end = EKRecurrenceEnd(occurrenceCount: c) }
        else if let u = r.string("until") { end = EKRecurrenceEnd(end: try Dates.end(u)) }
        let map: [String: EKWeekday] = ["sun": .sunday, "mon": .monday, "tue": .tuesday, "wed": .wednesday, "thu": .thursday, "fri": .friday, "sat": .saturday]
        let days = try r.stringArray("days_of_week")?.map { d -> EKRecurrenceDayOfWeek in
            guard let w = map[String(d.lowercased().prefix(3))] else { throw BridgeError("Unknown weekday \"\(d)\". Use mon, tue, wed, thu, fri, sat, sun.") }
            return EKRecurrenceDayOfWeek(w)
        }
        return EKRecurrenceRule(recurrenceWith: freq, interval: max(1, r.int("interval") ?? 1), daysOfTheWeek: days, daysOfTheMonth: nil, monthsOfTheYear: nil, weeksOfTheYear: nil, daysOfTheYear: nil, setPositions: nil, end: end)
    }

    /// EventKit expands repeating events itself, but only for ranges of up to four years, so long ranges are split.
    static func fetch(_ start: Date, _ end: Date, _ cals: [EKCalendar]?) -> [EKEvent] {
        var out: [EKEvent] = []
        var seen = Set<String>()
        var chunkStart = start
        while chunkStart < end {
            let chunkEnd = min(end, Dates.cal.date(byAdding: .year, value: 1, to: chunkStart)!)
            let pred = store.predicateForEvents(withStart: chunkStart, end: chunkEnd, calendars: cals)
            for e in store.events(matching: pred) {
                let key = "\(e.eventIdentifier ?? "")|\(e.occurrenceDate?.timeIntervalSince1970 ?? e.startDate.timeIntervalSince1970)"
                if seen.insert(key).inserted { out.append(e) }
            }
            chunkStart = chunkEnd
        }
        return out.sorted { ($0.startDate, $0.title ?? "") < ($1.startDate, $1.title ?? "") }
    }

    static func findEvent(id: String, occurrence: String?) throws -> EKEvent {
        guard let master = store.event(withIdentifier: id) else {
            throw BridgeError("No event with id \"\(id)\". Get ids from calendar_get_events.")
        }
        guard master.hasRecurrenceRules || occurrence != nil else { return master }
        guard let occurrence else {
            throw BridgeError("\"\(master.title ?? "")\" is a repeating event. Pass occurrence_start (from calendar_get_events) to pick an occurrence; to change the whole series, pass the first occurrence with span \"future\".")
        }
        let occ = try Dates.parse(occurrence).date
        let pred = store.predicateForEvents(withStart: occ.addingTimeInterval(-86400 * 2), end: occ.addingTimeInterval(86400 * 2), calendars: [master.calendar])
        let candidates = store.events(matching: pred).filter { $0.eventIdentifier == id }
        if let e = candidates.first(where: { abs(($0.occurrenceDate ?? $0.startDate).timeIntervalSince(occ)) < 60 })
            ?? candidates.first(where: { abs($0.startDate.timeIntervalSince(occ)) < 60 }) {
            return e
        }
        throw BridgeError("\"\(master.title ?? "")\" has no occurrence starting at \(occurrence). Use occurrence_start exactly as calendar_get_events returns it.")
    }

    static func eventJSON(_ e: EKEvent) -> JSON {
        var j: JSON = [
            "id": e.eventIdentifier ?? NSNull(),
            "title": e.title ?? "",
            "all_day": e.isAllDay,
            "start": e.isAllDay ? Dates.day(e.startDate) : Dates.iso(e.startDate),
            "end": e.isAllDay ? Dates.day(e.endDate) : Dates.iso(e.endDate),
            "calendar": e.calendar?.title ?? NSNull(),
            "calendar_id": e.calendar?.calendarIdentifier ?? NSNull(),
            "is_recurring": e.hasRecurrenceRules || e.isDetached,
        ]
        if e.hasRecurrenceRules || e.isDetached {
            j["occurrence_start"] = Dates.iso(e.occurrenceDate ?? e.startDate)
            if let r = e.recurrenceRules?.first { j["recurrence"] = describe(r) }
            if e.isDetached { j["modified_occurrence"] = true }
        }
        if let v = e.location, !v.isEmpty { j["location"] = v }
        if let v = e.notes, !v.isEmpty { j["notes"] = v }
        if let v = e.url { j["url"] = v.absoluteString }
        if let a = e.alarms, !a.isEmpty {
            j["alerts_minutes_before"] = a.map { al -> Any in
                if let abs = al.absoluteDate { return Dates.iso(abs) }
                return Int(-al.relativeOffset / 60)
            }
        }
        if let o = e.organizer { j["organizer"] = o.name ?? o.url.absoluteString.replacingOccurrences(of: "mailto:", with: "") }
        if let att = e.attendees, !att.isEmpty {
            j["attendees"] = att.map { p -> JSON in [
                "name": p.name ?? NSNull(),
                "email": p.url.absoluteString.hasPrefix("mailto:") ? String(p.url.absoluteString.dropFirst(7)) : NSNull(),
                "status": participantStatus(p.participantStatus),
            ] }
        }
        if e.status != .none { j["status"] = ["none", "confirmed", "tentative", "canceled"][e.status.rawValue] }
        if e.availability == .free { j["availability"] = "free" }
        return j
    }

    static func describe(_ r: EKRecurrenceRule) -> JSON {
        var j: JSON = ["frequency": ["daily", "weekly", "monthly", "yearly"][r.frequency.rawValue], "interval": r.interval]
        let names = ["", "sun", "mon", "tue", "wed", "thu", "fri", "sat"]
        if let d = r.daysOfTheWeek, !d.isEmpty { j["days_of_week"] = d.map { ($0.weekNumber != 0 ? "\($0.weekNumber)" : "") + names[$0.dayOfTheWeek.rawValue] } }
        if let d = r.daysOfTheMonth, !d.isEmpty { j["days_of_month"] = d }
        if let end = r.recurrenceEnd {
            if let d = end.endDate { j["until"] = Dates.iso(d) } else { j["count"] = end.occurrenceCount }
        }
        return j
    }

    static func participantStatus(_ s: EKParticipantStatus) -> String {
        switch s {
        case .accepted: return "accepted"
        case .declined: return "declined"
        case .tentative: return "tentative"
        case .pending: return "pending"
        case .delegated: return "delegated"
        case .completed: return "completed"
        case .inProcess: return "in_process"
        default: return "unknown"
        }
    }

    static func typeName(_ t: EKCalendarType) -> String {
        switch t {
        case .local: return "local"
        case .calDAV: return "caldav"
        case .exchange: return "exchange"
        case .subscription: return "subscription"
        case .birthday: return "birthdays"
        @unknown default: return "other"
        }
    }
}
