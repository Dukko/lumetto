// Time-blocks, Busy mirroring, Vault bridge, and event helpers.
// Shared with the iOS app, so no AppKit or UIKit here.
import SwiftUI

struct FreeSlot: Decodable, Identifiable, Hashable {
    var start: String
    var end: String
    var label: String
    var id: String { start }
}

struct MirrorConfig: Decodable, Equatable {
    var enabled: Bool?
    var direction: String?
    var label: String?
    var daysAhead: Int?
}

struct MirrorResult: Decodable {
    struct Change: Decodable {}
    var toCreate: [Change]?
    var toUpdate: [Change]?
    var toDelete: [Change]?
    var unchanged: Int?
    var errors: [String]?
    var summary: String {
        "\(toCreate?.count ?? 0) to add, \(toUpdate?.count ?? 0) to change, \(toDelete?.count ?? 0) to remove, \(unchanged ?? 0) unchanged"
    }
}

// MARK: - Vault

struct VaultNote: Decodable, Identifiable, Hashable {
    var relPath: String
    var folder: String?
    var title: String?
    var date: String?
    var snippet: String?
    var obsidianUri: String?
    var granolaUrl: String?
    var content: String?
    var actionItems: [String]?
    var id: String { relPath }

    init(relPath: String, folder: String? = nil, title: String? = nil, date: String? = nil, snippet: String? = nil, obsidianUri: String? = nil, granolaUrl: String? = nil, content: String? = nil, actionItems: [String]? = nil) {
        self.relPath = relPath
        self.folder = folder
        self.title = title
        self.date = date
        self.snippet = snippet
        self.obsidianUri = obsidianUri
        self.granolaUrl = granolaUrl
        self.content = content
        self.actionItems = actionItems
    }

    init(local: LocalVaultNote) {
        self.relPath = local.relPath
        self.folder = local.folder
        self.title = local.title
        self.date = local.date
        self.snippet = local.snippet
        self.obsidianUri = local.obsidianUri
        self.granolaUrl = nil
        self.content = local.content
        self.actionItems = local.actionItems
    }
}

struct VaultFolder: Decodable, Identifiable, Hashable {
    var name: String
    var path: String
    var noteCount: Int
    var id: String { path }

    init(name: String, path: String, noteCount: Int) {
        self.name = name
        self.path = path
        self.noteCount = noteCount
    }
}

struct VaultSearch: Decodable { var results: [VaultNote]? }
struct VaultMatches: Decodable {
    var pinned: [VaultNote]?
    var exactMatches: [VaultNote]?
    var previousMatches: [VaultNote]?
}

extension AttributedString {
    /// Inline Markdown from a note. Only web links stay clickable.
    init(noteLine value: String) {
        self = (try? AttributedString(markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(value)
        for run in runs {
            if let url = run.link, !["http", "https"].contains(url.scheme?.lowercased() ?? "") { self[run.range].link = nil }
        }
    }
}

struct VaultCrumb: Decodable, Identifiable, Hashable {
    var name: String
    var path: String
    var id: String { path }
}

/// One folder of the vault. The root, with an empty path, lists only folders.
struct VaultListing: Decodable, Equatable {
    var path: String
    var breadcrumbs: [VaultCrumb]
    var folders: [VaultFolder]
    var notes: [VaultNote]
}

private struct VaultPins: Decodable { var pinned: [VaultNote] }

/// Notes pinned to the vault itself are stored like notes pinned to an event, under this key.
private let vaultPinKey = "vault:pinned"

extension Store {
    func browseVault(_ path: String) async throws -> VaultListing {
        if isDemoMode {
            let listing = demoDataSource.vaultBrowse(path)
            return VaultListing(
                path: listing.path,
                breadcrumbs: listing.crumbs.map { VaultCrumb(name: $0.name, path: $0.path) },
                folders: listing.folders.map { VaultFolder(name: $0.name, path: $0.path, noteCount: $0.noteCount) },
                notes: listing.notes.map(VaultNote.init(local:))
            )
        }
        if isLocalMode {
            let listing = try LocalVaultEngine.shared.withVaultRoot { root in
                try LocalVaultEngine.shared.browse(subpath: path, in: root)
            }
            return VaultListing(
                path: listing.path,
                breadcrumbs: listing.crumbs.map { VaultCrumb(name: $0.name, path: $0.path) },
                folders: listing.folders.map { VaultFolder(name: $0.name, path: $0.path, noteCount: $0.noteCount) },
                notes: listing.notes.map(VaultNote.init(local:))
            )
        }
        return try await decode("GET", "/obsidian/browse", query: path.isEmpty ? [:] : ["path": path])
    }

    func searchVault(query: String, scope: String = "all", limit: Int = 30) async throws -> [VaultNote] {
        if isDemoMode {
            return demoDataSource.vaultSearch(query: query, scope: scope, limit: limit).map(VaultNote.init(local:))
        }
        if isLocalMode {
            let found = try LocalVaultEngine.shared.withVaultRoot { root in
                LocalVaultEngine.shared.search(query: query, folderFilter: scope, limit: limit, in: root)
            }
            return found.map(VaultNote.init(local:))
        }
        let found: VaultSearch = try await decode("GET", "/obsidian/search", query: ["q": query, "scope": scope, "limit": String(limit)])
        return found.results ?? []
    }

    func readVaultNote(path: String) async throws -> VaultNote {
        if isDemoMode {
            return VaultNote(local: try demoDataSource.vaultRead(relPath: path))
        }
        if isLocalMode {
            let local = try LocalVaultEngine.shared.withVaultRoot { root in
                try LocalVaultEngine.shared.readNote(relPath: path, in: root)
            }
            return VaultNote(local: local)
        }
        return try await decode("GET", "/obsidian/note", query: ["path": path])
    }

    func matchVault(itemKey: String, title: String, date: String) async throws -> VaultMatches {
        if isDemoMode {
            let found = demoDataSource.vaultMatch(itemKey: itemKey, title: title, date: date)
            return VaultMatches(
                pinned: found.pinned.map(VaultNote.init(local:)),
                exactMatches: found.exact.map(VaultNote.init(local:)),
                previousMatches: found.previous.map(VaultNote.init(local:))
            )
        }
        if isLocalMode {
            let found = try LocalVaultEngine.shared.withVaultRoot { root in
                LocalVaultEngine.shared.match(itemKey: itemKey, title: title, date: date, in: root)
            }
            return VaultMatches(
                pinned: found.pinned.map(VaultNote.init(local:)),
                exactMatches: found.exact.map(VaultNote.init(local:)),
                previousMatches: found.previous.map(VaultNote.init(local:))
            )
        }
        return try await decode("GET", "/obsidian/match", query: ["itemKey": itemKey, "title": title, "date": date])
    }

    func createVaultPrepNote(title: String, date: String, account: String, itemKey: String, body: String? = nil) async throws -> VaultNote {
        if isDemoMode {
            return VaultNote(local: demoDataSource.vaultCreatePrepNote(title: title, date: date, body: body, itemKey: itemKey))
        }
        if isLocalMode {
            let created = try LocalVaultEngine.shared.withVaultRoot { root in
                try LocalVaultEngine.shared.createPrepNote(title: title, date: date, body: body, itemKey: itemKey, in: root)
            }
            return VaultNote(local: created)
        }
        struct PrepReply: Decodable { var note: VaultNote }
        let reply: PrepReply = try await decode("POST", "/obsidian/prep-note",
                                                body: ["title": title, "date": date, "account": account, "itemKey": itemKey])
        return reply.note
    }

    func pinVaultNote(itemKey: String, relPath: String, pinned: Bool) async throws {
        if isDemoMode {
            demoDataSource.vaultSetPinned(itemKey: itemKey, relPath: relPath, pinned: pinned)
            return
        }
        if isLocalMode {
            _ = LocalVaultEngine.shared.setPinned(itemKey: itemKey, relPath: relPath, pinned: pinned)
            return
        }
        _ = try await API.send(pinned ? "POST" : "DELETE", "/obsidian/links", body: ["itemKey": itemKey, "path": relPath])
    }

    func pinnedNotes() async throws -> [VaultNote] {
        if isDemoMode {
            return demoDataSource.vaultPinnedNotes(itemKey: vaultPinKey).map(VaultNote.init(local:))
        }
        if isLocalMode {
            let paths = LocalVaultEngine.shared.pinnedPaths(for: vaultPinKey)
            guard !paths.isEmpty else { return [] }
            return try LocalVaultEngine.shared.withVaultRoot { root in
                paths.compactMap { try? LocalVaultEngine.shared.readNote(relPath: $0, in: root) }.map(VaultNote.init(local:))
            }
        }
        let pins: VaultPins = try await decode("GET", "/obsidian/links", query: ["itemKey": vaultPinKey])
        return pins.pinned
    }

    /// Pins or unpins a note at the top of the vault, and returns the pins as they now are.
    func setPinned(_ relPath: String, _ pinned: Bool) async throws -> [VaultNote] {
        if isDemoMode {
            demoDataSource.vaultSetPinned(itemKey: vaultPinKey, relPath: relPath, pinned: pinned)
            return try await pinnedNotes()
        }
        if isLocalMode {
            _ = LocalVaultEngine.shared.setPinned(itemKey: vaultPinKey, relPath: relPath, pinned: pinned)
            return try await pinnedNotes()
        }
        let pins: VaultPins = try await decode(pinned ? "POST" : "DELETE", "/obsidian/links",
                                               body: ["itemKey": vaultPinKey, "path": relPath])
        return pins.pinned
    }
}

extension Store {
    private func decode<T: Decodable>(_ method: String, _ path: String, query: [String: String] = [:],
                                      body: [String: Any]? = nil) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await API.send(method, path, query: query, body: body))
    }

    // MARK: Time-blocks

    func timeblock(for event: Event) -> Timeblock? {
        let key = "event:\(event.account ?? "personal"):\(event.id)"
        return data.timeblocks?.first { $0.eventKey == key }
    }

    /// Marks the linked card done.
    func complete(_ block: Timeblock) async -> Bool {
        await write("POST", "/timeblocks/\(API.escape(block.eventKey))/complete", success: "Linked Trello card marked done")
    }

    /// The next openings that fit, checked on-device (Local-First) or via the server (Self-Hosted).
    func freeSlots(minutes: Int = 60) async throws -> [FreeSlot] {
        if isLocalMode {
            let cal = Calendar.current
            let start = cal.startOfDay(for: .now)
            let end = cal.date(byAdding: .day, value: 15, to: start)!
            let fetched = await fetchLocalEvents(from: start, to: end)
            let res = SchedulingEngine.findFreeSlots(
                events: fetched.events.filter { isVisible($0) },
                timeZone: .current,
                startDate: start,
                days: 5,
                durationMinutes: minutes
            )
            return Array(res.slots.prefix(4).map { FreeSlot(start: $0.startISO, end: $0.endISO, label: $0.label) })
        }
        struct Found: Decodable { var slots: [FreeSlot]? }
        let found: Found = try await decode("GET", "/calendar/free-slots", query: ["days": "5", "duration": String(minutes)])
        return Array((found.slots ?? []).prefix(4))
    }

    /// Updates the card's due time on the timeline without creating a calendar event.
    func book(_ slot: FreeSlot, for card: Card) async -> Bool {
        let path = "/trello/cards/\(API.escape(card.id))"
        let old: Any = card.due ?? NSNull()
        return await write("PATCH", path, ["due": slot.start], success: "Scheduled “\(card.name ?? "card")” · \(slot.label)") {
            await self.write("PATCH", path, ["due": old])
        }
    }

    // MARK: Busy mirroring

    func mirrorConfig() async throws -> MirrorConfig {
        try await decode("GET", "/mirror/config")
    }

    func saveMirror(direction: String, enabled: Bool, daysAhead: Int? = nil) async throws -> MirrorConfig {
        var body: [String: Any] = ["direction": direction, "enabled": enabled]
        if let daysAhead { body["daysAhead"] = daysAhead }
        return try await decode("POST", "/mirror/config", body: body)
    }

    /// A dry run only reports what would change.
    func mirrorSync(direction: String, dryRun: Bool, days: Int? = nil) async throws -> MirrorResult {
        var body: [String: Any] = ["direction": direction, "dryRun": dryRun]
        if let days { body["days"] = days }
        let result: MirrorResult = try await decode("POST", "/mirror/sync", body: body)
        if !dryRun { await refresh(force: true) }
        return result
    }
}

// MARK: - Copying events

extension Store {
    /// Makes another copy of an event: on `target`, or beside the original.
    func copy(_ event: Event, to target: CalendarInfo? = nil, days: Int = 0) async {
        func moved(_ date: Date) -> Date { Calendar.current.date(byAdding: .day, value: days, to: date)! }
        guard let start = event.startDate, let end = event.endDate else { return }
        let allDay = event.allDay == true
        let title = event.summary ?? "Event"

        if isLocalMode {
            let dest = target ?? writableCalendars.first { $0.id == event.calendarId } ?? writableCalendars.first
            guard let dest else {
                show("No writable calendar available.", isError: true)
                return
            }
            do {
                let s = moved(start)
                let e = moved(end)
                let created = try await dataSource.createEvent(CalendarEventInput(
                    account: dest.account,
                    calendarId: dest.id,
                    summary: event.summary ?? "Untitled",
                    start: s,
                    end: e,
                    allDay: allDay,
                    location: event.location,
                    description: event.description
                ))
                let message = target != nil
                    ? "Copied “\(title)” to \(dest.name)"
                    : days == 0 ? "Duplicated “\(title)”" : "Duplicated “\(title)” to the next day"
                show(message) { [weak self] in
                    guard let self else { return }
                    await self.write("DELETE", self.eventPath(created), success: "Copy removed")
                }
                await refresh(force: true)
            } catch {
                show(error.localizedDescription, isError: true)
            }
            return
        }

        let beside = (event.account == "work" || event.account == "personal") && !event.isReadOnly
        let account = target?.account ?? (beside ? event.account! : NewItemDefaults.account)
        let calendar = target?.id ?? (beside ? event.calendarId ?? "primary" : "primary")
        let ooo = event.isOOO && account == "work" && calendar == "primary"
        var body: [String: Any] = ["account": account, "calendarId": calendar, "allDay": allDay,
                                   "summary": event.summary ?? "Untitled", "location": event.location ?? "",
                                   "description": event.description ?? "", "eventType": ooo ? "outOfOffice" : "default"]
        if allDay {
            let range = Event.allDayRange(from: moved(start), through: moved(event.lastDay ?? start), ooo: ooo)
            body["start"] = range.start
            body["end"] = range.end
        } else if days == 0, let from = event.start, let through = event.end {
            body["start"] = from
            body["end"] = through
        } else {
            body["start"] = moved(start).ISO8601Format()
            body["end"] = moved(end).ISO8601Format()
        }
        if ooo, let properties = event.outOfOfficeProperties {
            body["outOfOfficeProperties"] = ["autoDeclineMode": properties.autoDeclineMode ?? declineModes[0].0,
                                             "declineMessage": properties.declineMessage ?? defaultDecline]
        }
        let name = target?.name ?? (account == "work" ? "Work" : "Personal")
        let message = target != nil
            ? "Copied “\(title)” to \(name)" + (isShown(Store.calendarKey(account, calendar)) ? "" : " (calendar hidden)")
            : days == 0 ? "Duplicated “\(title)”" : "Duplicated “\(title)” to the next day"
        do {
            let raw = try await API.send("POST", "/calendar/events", body: body)
            let made = try? JSONDecoder().decode(Event.self, from: raw)
            show(message, undo: made.map { made in
                { [weak self] in
                    guard let self else { return }
                    await write("DELETE", eventPath(made), success: "Copy removed")
                }
            })
            overviewETag = nil
            await refresh(force: true)
        } catch {
            if PendingChange.isWorthRetrying(error, method: "POST") {
                await write("POST", "/calendar/events", body, success: message)
            } else {
                show(error.localizedDescription, isError: true)
            }
        }
    }

    /// Writable calendars across all connected accounts (generalized for Local-First & Self-Hosted).
    var writableGoogleCalendars: [CalendarInfo] {
        writableCalendars
    }

    /// Calendars this event could be copied to: ones you can add to and it isn't on.
    func copyTargets(for event: Event) -> [CalendarInfo] {
        let on = Set((event.copies ?? [event]).map { Store.calendarKey($0.account, $0.calendarId) })
        return writableCalendars.filter { !on.contains(Store.calendarKey($0.account, $0.id)) }
    }
}

/// Duplicate and copy, for a menu or a form.
struct CopyButtons: View {
    let event: Event
    var done: () -> Void = {}
    @EnvironmentObject var store: Store

    var body: some View {
        Button("Duplicate", systemImage: "plus.square.on.square") { copy() }
        Button("Duplicate to Next Day", systemImage: "arrow.right.square") { copy(days: 1) }
        let targets = store.copyTargets(for: event)
        if !targets.isEmpty {
            Menu("Copy to Calendar", systemImage: "calendar.badge.plus") {
                ForEach(targets, id: \.self) { target in
                    let groupLabel = target.sourceTitle ?? target.account.capitalized
                    Button("\(target.name) (\(groupLabel))") { copy(to: target) }
                }
            }
        }
    }

    private func copy(to target: CalendarInfo? = nil, days: Int = 0) {
        done()
        Task { await store.copy(event, to: target, days: days) }
    }
}

// MARK: - Hiding events

/// Hide and unhide, for a menu or a form. `copy` is the one of a meeting's calendars being looked at.
struct HideButtons: View {
    let event: Event
    var copy: Event? = nil
    var done: () -> Void = {}
    @EnvironmentObject var store: Store

    var body: some View {
        let all = event.copies ?? [event]
        let one = copy ?? event
        if store.isHidden(one) {
            Button("Unhide", systemImage: "eye") { store.unhide(all); done() }
        } else {
            Button(all.count > 1 ? "Hide from all \(all.count) calendars" : "Hide", systemImage: "eye.slash") {
                store.hide(all)
                done()
            }
            if all.count > 1 {
                ForEach(copy.map { [$0] } ?? all, id: \.self) { one in
                    Button("Hide only from \(one.calendarName ?? one.account ?? "calendar")", systemImage: "eye.slash") {
                        store.hide([one])
                        done()
                    }
                }
            }
            if one.seriesKey != nil {
                Button("Hide series", systemImage: "eye.slash") { store.hide(all.filter { $0.seriesKey != nil }, series: true); done() }
            }
        }
    }
}

/// The hidden events, with a way back.
struct HiddenEventRows: View {
    @EnvironmentObject var store: Store

    var body: some View {
        let entries = store.hiddenEvents.sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending }
        Toggle("Show on calendar", isOn: $store.showHidden)
        ForEach(entries, id: \.key) { key, label in
            HStack {
                Text(label).lineLimit(1).help(label)
                Spacer(minLength: 4)
                Button("Unhide") { store.unhide(keys: [key]) }.buttonStyle(.borderless)
            }
        }
        if entries.count > 1 {
            Button("Unhide all (\(entries.count))") { store.unhide(keys: entries.map(\.key)) }
        }
    }
}

/// Tasks marked un-plannable (skipped in Organize my day across future repeats).
struct UnplannableTaskRows: View {
    @EnvironmentObject var store: Store

    var body: some View {
        let entries = store.unplannableTasks.sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending }
        ForEach(entries, id: \.key) { key, label in
            HStack {
                Text(label).lineLimit(1).help(label)
                Spacer(minLength: 4)
                Button("Allow") { store.clearUnplannable(keys: [key]) }.buttonStyle(.borderless)
            }
        }
        if entries.count > 1 {
            Button("Allow all (\(entries.count))") { store.clearUnplannable(keys: entries.map(\.key)) }
        }
    }
}

// MARK: - Event editors

let declineModes = [("declineAllConflictingInvitations", "Decline new & existing meetings"),
                    ("declineOnlyNewConflictingInvitations", "Only decline new invitations"),
                    ("declineNone", "Do not auto-decline")]
let defaultDecline = "Declined because I am out of office."

struct EventDraft {
    var title = "", location = "", notes = "", account = "personal"
    /// Target calendar identifier for new events (used in Local-First and iCloud).
    var calendarID = ""
    var start = Date.now, end = Date.now.addingTimeInterval(3600)
    var allDay = false
    var declineMode = declineModes[0].0, declineMessage = defaultDecline
    private var existing = false

    var movingStart: Date {
        get { start }
        set {
            end = end.addingTimeInterval(newValue.timeIntervalSince(start))
            start = newValue
        }
    }

    var wholeDay: Bool {
        get { allDay }
        set {
            if newValue && !allDay && end > start && end == Calendar.current.startOfDay(for: end) {
                end = end.addingTimeInterval(-1)
            }
            allDay = newValue
        }
    }

    init() {}

    init(_ event: Event) {
        existing = true
        title = event.summary ?? ""
        location = event.location ?? ""
        notes = event.description ?? ""
        account = event.account ?? "personal"
        calendarID = event.calendarId ?? ""
        allDay = event.allDay == true
        start = event.startDate ?? .now
        end = event.endDate ?? start.addingTimeInterval(3600)
        if allDay { end = event.lastDay ?? start }
        declineMode = event.outOfOfficeProperties?.autoDeclineMode ?? declineModes[0].0
        declineMessage = event.outOfOfficeProperties?.declineMessage ?? defaultDecline
    }

    init(imported: ICSImportEvent) {
        existing = false
        title = imported.title
        location = imported.location
        notes = imported.notes
        account = NewItemDefaults.account
        allDay = imported.allDay
        start = imported.start
        end = imported.allDay ? imported.inclusiveEndDay : imported.end
    }

    mutating func switchOOO(_ ooo: Bool) {
        allDay = ooo
        if ooo { end = start }
        else if end <= start { end = start.addingTimeInterval(Double(NewItemDefaults.minutes) * 60) }
    }

    func body(ooo: Bool) -> [String: Any] {
        var out: [String: Any] = ["summary": title.isEmpty && !existing ? (ooo ? "Out of Office" : "Untitled") : title,
                                  "account": ooo ? "work" : account, "allDay": allDay,
                                  "eventType": ooo ? "outOfOffice" : "default"]
        if allDay {
            let range = Event.allDayRange(from: start, through: end, ooo: ooo)
            out["start"] = range.start
            out["end"] = range.end
        } else {
            out["start"] = start.ISO8601Format()
            out["end"] = (end > start ? end : start.addingTimeInterval(900)).ISO8601Format()
        }
        if ooo {
            out["outOfOfficeProperties"] = ["autoDeclineMode": declineMode,
                                            "declineMessage": declineMessage.isEmpty ? defaultDecline : declineMessage]
        } else {
            out["location"] = location
            out["description"] = notes
            if !calendarID.isEmpty { out["calendarId"] = calendarID }
        }
        return out
    }
}

extension Store {
    /// Saves words from a note as a reminder, or as a card on the first Trello list.
    func promote(_ text: String, to kind: CaptureKind, from note: VaultNote) async -> String {
        let title = String(text.prefix(200))
        let added: Bool
        if kind == .card {
            guard let list = boards.first?.lists?.first?.id else {
                show("No Trello list available.", isError: true)
                return "No Trello list available."
            }
            added = await write("POST", "/trello/cards",
                                ["name": title, "listId": list, "desc": "From Vault: \(note.relPath)"],
                                success: "Trello card added: \(title)")
        } else {
            added = await createReminder(title: title, listId: NewItemDefaults.reminderList, due: nil)
        }
        return added ? "\(kind == .card ? "Trello card" : "Reminder") added: \(title)" : "Couldn't add: \(title)"
    }
}
