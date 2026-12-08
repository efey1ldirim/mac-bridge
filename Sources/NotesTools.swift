import Foundation

/// Apple Notes through JavaScript for Automation, run by a child osascript (the Automation permission stays MacBridge's).
/// Note properties are read in bulk (one Apple Event per property per folder), which keeps it fast for large libraries.
enum NotesTools {
    static let tools: [Tool] = [
        Tool("notes_list_folders",
             "List Notes accounts and their folders (id, name, path, number of notes).") { _ in
            try runJXA(common + #"""
            const out = Notes.accounts().map(acc => ({
              account: acc.name(), account_id: acc.id(),
              default_folder: (() => { try { return acc.defaultFolder().id(); } catch (e) { return null; } })(),
              folders: allFolders(acc).map(x => ({ id: x.id, name: x.name, path: x.path, note_count: x.f.notes.length }))
            }));
            return out;
            """#, [:])
        },

        Tool("notes_list_recent",
             "List the most recently changed notes (newest first), optionally only in one folder or account.",
             properties: [
                "folder": str("Folder name, path (Account/Folder/Sub) or id."),
                "account": str("Account name (e.g. iCloud)."),
                "limit": int("How many notes (default 20)."),
                "since": str("Only notes changed on or after this date. " + dateHint),
             ]) { a in
            var args = a
            if let s = a.string("since") { args["since_ms"] = try Dates.start(s).timeIntervalSince1970 * 1000 }
            return try convertDates(runJXA(common + #"""
            const folders = pickFolders(A.folder, A.account);
            let rows = [];
            for (const x of folders) {
              const ns = x.f.notes;
              const ids = ns.id(); if (!ids.length) continue;
              const names = ns.name(), mods = ns.modificationDate(), cre = ns.creationDate(), locked = ns.passwordProtected();
              for (let i = 0; i < ids.length; i++) rows.push({ id: ids[i], title: names[i], folder: x.path, modified: mods[i].getTime(), created: cre[i].getTime(), locked: locked[i] });
            }
            if (A.since_ms) rows = rows.filter(r => r.modified >= A.since_ms);
            rows.sort((p, q) => q.modified - p.modified);
            return { total: rows.length, notes: rows.slice(0, A.limit || 20) };
            """#, args))
        },

        Tool("notes_search",
             "Search notes by text in the title and/or the body. Returns matching notes, newest first, with a short excerpt around the match.",
             properties: [
                "query": str("Text to look for (case-insensitive)."),
                "in": str("title, body or both (default both).", enum: ["title", "body", "both"]),
                "folder": str("Only this folder (name, path or id)."),
                "account": str("Only this account."),
                "limit": int("Most results (default 20)."),
             ], required: ["query"]) { a in
            try convertDates(runJXA(common + #"""
            const q = A.query, where = A.in || 'both';
            const lq = q.toLocaleLowerCase('tr');
            const folders = pickFolders(A.folder, A.account);
            let rows = [];
            for (const x of folders) {
              let clause;
              if (where === 'title') clause = { name: { _contains: q } };
              else if (where === 'body') clause = { plaintext: { _contains: q } };
              else clause = { _or: [{ name: { _contains: q } }, { plaintext: { _contains: q } }] };
              const m = x.f.notes.whose(clause);
              const ids = m.id(); if (!ids.length) continue;
              const names = m.name(), mods = m.modificationDate();
              for (let i = 0; i < ids.length; i++) rows.push({ id: ids[i], title: names[i], folder: x.path, modified: mods[i].getTime() });
            }
            rows.sort((p, q2) => q2.modified - p.modified);
            const total = rows.length;
            rows = rows.slice(0, A.limit || 20);
            for (const r of rows) {
              const n = Notes.notes.byId(r.id);
              let text = '';
              try { text = n.passwordProtected() ? '' : n.plaintext(); } catch (e) {}
              const at = text.toLocaleLowerCase('tr').indexOf(lq);
              r.match_in = (r.title.toLocaleLowerCase('tr').includes(lq) ? ['title'] : []).concat(at >= 0 ? ['body'] : []);
              const from = Math.max(0, at - 80);
              r.excerpt = at >= 0 ? (from > 0 ? '…' : '') + text.substr(from, 240).replace(/\s+/g, ' ') + '…' : text.substr(0, 160).replace(/\s+/g, ' ');
            }
            return { query: q, total: total, notes: rows };
            """#, a))
        },

        Tool("notes_read",
             "Read the full text of a note.",
             properties: [
                "id": str("Note id (from notes_list_recent or notes_search)."),
                "format": str("text (default) or html.", enum: ["text", "html"]),
             ], required: ["id"]) { a in
            try convertDates(runJXA(common + #"""
            const n = Notes.notes.byId(A.id);
            let title;
            try { title = n.name(); } catch (e) { throw new Error('No note with id ' + A.id + '. Get ids from notes_list_recent or notes_search.'); }
            const c = n.container();
            const r = { id: A.id, title: title, folder: folderPath(c), created: n.creationDate().getTime(), modified: n.modificationDate().getTime(), locked: n.passwordProtected() };
            if (r.locked) { r.text = null; r.note = 'This note is locked with a password; its text cannot be read by scripts.'; return r; }
            if (A.format === 'html') r.html = n.body(); else r.text = n.plaintext();
            try { const att = n.attachments.name(); if (att.length) r.attachments = att; } catch (e) {}
            try { r.shared = n.shared(); } catch (e) {}
            return r;
            """#, a))
        },

        Tool("notes_create",
             "Create a new note. The title becomes the note's first line.",
             writes: true,
             properties: [
                "title": str("Note title."),
                "body": str("Note text (plain text; line breaks are kept)."),
                "folder": str("Folder name, path or id. Default: the default folder of the default account."),
                "account": str("Account name, when the folder name exists in more than one account."),
             ], required: ["title"]) { a in
            var args = a
            args["html"] = "<div><h1>\(htmlEscape(try a.requireString("title")))</h1></div>" + html(a.string("body") ?? "")
            return try convertDates(runJXA(common + #"""
            let folder;
            if (A.folder) { const fs = pickFolders(A.folder, A.account); folder = fs[0].f; }
            else if (A.account) { folder = Notes.accounts.byName(A.account).defaultFolder(); }
            else { folder = Notes.defaultAccount().defaultFolder(); }
            const n = Notes.make({ new: 'note', at: folder, withProperties: { body: A.html } });
            return { created: { id: n.id(), title: n.name(), folder: folderPath(folder), created: n.creationDate().getTime() } };
            """#, args))
        },

        Tool("notes_append",
             "Add text to the end of an existing note.",
             writes: true,
             properties: [
                "id": str("Note id."),
                "text": str("Text to add (plain text; line breaks are kept)."),
             ], required: ["id", "text"]) { a in
            var args = a
            args["html"] = html(try a.requireString("text"))
            return try convertDates(runJXA(common + #"""
            const n = Notes.notes.byId(A.id);
            try { n.name(); } catch (e) { throw new Error('No note with id ' + A.id + '.'); }
            if (n.passwordProtected()) throw new Error('This note is locked with a password; scripts cannot change it.');
            n.body = n.body() + A.html;
            return { updated: { id: A.id, title: n.name(), modified: n.modificationDate().getTime() } };
            """#, args))
        },
    ]

    // MARK: - JXA plumbing

    /// Shared helpers. `A` holds the tool arguments.
    static let common = #"""
    const Notes = Application('Notes');
    const DELETED = ['Recently Deleted', 'Son Silinenler'];
    function folderPath(f) {
      const parts = [];
      let cur = f;
      for (let i = 0; i < 12; i++) {
        let name; try { name = cur.name(); } catch (e) { break; }
        parts.unshift(name);
        let up; try { up = cur.container(); } catch (e) { break; }
        if (!up) break;
        let cls; try { cls = up.class(); } catch (e) { cls = ''; }
        if (cls === 'account') { parts.unshift(up.name()); break; }
        cur = up;
      }
      return parts.join('/');
    }
    function allFolders(acc) {
      const out = [], seen = {};
      const walk = (list) => {
        for (const f of list) {
          const id = f.id();
          if (seen[id]) continue;
          seen[id] = 1;
          const name = f.name();
          out.push({ f: f, id: id, name: name, path: folderPath(f), deleted: DELETED.includes(name) });
          try { walk(f.folders()); } catch (e) {}
        }
      };
      walk(acc.folders());
      return out;
    }
    function pickFolders(folder, account) {
      let accs = Notes.accounts();
      if (account) {
        accs = accs.filter(a => a.name().toLowerCase() === account.toLowerCase());
        if (!accs.length) throw new Error('No Notes account called "' + account + '". Accounts: ' + Notes.accounts.name().join(', '));
      }
      let all = [];
      for (const a of accs) all = all.concat(allFolders(a));
      if (!folder) return all.filter(x => !x.deleted);
      const lf = folder.toLowerCase();
      let hit = all.filter(x => x.id === folder);
      if (!hit.length) hit = all.filter(x => x.path.toLowerCase() === lf || x.path.toLowerCase().endsWith('/' + lf));
      if (!hit.length) hit = all.filter(x => x.name.toLowerCase() === lf);
      if (!hit.length) throw new Error('No Notes folder called "' + folder + '". Folders: ' + all.filter(x => !x.deleted).map(x => x.path).join(', '));
      return hit;
    }
    """#

    static func runJXA(_ body: String, _ args: JSON) throws -> Any {
        try JXA.run(body, args, app: "Notes")
    }

    /// The scripts return times as milliseconds since 1970; turn them into local ISO dates.
    static func convertDates(_ v: Any) -> Any {
        let keys: Set<String> = ["modified", "created"]
        func walk(_ x: Any) -> Any {
            if let d = x as? JSON {
                var o: JSON = [:]
                for (k, val) in d {
                    if keys.contains(k), let ms = val as? NSNumber { o[k] = Dates.iso(Date(timeIntervalSince1970: ms.doubleValue / 1000)) }
                    else { o[k] = walk(val) }
                }
                return o
            }
            if let a = x as? [Any] { return a.map(walk) }
            return x
        }
        return walk(v)
    }

    static func htmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func html(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        return text.components(separatedBy: "\n").map { line in
            line.isEmpty ? "<div><br></div>" : "<div>\(htmlEscape(line))</div>"
        }.joined()
    }
}
