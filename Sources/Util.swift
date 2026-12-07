import Foundation

typealias JSON = [String: Any]

/// An error whose message is shown to the user/model as is.
struct BridgeError: Error, CustomStringConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var description: String { message }
}

/// Settings paths, written in Turkish and English so the hint is clear in both languages.
enum PermissionHint {
    static let calendars = "System Settings → Privacy & Security → Calendars (Gizlilik ve Güvenlik → Takvimler): turn on MacBridge and choose \"Full Access\"."
    static let reminders = "System Settings → Privacy & Security → Reminders (Gizlilik ve Güvenlik → Anımsatıcılar): turn on MacBridge."
    static let automationNotes = "System Settings → Privacy & Security → Automation (Gizlilik ve Güvenlik → Otomasyon): under MacBridge, turn on \"Notes\"."
    static let fullDisk = "System Settings → Privacy & Security → Full Disk Access (Gizlilik ve Güvenlik → Tam Disk Erişimi): click +, add ~/mac-bridge/build/MacBridge.app and turn it on. Then restart Claude."
    static let automationShortcuts = "System Settings → Privacy & Security → Automation (Gizlilik ve Güvenlik → Otomasyon): under MacBridge, turn on \"Shortcuts Events\"."
}

// MARK: - Arguments

extension Dictionary where Key == String, Value == Any {
    func string(_ key: String) -> String? {
        if let s = self[key] as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : s
        }
        if let n = self[key] as? NSNumber { return n.stringValue }
        return nil
    }
    func requireString(_ key: String) throws -> String {
        guard let s = string(key) else { throw BridgeError("Missing required argument \"\(key)\".") }
        return s
    }
    func int(_ key: String) -> Int? {
        if let n = self[key] as? NSNumber { return n.intValue }
        if let s = self[key] as? String { return Int(s) }
        return nil
    }
    func bool(_ key: String) -> Bool? {
        if let b = self[key] as? Bool { return b }
        if let n = self[key] as? NSNumber { return n.boolValue }
        if let s = (self[key] as? String)?.lowercased() {
            if ["true", "1", "yes"].contains(s) { return true }
            if ["false", "0", "no"].contains(s) { return false }
        }
        return nil
    }
    func stringArray(_ key: String) -> [String]? {
        if let a = self[key] as? [Any] { return a.compactMap { $0 as? String } }
        if let s = string(key) { return [s] }
        return nil
    }
    func has(_ key: String) -> Bool { self[key] != nil && !(self[key] is NSNull) }
}

// MARK: - Dates (always local time zone, ISO 8601 with offset)

enum Dates {
    static var tz: TimeZone { TimeZone.current }
    static var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz
        return c
    }

    private static let isoOut: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = TimeZone.current
        return f
    }()

    static func iso(_ d: Date?) -> Any {
        guard let d else { return NSNull() }
        return isoOut.string(from: d)
    }

    static func day(_ d: Date?) -> Any {
        guard let d else { return NSNull() }
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    struct Parsed { let date: Date; let hasTime: Bool }

    /// Accepts: 2026-12-07, 2026-12-07T14:30, 2026-12-07 14:30:00, full ISO 8601 with Z or offset,
    /// and the words today / tomorrow / yesterday (bugün / yarın / dün). Values without an offset are local time.
    static func parse(_ raw: String) throws -> Parsed {
        let s = raw.trimmingCharacters(in: .whitespaces)
        let lower = s.lowercased()
        let startToday = cal.startOfDay(for: Date())
        switch lower {
        case "today", "bugün", "bugun": return Parsed(date: startToday, hasTime: false)
        case "tomorrow", "yarın", "yarin": return Parsed(date: cal.date(byAdding: .day, value: 1, to: startToday)!, hasTime: false)
        case "yesterday", "dün", "dun": return Parsed(date: cal.date(byAdding: .day, value: -1, to: startToday)!, hasTime: false)
        case "now", "şimdi", "simdi": return Parsed(date: Date(), hasTime: true)
        default: break
        }
        // With explicit offset or Z.
        for opts: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds]] {
            let f = ISO8601DateFormatter()
            f.formatOptions = opts
            if let d = f.date(from: s) { return Parsed(date: d, hasTime: true) }
        }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = tz
        df.calendar = cal
        for fmt in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"] {
            df.dateFormat = fmt
            if let d = df.date(from: s) { return Parsed(date: d, hasTime: true) }
        }
        df.dateFormat = "yyyy-MM-dd"
        if let d = df.date(from: s) { return Parsed(date: d, hasTime: false) }
        throw BridgeError("Could not read the date \"\(raw)\". Use ISO format, e.g. 2026-12-07 or 2026-12-07T14:30 (local time, \(tz.identifier)).")
    }

    /// A range start: date-only values mean the start of that day.
    static func start(_ s: String) throws -> Date { try parse(s).date }

    /// A range end: date-only values mean the end of that day (inclusive).
    static func end(_ s: String) throws -> Date {
        let p = try parse(s)
        if p.hasTime { return p.date }
        return cal.date(byAdding: DateComponents(day: 1, second: -1), to: p.date)!
    }
}

// MARK: - Output

func jsonText(_ value: Any) -> String {
    let opts: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    if JSONSerialization.isValidJSONObject(value),
       let data = try? JSONSerialization.data(withJSONObject: value, options: opts),
       let s = String(data: data, encoding: .utf8) {
        return s
    }
    if let s = value as? String { return s }
    return String(describing: value)
}

func log(_ message: String) {
    FileHandle.standardError.write(("[mac-bridge] " + message + "\n").data(using: .utf8)!)
}

/// Runs a command and returns (status, stdout, stderr).
@discardableResult
func runProcess(_ path: String, _ args: [String], input: Data? = nil, timeout: TimeInterval = 60) throws -> (Int32, String, String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let out = Pipe(), err = Pipe()
    p.standardOutput = out
    p.standardError = err
    if let input {
        let inPipe = Pipe()
        p.standardInput = inPipe
        try p.run()
        inPipe.fileHandleForWriting.write(input)
        try? inPipe.fileHandleForWriting.close()
    } else {
        p.standardInput = FileHandle.nullDevice
        try p.run()
    }
    var outData = Data(), errData = Data()
    let group = DispatchGroup()
    group.enter(); DispatchQueue.global().async { outData = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
    group.enter(); DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
    if group.wait(timeout: .now() + timeout) == .timedOut {
        p.terminate()
        throw BridgeError("\(URL(fileURLWithPath: path).lastPathComponent) did not finish within \(Int(timeout)) seconds.")
    }
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: outData, as: UTF8.self), String(decoding: errData, as: UTF8.self))
}
