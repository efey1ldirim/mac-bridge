# MacBridge

**Give Claude access to Notes, Reminders, Calendar, Journal, Contacts, Messages, Mail, Phone and Shortcuts on your Mac, without screen control.**

[Türkçe](README.tr.md)

![The MacBridge window](docs/screenshot-en.png)

MacBridge is a local [MCP](https://modelcontextprotocol.io) server with a small Mac app around it. You open the app, connect Claude (Claude for Mac and/or Claude Code), connect the apps you want, and choose **Read** and **Write** separately for each one.

- **Local by default.** Out of the box MacBridge listens on no network and sends nothing anywhere. The only things that leave your Mac are the messages, emails and calls you ask Claude to send or start. [Remote access](#remote-access-claude-on-the-web-phone-and-claude-duet) is off until you turn it on, and then shares only the apps you pick.
- **Nothing to delete.** There is no delete tool in any app.
- **Opt-in.** Nothing is connected until you connect it; Claude sees only the tools of the apps you turned on.
- **One small app.** A single Swift binary (about 1 MB), no dependencies, for Apple silicon and Intel. macOS 14 Sonoma or later.
- **Your language.** The app follows your Mac's language (English and Turkish so far).

## Install

### With one command (recommended)

Paste this into Terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/efey1ldirim/mac-bridge/main/install.sh | bash
```

It downloads the latest release, checks its SHA-256 checksum and code signature, puts `MacBridge.app` in `/Applications` and opens it. Run the same command again to update. You do not need Xcode or any build tools.

### By hand

1. Download **MacBridge.zip** from the [latest release](https://github.com/efey1ldirim/mac-bridge/releases/latest).
2. Double-click it to unzip, then drag **MacBridge** into your **Applications** folder.
3. Open MacBridge. The first time, macOS says it cannot verify the developer, because MacBridge is not notarized by Apple (that needs a paid Apple Developer ID). Click **Done**, then go to **System Settings → Privacy & Security**, scroll down to **Security** and click **Open Anyway**. You only do this once.

   Instead of step 3 you can also run `xattr -dr com.apple.quarantine /Applications/MacBridge.app` in Terminal.

Open MacBridge from the Applications folder, not from Downloads. When it runs from a download, macOS uses a temporary copy and MacBridge asks you to move it first.

## Set up

The first time you open MacBridge, a welcome screen explains what it does. Then:

1. **Claude:** click **Connect** on **Claude for Mac** and/or **Claude Code**.
   - Claude for Mac: MacBridge is added to `~/Library/Application Support/Claude/claude_desktop_config.json` (the file is backed up first; your other servers are kept). Restart Claude afterwards.
   - Claude Code: MacBridge is added for all projects with `claude mcp add --scope user`. New sessions pick it up.
2. **Apps:** click **Connect** on each app you want. macOS asks for the permission it needs, and **Read** is turned on. **Write** is a separate checkbox.
3. If a permission has to be turned on in System Settings (such as Full Disk Access), the card shows an exclamation mark and an **Open System Settings…** link. MacBridge refreshes when you come back (or press ⌘R).
4. Turning off both Read and Write disconnects an app.

Your choices are stored in `~/Library/Application Support/MacBridge/access.json`. The server follows this file on every call: tools of an app that is off are not listed to Claude, and are refused if called. When you change something, MacBridge tells Claude that its tool list changed.

**Help → Welcome to MacBridge** shows the welcome screen again.

## Remote access (Claude on the web, phone and Claude Duet)

Claude for Mac and Claude Code start MacBridge on your Mac. Claude on the web (claude.ai), on your phone and in Claude Duet run in the cloud, so they need an address on the internet to reach it. **Remote Access** gives your Mac such an address, for free, through a tunnel, and adds it to Claude as a *custom connector*. Nothing goes through a MacBridge server: there is none.

### Turn it on

Click **Set Up…** in the **Remote Access** card. A short guide walks you through it, one page at a time:

1. **Use MacBridge from Anywhere:** what remote access does, and what it doesn't.
2. **Choose a Tunnel:**
   - **Tailscale Funnel (recommended):** free, and the address stays the same. Install [Tailscale](https://tailscale.com/download/mac), open it and sign in (a free personal account is enough).
   - **Cloudflare:** install it with `brew install cloudflared`. No account is needed, but the address changes every time the tunnel starts (for example after a restart), and you then add the connector in Claude again.

   The page notices by itself when the tunnel is installed.
3. **Choose What to Share:** tick the apps Claude may use remotely. Nothing is shared until you tick it, and never more than the app's own Read and Write allow.
4. **Turning On:** MacBridge starts a small background service (it keeps running when the window is closed and starts again when you log in) and the tunnel. The first time with Tailscale, it asks you to allow Funnel for this Mac: click **Open Tailscale…**, allow it in the browser, and the guide continues by itself.
5. **Add MacBridge to Claude:** the steps below, with the connector address and the access code ready to copy.

Afterwards the card shows the status, the connector address, the access code (hidden until you click the eye) and the shared apps (**Edit…** changes them). The switch turns remote access off and on; the **⋯** menu opens the guide again or makes a new access code.

### Add it to Claude
### Add it to Claude

1. On [claude.ai](https://claude.ai): **Settings → Connectors → Add custom connector**.
2. Paste the **Connector address** from MacBridge (it ends in `/mcp`). Leave the advanced OAuth fields empty.
3. A MacBridge sign-in page opens. Type the **Access code** shown in MacBridge and click **Approve**.

Claude signs in once and stays signed in. Custom connectors belong to your Claude account, so the same connector is also offered in the Claude mobile apps and in Claude Duet.

### Security

- **Only while the Mac is awake.** Claude can reach MacBridge only while your Mac is on, awake and online. If it sleeps, the tools fail until it wakes. To keep it awake, change **System Settings → Battery/Energy** or run `caffeinate -s` in Terminal.
- **The access code is the key.** Anyone who has the connector address *and* the access code can use the shared apps. Keep the code private. **New Access Code…** (in the **⋯** menu) makes a new one and signs out every Claude that is connected now; they sign in again with the new code. Wrong codes are locked out after 5 tries for 15 minutes.
- **Sign-ins only go back to Claude.** The sign-in page sends its result only to `claude.ai`, `claude.com` or a program on this Mac (`localhost`), so a page made to look like Claude cannot collect it. Other addresses can be added to `allowedRedirectHosts` in `remote.json`.
- **What is exposed.** Only the MCP tools of the apps ticked as shared apps, nothing else on your Mac. Read and Write are checked again on every call.
- **What the tunnel sees.** The tunnel company carries the traffic. With Tailscale Funnel the connection is encrypted up to your Mac; with Cloudflare's quick tunnel, Cloudflare ends the encryption and could see the traffic.
- **Turn it off** with the switch in the card. The service stops, the tunnel closes and the address no longer works.

Settings and sign-ins are kept in `~/Library/Application Support/MacBridge/` (`remote.json`, `remote-auth.json`, `remote-state.json`, readable only by you). The service is `~/Library/LaunchAgents/local.mac-bridge.remote.plist`, and its log is `~/Library/Logs/MacBridge/remote.log`.

**Your own tunnel or proxy:** set `"tunnel": "custom"` and `"publicURL": "https://your.address"` in `remote.json`, and forward that address to `http://127.0.0.1:8787` (the `port` setting). MacBridge itself listens only on this Mac (`127.0.0.1`).

### How it works

`mac-bridge remote` is a small HTTP server on `127.0.0.1` that speaks MCP's Streamable HTTP (`POST /mcp`, JSON replies) and is its own OAuth 2.1 authorization server: discovery (RFC 9728 and RFC 8414), dynamic client registration (RFC 7591), authorization code with PKCE (S256) and rotating refresh tokens. Access tokens last 1 hour, refresh tokens 90 days; only their SHA-256 hashes are stored. The tunnel forwards the public HTTPS address to that port.

## Permissions

Permissions belong to **MacBridge**, not to Claude. The server relaunches itself as its own "responsible process", so the same permissions work in Claude for Mac, Claude Code and Terminal. Releases are signed with the same certificate, so updating keeps your permissions.

| For | Setting (System Settings → Privacy & Security) |
|---|---|
| Calendar | **Calendars** → MacBridge → Full Access |
| Reminders | **Reminders** → MacBridge |
| Notes | **Automation** → MacBridge → Notes |
| Contacts | **Contacts** → MacBridge |
| Journal, Messages, Mail, call history (reading) | **Full Disk Access** → add `MacBridge.app` |
| Sending messages and email | **Automation** → MacBridge → Messages / Mail (asked on first send) |

The **Connect** button asks for Calendar, Reminders, Notes and Contacts. Full Disk Access cannot be asked for; you add MacBridge in System Settings yourself. When a permission is missing, the tool returns an error that names the setting to turn on.

## Tools

| Tool | Kind | What it does |
|---|---|---|
| `notes_list_folders` | read | Accounts and folders (with subfolders) and note counts |
| `notes_list_recent` | read | Recently changed notes; `folder`, `account`, `since`, `limit` filters |
| `notes_search` | read | Search titles and/or bodies; returns a snippet around each match |
| `notes_read` | read | A note's full text (`format: text/html`) |
| `notes_create` | write | New note (title + text, choice of folder) |
| `notes_append` | write | Adds text to the end of a note |
| `reminders_list_lists` | read | Lists and their open reminder counts |
| `reminders_get` | read | Open, completed or all; list, date range and text filters |
| `reminders_create` | write | Title, due date (with or without time), notes, priority, list, URL |
| `reminders_update` | write | Complete/reopen; change title, date, notes, priority or list |
| `calendar_list_calendars` | read | Calendars (account, color, writable or not) |
| `calendar_get_events` | read | Events in a date range. **Each occurrence of a repeating event is returned separately.** |
| `calendar_create_event` | write | All-day or timed event, location, notes, URL, alerts, recurrence rule |
| `calendar_update_event` | write | Changes an event. For repeating events: `occurrence_start` + `span: this/future` |
| `journal_list_entries` | read | Entries in a date range (title, excerpt, places) |
| `journal_read_entry` | read | An entry's full text, places (name, city, coordinates) and attachments |
| `journal_search` | read | Search titles and text (ignores case and accents) |
| `contacts_search` | read | Search by name, company, phone (by digits) or email; group filter |
| `contacts_get` | read | Everything about a contact: phones, emails, addresses, birthday, links |
| `contacts_list_groups` | read | Groups and their contact counts |
| `contacts_create` | write | New contact (name, company, phones, emails, birthday, group) |
| `contacts_update` | write | Change name, company, job title, birthday; add phones and emails |
| `messages_list_chats` | read | Conversations: participants (with their names from Contacts), last message, unread count |
| `messages_read` | read | Messages of a conversation, chosen by `chat_id` or by a name, number or email |
| `messages_search` | read | Search all message text (ignores case and accents) |
| `messages_send` | write | Sends an iMessage or SMS (number, email, `chat_id`, or a name that matches one person) |
| `mail_list_accounts` | read | Accounts and mailboxes (message and unread counts) |
| `mail_list_messages` | read | Emails; account, mailbox, date, unread and flagged filters. Default: all inboxes |
| `mail_search` | read | Search subject, sender, recipients and preview. `deep: true` searches full text |
| `mail_read` | read | An email's headers, text (HTML turned into text) and attachment names |
| `mail_create_draft` | write | Saves an email to Drafts without sending it |
| `mail_send` | write | Sends an email |
| `phone_call_history` | read | Calls (phone and FaceTime): who, when, incoming/outgoing, missed, duration |
| `phone_call` | write | Starts a phone or FaceTime call |
| `shortcuts_list` | read | Shortcuts (name, identifier, folder) |
| `shortcuts_run` | write | Runs a shortcut with text input and returns its output |

Dates come back in your Mac's time zone as ISO 8601, for example `2026-12-07T14:30:00+03:00`; all-day items look like `2026-12-07`.

Try tools from Terminal:

```bash
B=/Applications/MacBridge.app/Contents/MacOS/mac-bridge
$B tools
$B call calendar_get_events '{"start":"today","end":"2026-12-31"}'
$B call notes_search '{"query":"meeting"}'
$B setup        # checks every permission
```

### Read-only mode

Set the environment variable `MAC_BRIDGE_READONLY=1` and write tools are neither listed nor allowed, whatever the app says.

- Claude for Mac: `"env": {"MAC_BRIDGE_READONLY": "1"}` in the `mac-bridge` entry.
- Claude Code: `claude mcp add --scope user mac-bridge -e MAC_BRIDGE_READONLY=1 -- /Applications/MacBridge.app/Contents/MacOS/mac-bridge serve`

### Adding it by hand

What the **Connect** buttons do:

- Claude for Mac: in `~/Library/Application Support/Claude/claude_desktop_config.json`, set `mcpServers.mac-bridge` to `{"command": "/Applications/MacBridge.app/Contents/MacOS/mac-bridge", "args": ["serve"]}`.
- Claude Code: `claude mcp add --scope user mac-bridge -- /Applications/MacBridge.app/Contents/MacOS/mac-bridge serve`

The same binary is the window and the server: it is the MCP server when its standard input is a pipe or with `serve`, and the window when opened from Finder, with `open` or with `app`.

## How it works

- **Calendar and Reminders:** EventKit. EventKit expands repeating events itself; it accepts ranges of at most 4 years, so longer ranges are split into one-year pieces.
- **Notes:** JXA (JavaScript for Automation), run in a child `osascript` process (running it inside the server would make macOS treat Claude's background server as the open MacBridge app, and the window would no longer open). Properties are read per folder in bulk (one Apple Event per property), so searches take about 0.3 s. Reading `NoteStore.sqlite` directly would be faster, but note bodies are compressed, undocumented protobuf and it needs Full Disk Access, so the official scripting interface is used.
- **Journal:** read from its local database (see below).
- **Contacts:** the Contacts framework. Numbers and addresses in Messages, Mail and call history are turned into names from here; numbers match on their last 10 digits, so `+90 532…` and `0532…` are the same person.
- **Messages:** read from `~/Library/Messages/chat.db`. On recent macOS the text is often only in the archived `attributedBody` field, which is read straight from its bytes without unarchiving, so damaged data cannot crash the server. Tapbacks and group events are left out. Sending uses Messages' AppleScript `send`.
- **Mail:** listing and search read Mail's own index (`~/Library/Mail/V10/MailData/Envelope Index`), so Mail does not have to be open. Bodies are read from the `.emlx` files and decoded by a small MIME decoder (base64, quoted-printable, character sets, HTML to text). In Gmail each message is stored once in All Mail and shown in Inbox and Sent through labels; filters and the `mailbox` field use those labels. Drafts and sending use Mail's AppleScript.
- **Phone:** call history is read from `~/Library/Application Support/CallHistoryDB/CallHistory.storedata` (iPhone calls arrive there through iCloud and Continuity). Calls are started by opening a `tel:` or `facetime:` link.
- **Shortcuts:** the `shortcuts` command-line tool (`list`, `run`).

### Journal

Journal has no AppleScript dictionary. Its Shortcuts actions can create entries but cannot return them, so they cannot be used for reading. Its local Core Data store (`~/Library/Group Containers/group.com.apple.moments/Library/moments.sqlite`) is protected by Full Disk Access; titles and text are stored as unencrypted RTF on the Mac (end-to-end encryption applies to iCloud sync), and places carry their name, city and coordinates.

- **Reading:** from that database. Journal's files are never opened for writing: each read copies the database and its WAL file to a private temporary folder and reads the copy, which is reused until the files change.
- **Writing: none.** The only way to write is the *Create Entry* Shortcuts action, and macOS refuses to import a generated shortcut that contains an app action, so it cannot be installed automatically. Writing to the database directly could damage the data and iCloud sync, so it is not done.

## Known limits

- **Journal:** reading depends on Apple's undocumented database schema (`ZJOURNALENTRYMO`); a macOS update may break it (`mac-bridge journal-probe` shows the schema). Only reading is supported. Photo and drawing attachments are only counted. Whether Journal's lock (Face ID / password) also encrypts the local database has not been tested; if it does, the tools return a clear error.
- **Notes:** password-locked notes cannot be read or changed by scripts; they are marked `locked: true`. `notes_append` adds to the note's HTML, so very complex formatting may shift slightly. Recently Deleted is left out of searches and lists unless asked for by name.
- **Calendar:** the recurrence rule of a repeating event cannot be removed (that would amount to deleting future occurrences). Attendees cannot be added; EventKit does not allow it.
- **Reminders:** subtasks, tags and smart lists are not visible through EventKit. A timed due date also adds an alert at that time; `alert: false` turns it off.
- **Contacts:** contact notes need a special Apple entitlement and cannot be read. Relations (mother, spouse…) cannot be read on macOS.
- **Messages:** depends on the undocumented `chat.db` schema. Attachments are returned by name and type only. Deleted or unsent messages may have no text (`unsent: true`). A sent message counts as sent at once; `messages_read` shows whether it was delivered.
- **Mail:** depends on the undocumented Envelope Index schema. Messages whose body was never downloaded return Mail's preview text only (the `note` field says so). `deep` search scans at most 3000 messages (about 2500 took 5 s in testing). No marking as read or flagged, no attachment download. Mail 16 puts text sent through AppleScript inside an invisible blockquote: it looks normal in HTML mail clients, but plain-text clients show the lines starting with "> ". `mail_read` reads the HTML part of such messages and returns clean text.
- **Phone:** there is no voicemail data on the Mac. `phone_call` hands the call to Phone/FaceTime; macOS may ask you to confirm on screen.
- **Shortcuts:** a shortcut's actions cannot be read or edited. `shortcuts_run` does whatever the shortcut does, so it counts as a write tool. Non-text output (images, PDF…) is saved to `~/Library/Caches/mac-bridge/shortcut-output/`.

## Build from source

You only need this to change the code. Requires the Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/efey1ldirim/mac-bridge.git
cd mac-bridge
./build.sh                 # builds build/MacBridge.app for this Mac
./build.sh --release       # one app for Apple silicon and Intel + dist/MacBridge.zip and its checksum
open build/MacBridge.app
```

`build.sh` signs with your Apple Development or Developer ID certificate when you have one, otherwise ad hoc (then macOS may ask for permissions again after each rebuild).

## Uninstall

1. In Claude Code: `claude mcp remove --scope user mac-bridge`. In Claude for Mac: remove `mac-bridge` from `~/Library/Application Support/Claude/claude_desktop_config.json`. If you used Remote Access, turn it off with the switch first (or run `launchctl bootout gui/$(id -u)/local.mac-bridge.remote` and delete `~/Library/LaunchAgents/local.mac-bridge.remote.plist`), and remove the connector in Claude.
2. Delete `/Applications/MacBridge.app` and `~/Library/Application Support/MacBridge`.
3. Optionally remove MacBridge from System Settings → Privacy & Security.

## Project layout

```
Sources/main.swift            window or server, command line, relaunch as its own responsible process
Sources/AppUI.swift           the MacBridge window (SwiftUI): Claude and app cards
Sources/Welcome.swift         the welcome screen (first launch; Help menu)
Sources/AccessConfig.swift    per-app read/write settings (access.json)
Sources/Permissions.swift     checking and requesting macOS permissions
Sources/ClaudeClients.swift   adding MacBridge to Claude for Mac and Claude Code
Sources/MCP.swift             MCP (JSON-RPC over stdio), tool registry, access and read-only checks
Sources/RemoteConfig.swift    Remote Access settings (remote.json) and the background service's status
Sources/RemoteUI.swift        the Remote Access card in the window
Sources/RemoteSetup.swift     the remote access setup guide (one page per step)
Sources/RemoteAgent.swift     installing and removing the background service (LaunchAgent)
Sources/RemoteServer.swift    mac-bridge remote: MCP over HTTP (POST /mcp) and its routes
Sources/HTTPServer.swift      a small HTTP/1.1 server on 127.0.0.1 (Network framework)
Sources/OAuth.swift           the OAuth 2.1 server: discovery, registration, sign-in page with the access code, tokens
Sources/Tunnel.swift          starting Tailscale Funnel or a Cloudflare quick tunnel
Sources/CalendarTools.swift   Calendar (EventKit)
Sources/RemindersTools.swift  Reminders (EventKit)
Sources/NotesTools.swift      Notes (JXA)
Sources/JournalTools.swift    Journal reading tools
Sources/JournalStore.swift    SQLite snapshot reader (Journal, Messages, Mail, calls)
Sources/ContactsTools.swift   Contacts, and number/address → name lookup
Sources/MessagesTools.swift   Messages (chat.db reading, AppleScript sending)
Sources/MailTools.swift       Mail (Envelope Index, .emlx + MIME, AppleScript drafts and sending)
Sources/PhoneShortcutsTools.swift  Phone (call history, calls) and Shortcuts
Sources/JXA.swift             JXA / AppleScript runner, permission errors
Sources/Setup.swift           mac-bridge setup
Resources/Info.plist          permission descriptions, bundle identifier (local.mac-bridge)
Resources/<language>.lproj/   window text and permission prompts: en (base) and tr
Resources/AppIcon.icns        app icon (drawn by tools/make-icon.swift)
install.sh                    the one-command installer
build.sh                      build, sign and package
```

### Adding a language

Copy `Resources/en.lproj` to `Resources/<code>.lproj` (for example `de.lproj`), translate the right-hand side of each line in `Localizable.strings` (and add an `InfoPlist.strings` like the Turkish one for the permission prompts), and add the code to `CFBundleLocalizations` in `Resources/Info.plist`. No code changes are needed.

## License

[MIT](LICENSE)
