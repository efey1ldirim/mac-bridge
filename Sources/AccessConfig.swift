import Foundation

/// The Apple apps MacBridge can connect to Claude. Each tool belongs to one app (by its name prefix).
enum BridgeApp: String, CaseIterable, Identifiable {
    case notes, reminders, calendar, journal, contacts, messages, mail, phone, shortcuts

    var id: String { rawValue }

    var name: String {
        switch self {
        case .notes: return String(localized: "Notes")
        case .reminders: return String(localized: "Reminders")
        case .calendar: return String(localized: "Calendar")
        case .journal: return String(localized: "Journal")
        case .contacts: return String(localized: "Contacts")
        case .messages: return String(localized: "Messages")
        case .mail: return String(localized: "Mail")
        case .phone: return String(localized: "Phone")
        case .shortcuts: return String(localized: "Shortcuts")
        }
    }

    /// Bundle identifiers tried in order for the app's icon.
    var bundleIDs: [String] {
        switch self {
        case .notes: return ["com.apple.Notes"]
        case .reminders: return ["com.apple.reminders"]
        case .calendar: return ["com.apple.iCal"]
        case .journal: return ["com.apple.journal"]
        case .contacts: return ["com.apple.AddressBook"]
        case .messages: return ["com.apple.MobileSMS"]
        case .mail: return ["com.apple.mail"]
        case .phone: return ["com.apple.mobilephone", "com.apple.FaceTime"]
        case .shortcuts: return ["com.apple.shortcuts"]
        }
    }

    /// A very short description for the app's card. All text is English in code and translated in
    /// Resources/<language>.lproj/Localizable.strings; the app shows the Mac's language when it has it.
    var tagline: String {
        switch self {
        case .notes: return String(localized: "Your notes and folders")
        case .reminders: return String(localized: "Lists and reminders")
        case .calendar: return String(localized: "Calendars and events")
        case .journal: return String(localized: "Your journal entries")
        case .contacts: return String(localized: "Contacts and groups")
        case .messages: return String(localized: "iMessage and SMS conversations")
        case .mail: return String(localized: "All your email accounts")
        case .phone: return String(localized: "Call history and calls")
        case .shortcuts: return String(localized: "Your shortcuts")
        }
    }

    /// What reading lets Claude do, as one sentence (the Okuma checkbox tooltip).
    var readSummary: String {
        switch self {
        case .notes: return String(localized: "Claude can see and search your folders and notes.")
        case .reminders: return String(localized: "Claude can see your lists and reminders.")
        case .calendar: return String(localized: "Claude can see your calendars and events.")
        case .journal: return String(localized: "Claude can see and search your entries.")
        case .contacts: return String(localized: "Claude can see and search your contacts and groups.")
        case .messages: return String(localized: "Claude can see and search your conversations and messages.")
        case .mail: return String(localized: "Claude can see and search your accounts and emails.")
        case .phone: return String(localized: "Claude can see your call history.")
        case .shortcuts: return String(localized: "Claude can see the list of your shortcuts.")
        }
    }

    /// What writing lets Claude do, as one sentence; nil when the app has no write tools.
    var writeSummary: String? {
        switch self {
        case .notes: return String(localized: "Claude can create notes and add to them.")
        case .reminders: return String(localized: "Claude can add, edit and complete reminders.")
        case .calendar: return String(localized: "Claude can add and edit events.")
        case .journal: return nil
        case .contacts: return String(localized: "Claude can add and edit contacts.")
        case .messages: return String(localized: "Claude can send messages.")
        case .mail: return String(localized: "Claude can create drafts and send email.")
        case .phone: return String(localized: "Claude can start calls.")
        case .shortcuts: return String(localized: "Claude can run shortcuts.")
        }
    }

    var hasWrite: Bool { writeSummary != nil }

    static func of(tool name: String) -> BridgeApp? {
        guard let prefix = name.split(separator: "_").first else { return nil }
        return BridgeApp(rawValue: String(prefix))
    }
}

/// Which apps are connected, and whether Claude may read and/or write in each.
/// Stored in ~/Library/Application Support/MacBridge/access.json; edited by the MacBridge window.
/// Nothing is connected until the person connects it.
struct AccessConfig: Codable, Equatable {
    struct Access: Codable, Equatable {
        var read = false
        var write = false
        var connected: Bool { read || write }
    }

    var apps: [String: Access] = [:]

    subscript(app: BridgeApp) -> Access {
        get { apps[app.rawValue] ?? Access() }
        set { apps[app.rawValue] = newValue }
    }

    func allows(_ app: BridgeApp, write: Bool) -> Bool {
        write ? self[app].write : self[app].read
    }

    // MARK: Storage

    static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacBridge", isDirectory: true)
            .appendingPathComponent("access.json")
    }

    nonisolated(unsafe) private static var cache: (date: Date?, config: AccessConfig)?
    private static let lock = NSLock()

    static func modificationDate() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
    }

    /// The current settings; re-read whenever the file changes.
    static func current() -> AccessConfig {
        lock.lock(); defer { lock.unlock() }
        let date = modificationDate()
        if let cache, cache.date == date { return cache.config }
        var config = AccessConfig()
        if let data = try? Data(contentsOf: fileURL), let decoded = try? JSONDecoder().decode(AccessConfig.self, from: data) {
            config = decoded
        }
        for app in BridgeApp.allCases where !app.hasWrite { config[app].write = false }
        cache = (date, config)
        return config
    }

    func save() throws {
        let url = AccessConfig.fileURL
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}
