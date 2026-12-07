import Foundation
import Contacts

enum CT {
    static let store = CNContactStore()

    static func ensureAccess() throws {
        let hint = "System Settings → Privacy & Security → Contacts (Gizlilik ve Güvenlik → Kişiler): turn on MacBridge."
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized: return
        case .notDetermined:
            let sem = DispatchSemaphore(value: 0)
            var granted = false
            store.requestAccess(for: .contacts) { g, _ in granted = g; sem.signal() }
            if sem.wait(timeout: .now() + 120) == .timedOut { throw BridgeError("macOS did not answer the Contacts permission request. \(hint)") }
            if !granted { throw BridgeError("Contacts access was not granted. \(hint)") }
        case .denied: throw BridgeError("Contacts access is turned off for MacBridge. \(hint)")
        case .restricted: throw BridgeError("Contacts access is restricted on this Mac. \(hint)")
        @unknown default: throw BridgeError("Contacts access status is unknown. \(hint)")
        }
    }

    static let keys: [CNKeyDescriptor] = [
        CNContactIdentifierKey, CNContactGivenNameKey, CNContactFamilyNameKey, CNContactMiddleNameKey, CNContactNicknameKey,
        CNContactOrganizationNameKey, CNContactJobTitleKey, CNContactDepartmentNameKey,
        CNContactPhoneNumbersKey, CNContactEmailAddressesKey, CNContactPostalAddressesKey,
        CNContactBirthdayKey, CNContactUrlAddressesKey, CNContactSocialProfilesKey, CNContactInstantMessageAddressesKey,
        CNContactDatesKey, CNContactTypeKey,
    ].map { $0 as CNKeyDescriptor } + [CNContactFormatter.descriptorForRequiredKeys(for: .fullName)]

    static func all() throws -> [CNContact] {
        var out: [CNContact] = []
        let req = CNContactFetchRequest(keysToFetch: keys)
        req.sortOrder = .userDefault
        try store.enumerateContacts(with: req) { c, _ in out.append(c) }
        return out
    }

    static func name(_ c: CNContact) -> String {
        if let n = CNContactFormatter.string(from: c, style: .fullName), !n.isEmpty { return n }
        return c.organizationName
    }

    static func label(_ l: String?) -> String {
        guard let l else { return "" }
        return CNLabeledValue<NSString>.localizedString(forLabel: l)
    }

    /// Digits only, last 10 digits (so +90 532… and 0532… match).
    static func phoneKey(_ s: String) -> String? {
        let digits = s.filter(\.isNumber)
        guard digits.count >= 7 else { return nil }
        return String(digits.suffix(10))
    }
}

/// Turns phone numbers and e-mail addresses into contact names, for Messages, Mail and Phone results.
/// Without Contacts permission it simply returns nil.
enum ContactNames {
    nonisolated(unsafe) private static var phones: [String: String]?
    nonisolated(unsafe) private static var emails: [String: String] = [:]

    private static func load() {
        guard phones == nil else { return }
        phones = [:]
        guard CNContactStore.authorizationStatus(for: .contacts) == .authorized,
              let all = try? CT.all() else { return }
        for c in all {
            let n = CT.name(c)
            guard !n.isEmpty else { continue }
            for p in c.phoneNumbers { if let k = CT.phoneKey(p.value.stringValue) { phones![k] = n } }
            for e in c.emailAddresses { emails[(e.value as String).lowercased()] = n }
        }
    }

    static func name(for handle: String) -> String? {
        load()
        if handle.contains("@") { return emails[handle.lowercased()] }
        return CT.phoneKey(handle).flatMap { phones?[$0] }
    }

    /// Handles (numbers/e-mails) that belong to contacts whose name contains `query`.
    static func handles(matching query: String) -> [String] {
        load()
        let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let ps = (phones ?? [:]).filter { $0.value.range(of: query, options: opts) != nil }.map(\.key)
        let es = emails.filter { $0.value.range(of: query, options: opts) != nil }.map(\.key)
        return ps + es
    }
}

enum ContactsTools {
    static let tools: [Tool] = [
        Tool("contacts_search",
             "Find contacts by name, company, phone number or e-mail (case- and accent-insensitive). With no query, lists contacts.",
             properties: [
                "query": str("Text to look for. Phone numbers match on digits, so 0532 123 45 67 finds +90 532 123 4567."),
                "group": str("Only contacts in this group (name)."),
                "limit": int("Most results (default 25)."),
             ]) { a in
            try CT.ensureAccess()
            var list = try CT.all()
            if let g = a.string("group") {
                let groups = try CT.store.groups(matching: nil).filter { $0.name.compare(g, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
                guard let group = groups.first else { throw BridgeError("No contact group called \"\(g)\".") }
                let ids = Set(try CT.store.unifiedContacts(matching: CNContact.predicateForContactsInGroup(withIdentifier: group.identifier), keysToFetch: [CNContactIdentifierKey as CNKeyDescriptor]).map(\.identifier))
                list = list.filter { ids.contains($0.identifier) }
            }
            if let q = a.string("query") {
                let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
                let qDigits = q.filter(\.isNumber)
                list = list.filter { c in
                    let texts = [CT.name(c), c.nickname, c.organizationName, c.jobTitle] + c.emailAddresses.map { $0.value as String }
                    if texts.contains(where: { $0.range(of: q, options: opts, locale: Locale(identifier: "tr_TR")) != nil }) { return true }
                    if qDigits.count >= 4 {
                        let tail = String(qDigits.suffix(10).drop(while: { $0 == "0" }))
                        return c.phoneNumbers.contains { $0.value.stringValue.filter(\.isNumber).contains(tail) }
                    }
                    return false
                }
            }
            let limit = a.int("limit") ?? 25
            return ["count": list.count, "truncated": list.count > limit, "contacts": list.prefix(limit).map { summary($0) }] as JSON
        },

        Tool("contacts_get",
             "Get all details of a contact: phones, e-mails, addresses, birthday, company, links, related people.",
             properties: ["id": str("Contact id (from contacts_search).")], required: ["id"]) { a in
            try CT.ensureAccess()
            return detail(try fetch(a.requireString("id")))
        },

        Tool("contacts_list_groups",
             "List contact groups with how many contacts each has.") { _ in
            try CT.ensureAccess()
            return try CT.store.groups(matching: nil).map { g -> JSON in
                let n = (try? CT.store.unifiedContacts(matching: CNContact.predicateForContactsInGroup(withIdentifier: g.identifier), keysToFetch: [CNContactIdentifierKey as CNKeyDescriptor]).count) ?? 0
                return ["id": g.identifier, "name": g.name, "count": n]
            }
        },

        Tool("contacts_create",
             "Create a contact.",
             writes: true,
             properties: [
                "given_name": str("First name."),
                "family_name": str("Last name."),
                "organization": str("Company."),
                "job_title": str("Job title."),
                "phones": labeledSchema("Phone numbers"),
                "emails": labeledSchema("E-mail addresses"),
                "birthday": str("Birthday: 1990-05-17, or --05-17 without a year."),
                "group": str("Also add the contact to this group (name)."),
             ]) { a in
            try CT.ensureAccess()
            guard a.string("given_name") != nil || a.string("family_name") != nil || a.string("organization") != nil else {
                throw BridgeError("Give at least a name or a company.")
            }
            let c = CNMutableContact()
            try apply(a, to: c)
            let save = CNSaveRequest()
            save.add(c, toContainerWithIdentifier: nil)
            if let g = a.string("group") {
                guard let group = try CT.store.groups(matching: nil).first(where: { $0.name.compare(g, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) else {
                    throw BridgeError("No contact group called \"\(g)\".")
                }
                save.addMember(c, to: group)
            }
            do { try CT.store.execute(save) } catch { throw BridgeError("Contacts could not save: \(error.localizedDescription)") }
            return ["created": detail(try fetch(c.identifier))] as JSON
        },

        Tool("contacts_update",
             "Change a contact. Name, company, job title and birthday are replaced; phones and e-mails you pass are added (existing ones are kept).",
             writes: true,
             properties: [
                "id": str("Contact id."),
                "given_name": str("New first name."),
                "family_name": str("New last name."),
                "organization": str("New company."),
                "job_title": str("New job title."),
                "add_phones": labeledSchema("Phone numbers to add"),
                "add_emails": labeledSchema("E-mail addresses to add"),
                "birthday": str("Birthday: 1990-05-17, or --05-17 without a year."),
             ], required: ["id"]) { a in
            try CT.ensureAccess()
            guard let c = try fetch(a.requireString("id")).mutableCopy() as? CNMutableContact else { throw BridgeError("Could not edit this contact.") }
            var b = a
            b["phones"] = a["add_phones"]
            b["emails"] = a["add_emails"]
            try apply(b, to: c)
            let save = CNSaveRequest()
            save.update(c)
            do { try CT.store.execute(save) } catch { throw BridgeError("Contacts could not save: \(error.localizedDescription)") }
            return ["updated": detail(try fetch(c.identifier))] as JSON
        },
    ]

    static func labeledSchema(_ d: String) -> JSON {
        ["type": "array", "description": "\(d): [{\"value\": \"…\", \"label\": \"mobile|home|work|other\"}] or plain strings.",
         "items": ["anyOf": [["type": "string"], ["type": "object", "properties": ["value": ["type": "string"], "label": ["type": "string"]], "required": ["value"]]]]]
    }

    static func fetch(_ id: String) throws -> CNContact {
        do { return try CT.store.unifiedContact(withIdentifier: id, keysToFetch: CT.keys) }
        catch { throw BridgeError("No contact with id \"\(id)\". Get ids from contacts_search.") }
    }

    static func labelConst(_ s: String?, phone: Bool) -> String {
        switch s?.lowercased() {
        case "mobile", "cep", "cell": return CNLabelPhoneNumberMobile
        case "iphone": return CNLabelPhoneNumberiPhone
        case "home", "ev": return CNLabelHome
        case "work", "iş", "is": return CNLabelWork
        case "main": return CNLabelPhoneNumberMain
        case nil, "": return phone ? CNLabelPhoneNumberMobile : CNLabelHome
        default: return CNLabelOther
        }
    }

    static func labeled(_ v: Any?) -> [(String, String?)] {
        guard let arr = v as? [Any] else { return [] }
        return arr.compactMap { x in
            if let s = x as? String { return (s, nil) }
            if let d = x as? JSON, let val = d.string("value") { return (val, d.string("label")) }
            return nil
        }
    }

    static func apply(_ a: JSON, to c: CNMutableContact) throws {
        if let v = a.string("given_name") { c.givenName = v }
        if let v = a.string("family_name") { c.familyName = v }
        if let v = a.string("organization") { c.organizationName = v }
        if let v = a.string("job_title") { c.jobTitle = v }
        for (v, l) in labeled(a["phones"]) {
            c.phoneNumbers.append(CNLabeledValue(label: labelConst(l, phone: true), value: CNPhoneNumber(stringValue: v)))
        }
        for (v, l) in labeled(a["emails"]) {
            guard v.contains("@") else { throw BridgeError("\"\(v)\" is not an e-mail address.") }
            c.emailAddresses.append(CNLabeledValue(label: labelConst(l, phone: false), value: v as NSString))
        }
        if let b = a.string("birthday") {
            let parts = b.split(separator: "-").compactMap { Int($0) }
            var dc = DateComponents()
            if b.hasPrefix("--"), parts.count == 2 { dc.month = parts[0]; dc.day = parts[1] }
            else if parts.count == 3 { dc.year = parts[0]; dc.month = parts[1]; dc.day = parts[2] }
            else { throw BridgeError("Birthday must look like 1990-05-17 or --05-17.") }
            c.birthday = dc
        }
    }

    static func summary(_ c: CNContact) -> JSON {
        var j: JSON = ["id": c.identifier, "name": CT.name(c)]
        if !c.organizationName.isEmpty && c.organizationName != CT.name(c) { j["organization"] = c.organizationName }
        if !c.phoneNumbers.isEmpty { j["phones"] = c.phoneNumbers.map { $0.value.stringValue } }
        if !c.emailAddresses.isEmpty { j["emails"] = c.emailAddresses.map { $0.value as String } }
        return j
    }

    static func detail(_ c: CNContact) -> JSON {
        var j: JSON = ["id": c.identifier, "name": CT.name(c), "type": c.contactType == .organization ? "organization" : "person"]
        func put(_ k: String, _ v: String) { if !v.isEmpty { j[k] = v } }
        put("given_name", c.givenName); put("middle_name", c.middleName); put("family_name", c.familyName); put("nickname", c.nickname)
        put("organization", c.organizationName); put("department", c.departmentName); put("job_title", c.jobTitle)
        if !c.phoneNumbers.isEmpty { j["phones"] = c.phoneNumbers.map { ["label": CT.label($0.label), "value": $0.value.stringValue] } }
        if !c.emailAddresses.isEmpty { j["emails"] = c.emailAddresses.map { ["label": CT.label($0.label), "value": $0.value as String] } }
        if !c.postalAddresses.isEmpty {
            j["addresses"] = c.postalAddresses.map { ["label": CT.label($0.label), "value": CNPostalAddressFormatter.string(from: $0.value, style: .mailingAddress).replacingOccurrences(of: "\n", with: ", ")] }
        }
        if let b = c.birthday {
            j["birthday"] = b.year.map { String(format: "%04d-%02d-%02d", $0, b.month ?? 0, b.day ?? 0) } ?? String(format: "--%02d-%02d", b.month ?? 0, b.day ?? 0)
        }
        if !c.urlAddresses.isEmpty { j["urls"] = c.urlAddresses.map { $0.value as String } }
        if !c.socialProfiles.isEmpty { j["social"] = c.socialProfiles.map { ["service": $0.value.service, "username": $0.value.username] } }
        if !c.instantMessageAddresses.isEmpty { j["messaging"] = c.instantMessageAddresses.map { ["service": $0.value.service, "username": $0.value.username] } }
        if !c.dates.isEmpty {
            j["dates"] = c.dates.map { d -> JSON in
                let v = d.value as DateComponents
                return ["label": CT.label(d.label), "date": v.year.map { String(format: "%04d-%02d-%02d", $0, v.month ?? 0, v.day ?? 0) } ?? String(format: "--%02d-%02d", v.month ?? 0, v.day ?? 0)]
            }
        }
        return j
    }
}
