import Foundation
import EventKit

enum EK {
    static let store = EKEventStore()

    static func ensureAccess(_ type: EKEntityType) throws {
        let what = type == .event ? "Calendar" : "Reminders"
        let hint = type == .event ? PermissionHint.calendars : PermissionHint.reminders
        switch EKEventStore.authorizationStatus(for: type) {
        case .fullAccess:
            return
        case .notDetermined:
            let sem = DispatchSemaphore(value: 0)
            var granted = false
            var err: Error?
            let done: (Bool, Error?) -> Void = { g, e in granted = g; err = e; sem.signal() }
            if type == .event { store.requestFullAccessToEvents(completion: done) }
            else { store.requestFullAccessToReminders(completion: done) }
            if sem.wait(timeout: .now() + 120) == .timedOut {
                throw BridgeError("macOS did not answer the \(what) permission request. Run `~/mac-bridge/build/MacBridge.app/Contents/MacOS/mac-bridge setup` in Terminal, or: \(hint)")
            }
            if !granted {
                throw BridgeError("\(what) access was not granted\(err.map { " (\($0.localizedDescription))" } ?? ""). \(hint)")
            }
            store.reset()
        case .writeOnly:
            throw BridgeError("MacBridge has only \"Add Events Only\" access to Calendar, which cannot read events. \(hint)")
        case .denied:
            throw BridgeError("\(what) access is turned off for MacBridge. \(hint)")
        case .restricted:
            throw BridgeError("\(what) access is restricted on this Mac (e.g. by a configuration profile or Screen Time). \(hint)")
        @unknown default:
            throw BridgeError("\(what) access status is unknown. \(hint)")
        }
    }

    static func color(_ c: CGColor?) -> Any {
        guard let c, let comps = c.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components, comps.count >= 3 else { return NSNull() }
        return String(format: "#%02X%02X%02X", Int(comps[0] * 255), Int(comps[1] * 255), Int(comps[2] * 255))
    }

    static func sourceName(_ c: EKCalendar) -> String { c.source?.title ?? "" }

    /// Finds calendars (or reminder lists) by identifier or by name (case-insensitive).
    static func calendars(_ refs: [String]?, type: EKEntityType) throws -> [EKCalendar]? {
        guard let refs, !refs.isEmpty else { return nil }
        let all = store.calendars(for: type)
        return try refs.map { ref in try calendar(ref, type: type, all: all) }
    }

    static func calendar(_ ref: String, type: EKEntityType, all: [EKCalendar]? = nil) throws -> EKCalendar {
        let all = all ?? store.calendars(for: type)
        if let c = all.first(where: { $0.calendarIdentifier == ref }) { return c }
        let matches = all.filter { $0.title.compare(ref, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        if matches.count == 1 { return matches[0] }
        let kind = type == .event ? "calendar" : "reminder list"
        if matches.count > 1 {
            throw BridgeError("More than one \(kind) is called \"\(ref)\" (\(matches.map { "\($0.title) in \(sourceName($0)): \($0.calendarIdentifier)" }.joined(separator: "; "))). Pass the id instead.")
        }
        throw BridgeError("No \(kind) called \"\(ref)\". Available: \(all.map(\.title).sorted().joined(separator: ", ")).")
    }
}
