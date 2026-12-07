import Foundation
import EventKit
import Contacts
import AppKit

/// The macOS privacy permission each app needs, checked without asking (for the window's status lines) and
/// requested when the person connects an app. Permissions belong to MacBridge.app, so what is granted here
/// also applies when Claude starts the server.
enum Permissions {
    enum State: Equatable {
        case granted
        /// Not asked yet: macOS asks the first time (on Connect, or on first use).
        case notAsked
        /// Turned off or missing; the person has to change it in System Settings.
        case needed(Need)
    }

    enum Need: Equatable {
        case calendars, reminders, contacts, automation(String), fullDisk

        /// The privacy pane in System Settings.
        var settingsURL: URL {
            let anchor: String
            switch self {
            case .calendars: anchor = "Privacy_Calendars"
            case .reminders: anchor = "Privacy_Reminders"
            case .contacts: anchor = "Privacy_Contacts"
            case .automation: anchor = "Privacy_Automation"
            case .fullDisk: anchor = "Privacy_AllFiles"
            }
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
        }

        /// A short description of what to turn on.
        var label: String {
            switch self {
            case .calendars: return String(localized: "Calendars permission needed")
            case .reminders: return String(localized: "Reminders permission needed")
            case .contacts: return String(localized: "Contacts permission needed")
            case .automation(let app): return String(localized: "Automation permission needed for \(app)")
            case .fullDisk: return String(localized: "Full Disk Access needed")
            }
        }

        /// The step in System Settings, spelled out.
        var help: String {
            switch self {
            case .calendars: return String(localized: "System Settings → Privacy & Security → Calendars: turn on MacBridge and choose Full Access.")
            case .reminders: return String(localized: "System Settings → Privacy & Security → Reminders: turn on MacBridge.")
            case .contacts: return String(localized: "System Settings → Privacy & Security → Contacts: turn on MacBridge.")
            case .automation(let app): return String(localized: "System Settings → Privacy & Security → Automation: under MacBridge, turn on \(app).")
            case .fullDisk: return String(localized: "System Settings → Privacy & Security → Full Disk Access: turn on MacBridge. If it isn't in the list, add it with +.")
            }
        }
    }

    // MARK: Checking (never shows a prompt)

    static func state(for app: BridgeApp) -> State {
        switch app {
        case .calendar: return eventKit(.event)
        case .reminders: return eventKit(.reminder)
        case .contacts:
            switch CNContactStore.authorizationStatus(for: .contacts) {
            case .authorized: return .granted
            case .notDetermined: return .notAsked
            default: return .needed(.contacts)
            }
        case .notes: return automation("com.apple.Notes", name: BridgeApp.notes.name, ask: false)
        case .journal: return fullDisk { try JournalStore.shared.locate().path }
        case .messages: return fullDisk { MessagesTools.dbPath }
        case .mail: return fullDisk { MailTools.mailRoot + "/MailData/Envelope Index" }
        case .phone: return fullDisk { PhoneTools.dbPath }
        case .shortcuts: return .granted
        }
    }

    /// Asks macOS for the permission (shows the system prompt when it has not been asked yet).
    /// Runs off the main thread; returns the state afterwards.
    static func request(for app: BridgeApp) -> State {
        switch app {
        case .calendar: try? EK.ensureAccess(.event)
        case .reminders: try? EK.ensureAccess(.reminder)
        case .contacts: try? CT.ensureAccess()
        case .notes:
            // Launches Notes if needed and triggers the Automation prompt.
            _ = try? NotesTools.runJXA("return Application('Notes').accounts.name();", [:])
        default: break
        }
        return state(for: app)
    }

    /// When writing is turned on, ask for the Automation permission the write tools need (Messages, Mail).
    static func requestWrite(for app: BridgeApp) {
        switch app {
        case .messages: _ = automation("com.apple.MobileSMS", name: BridgeApp.messages.name, ask: true)
        case .mail: _ = automation("com.apple.mail", name: BridgeApp.mail.name, ask: true)
        default: break
        }
    }

    // MARK: Helpers

    private static func eventKit(_ type: EKEntityType) -> State {
        switch EKEventStore.authorizationStatus(for: type) {
        case .fullAccess: return .granted
        case .notDetermined: return .notAsked
        default: return .needed(type == .event ? .calendars : .reminders)
        }
    }

    /// Full Disk Access cannot be asked for: only the person can add MacBridge in System Settings.
    private static func fullDisk(_ path: () throws -> String) -> State {
        guard let p = try? path() else { return .needed(.fullDisk) }
        if FileManager.default.fileExists(atPath: p) {
            let fd = open(p, O_RDONLY)
            if fd >= 0 { close(fd); return .granted }
            return errno == EPERM || errno == EACCES ? .needed(.fullDisk) : .granted
        }
        // The file is missing: either the app was never used, or its folder is protected.
        let dir = (p as NSString).deletingLastPathComponent
        if (try? FileManager.default.contentsOfDirectory(atPath: dir)) == nil,
           FileManager.default.fileExists(atPath: dir) { return .needed(.fullDisk) }
        return .granted
    }

    /// Automation (Apple Events) permission for one app. Without `ask`, never shows a prompt.
    private static func automation(_ bundleID: String, name: String, ask: Bool) -> State {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        guard let desc = target.aeDesc else { return .notAsked }
        let status = AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask)
        switch status {
        case noErr: return .granted
        case OSStatus(errAEEventWouldRequireUserConsent): return .notAsked
        case OSStatus(errAEEventNotPermitted): return .needed(.automation(name))
        default: return .notAsked // e.g. the app is not running: macOS asks on first use
        }
    }
}
