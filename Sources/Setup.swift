import Foundation
import EventKit

/// `mac-bridge setup`: asks macOS for each permission (so the dialogs appear once, up front) and reports what is missing.
enum Setup {
    static func run() {
        print("mac-bridge setup — macOS \(ProcessInfo.processInfo.operatingSystemVersionString), time zone \(TimeZone.current.identifier)")
        print("App: \(Bundle.main.bundlePath)\n")

        check("Calendar (Takvimler)") {
            try EK.ensureAccess(.event)
            return "\(EK.store.calendars(for: .event).count) calendars"
        }
        check("Reminders (Anımsatıcılar)") {
            try EK.ensureAccess(.reminder)
            return "\(EK.store.calendars(for: .reminder).count) lists"
        }
        check("Notes — Automation (Otomasyon → Notlar)") {
            let r = try NotesTools.runJXA("const N = Application('Notes'); return N.accounts.name();", [:])
            return "accounts: \((r as? [String])?.joined(separator: ", ") ?? "?")"
        }
        check("Contacts (Kişiler)") {
            try CT.ensureAccess()
            return "\(try CT.all().count) contacts"
        }
        check("Messages — Full Disk Access (reading)") {
            let n = try MessagesTools.db().query("SELECT COUNT(*) AS n FROM chat").first?["n"] as? Int ?? 0
            return "\(n) chats"
        }
        check("Mail — Full Disk Access (reading)") {
            let n = try MailTools.db().query("SELECT COUNT(*) AS n FROM messages").first?["n"] as? Int ?? 0
            return "\(n) messages in \(try MailTools.accountsInfo().count) accounts"
        }
        check("Phone — call history, Full Disk Access") {
            let n = try SnapshotStore.shared.open(PhoneTools.dbPath, what: "Call History").query("SELECT COUNT(*) AS n FROM ZCALLRECORD").first?["n"] as? Int ?? 0
            return "\(n) calls"
        }
        check("Shortcuts") {
            return "\(try ShortcutsTools.listing([]).count) shortcuts"
        }
        print("ℹ️  Sending messages / e-mails asks for Automation → Messages / Mail the first time it is used.")
        check("Journal — Full Disk Access (Tam Disk Erişimi)") {
            let s = try JournalStore.shared.locate()
            return "store found: \(s.lastPathComponent)"
        }
        print("\nRead-only mode: \(Registry.readOnly ? "ON" : "off") (MAC_BRIDGE_READONLY=1 turns it on)")
    }

    static func check(_ name: String, _ body: () throws -> String) {
        do {
            let detail = try body()
            print("✅ \(name): \(detail)")
        } catch {
            print("❌ \(name): \((error as? BridgeError)?.message ?? "\(error)")")
        }
    }
}
