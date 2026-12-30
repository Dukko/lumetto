// In-memory Screenshot Demo Mode data source.
// Activation is strictly gated under #if DEBUG so Release/App Store builds never include demo bypasses.
import Foundation

public enum DemoMode: Sendable {
    public static var isEnabled: Bool {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--demo") || args.contains("-demo") {
            return true
        }
        return ProcessInfo.processInfo.environment["LUMETTO_DEMO"] == "1"
        #else
        return false
        #endif
    }
}

public final class DemoDataSource: LumettoDataSource, @unchecked Sendable {
    public let mode: LumettoMode = .local
    public let vaultDisplayName = "Studio Vault"

    private let lock = NSLock()
    private let referenceDay: Date
    private var storedCalendars: [CalendarInfo] = []
    private var storedEvents: [Event] = []
    private var storedReminderLists: [ReminderList] = []
    private var storedReminders: [Reminder] = []
    private var storedBoards: [Board] = []
    private var storedCards: [Card] = []
    private var storedTimeblocks: [Timeblock] = []
    private var storedNotes: [LocalVaultNote] = []
    private var storedPins: [String: [String]] = [:]
    private var storedMirrorConfig: LocalMirrorConfig = LocalMirrorConfig(
        enabled: true,
        sourceCalendarId: "personal-primary",
        destinationCalendarId: "work-primary",
        bidirectional: false,
        label: "Busy",
        daysAhead: 30,
        clipToWorkHours: true,
        workStartHour: 9,
        workEndHour: 16
    )
    private var storedMirrorMappings: [String: MirrorMapping] = [:]
    private var nextEventSeq = 100
    private var nextReminderSeq = 100
    private var nextCardSeq = 100

    public init(referenceDate: Date = .now) {
        self.referenceDay = Calendar.current.startOfDay(for: referenceDate)
        seedData()
    }

    // MARK: - LumettoDataSource

    public func fetchOverview(start: Date, end: Date, days: Int, force: Bool) async throws -> Overview {
        lock.withLock {
            let filteredEvents = events(in: start..<end)
            let sources = Dictionary(uniqueKeysWithValues: Set(storedCalendars.map(\.account)).map { ($0, "demo") })
            let status = Status(
                obsidian: Status.Obsidian(connected: true, noteCount: storedNotes.count),
                google: nil,
                eventkit: Status.EventKitStatus(connected: true),
                trello: Status.Trello(configured: true)
            )
            return Overview(
                timeblocks: storedTimeblocks.sorted { ($0.start ?? "") < ($1.start ?? "") },
                status: status,
                calendar: CalendarData(events: filteredEvents, sources: sources),
                reminders: RemindersData(lists: storedReminderLists, items: sortedReminders(storedReminders)),
                trello: TrelloData(boards: storedBoards, cards: storedCards),
                errors: nil
            )
        }
    }

    public func fetchEvents(start: Date, end: Date) async throws -> CalendarData {
        lock.withLock {
            let sources = Dictionary(uniqueKeysWithValues: Set(storedCalendars.map(\.account)).map { ($0, "demo") })
            return CalendarData(events: events(in: start..<end), sources: sources)
        }
    }

    public func fetchCalendarSnapshot(from start: Date, to end: Date) -> (calendars: [CalendarInfo], events: [Event]) {
        lock.withLock {
            (storedCalendars, events(in: start..<end))
        }
    }

    public func fetchCalendars() async throws -> [CalendarInfo] {
        calendars()
    }

    public func calendars() -> [CalendarInfo] {
        lock.withLock { storedCalendars }
    }

    @discardableResult
    public func createEvent(_ input: CalendarEventInput) async throws -> Event {
        lock.withLock {
            nextEventSeq += 1
            let cal = resolveCalendar(account: input.account, calendarId: input.calendarId)
            let startStr: String
            let endStr: String
            if input.allDay {
                startStr = dayString(input.start)
                let adjustedEnd = input.end > input.start ? input.end : (Calendar.current.date(byAdding: .day, value: 1, to: input.start) ?? input.end)
                endStr = dayString(adjustedEnd)
            } else {
                startStr = input.start.ISO8601Format()
                endStr = input.end.ISO8601Format()
            }
            var notes = input.description
            if input.isMirror {
                let existing = notes ?? ""
                if !existing.localizedCaseInsensitiveContains(BusyMirrorEngine.noteMarker) {
                    notes = existing.isEmpty ? BusyMirrorEngine.noteMarker : "\(existing)\n\(BusyMirrorEngine.noteMarker)"
                }
            }
            let event = Event(
                id: "demo-event-\(nextEventSeq)",
                account: cal.account,
                sourceTitle: cal.sourceTitle,
                calendarId: cal.id,
                calendarName: cal.name,
                summary: input.summary,
                location: input.location,
                description: notes,
                start: startStr,
                end: endStr,
                allDay: input.allDay,
                eventType: "default",
                readOnly: false,
                isLumettoMirror: input.isMirror ? true : nil
            )
            storedEvents.append(event)
            return event
        }
    }

    @discardableResult
    public func updateEvent(account: String, calendarId: String, id: String, patch: [String: Any]) async throws -> Event? {
        try lock.withLock {
            guard let idx = storedEvents.firstIndex(where: { $0.id == id && ($0.account ?? account) == account && ($0.calendarId ?? calendarId) == calendarId })
                ?? storedEvents.firstIndex(where: { $0.id == id }) else {
                throw LocalCalendarService.Failure.notFound
            }
            var ev = storedEvents[idx]
            if let summary = patch["summary"] as? String { ev.summary = summary }
            if let location = patch["location"] as? String { ev.location = location.isEmpty ? nil : location }
            if let description = patch["description"] as? String { ev.description = description.isEmpty ? nil : description }
            if let allDay = patch["allDay"] as? Bool { ev.allDay = allDay }
            if let start = patch["start"] as? String { ev.start = start }
            if let end = patch["end"] as? String { ev.end = end }
            if let eventType = patch["eventType"] as? String { ev.eventType = eventType }
            if let color = patch["color"] as? String { ev.color = color.isEmpty ? nil : color }
            if let ooo = patch["outOfOfficeProperties"] as? [String: Any] {
                ev.outOfOfficeProperties = OOOProperties(
                    autoDeclineMode: ooo["autoDeclineMode"] as? String,
                    declineMessage: ooo["declineMessage"] as? String
                )
            }
            storedEvents[idx] = ev
            return ev
        }
    }

    public func deleteEvent(
        account: String,
        calendarId: String,
        id: String,
        scope: EventDeleteScope = .thisEvent,
        seriesEventId: String? = nil
    ) async throws {
        try lock.withLock {
            if let idx = storedEvents.firstIndex(where: { $0.id == id && ($0.account ?? account) == account && ($0.calendarId ?? calendarId) == calendarId })
                ?? storedEvents.firstIndex(where: { $0.id == id }) {
                let target = storedEvents[idx]
                if scope == .allEvents, let master = (seriesEventId?.isEmpty == false ? seriesEventId : target.seriesEventID) {
                    let removedIds = Set(storedEvents.filter { $0.seriesEventID == master || $0.id == id }.map(\.id))
                    storedEvents.removeAll { removedIds.contains($0.id) }
                    storedTimeblocks.removeAll { tb in
                        removedIds.contains(tb.eventId ?? "") || removedIds.contains(where: { tb.eventKey == "event:\(account):\($0)" })
                    }
                } else {
                    storedEvents.remove(at: idx)
                    storedTimeblocks.removeAll { $0.eventId == id || $0.eventKey == "event:\(account):\(id)" }
                }
            } else {
                throw LocalCalendarService.Failure.notFound
            }
        }
    }

    @discardableResult
    public func rsvpEvent(account: String, calendarId: String, id: String, response: String, scope: String) throws -> Event {
        try lock.withLock {
            guard let targetIdx = storedEvents.firstIndex(where: { $0.id == id }) else {
                throw LocalCalendarService.Failure.notFound
            }
            let recurringId = storedEvents[targetIdx].recurringEventId
            let indices: [Int]
            if scope == "all", let recurringId {
                indices = storedEvents.indices.filter { storedEvents[$0].recurringEventId == recurringId }
            } else {
                indices = [targetIdx]
            }
            for idx in indices {
                storedEvents[idx].myResponse = response
                if var attendees = storedEvents[idx].attendees {
                    for aIdx in attendees.indices where attendees[aIdx].isSelf == true {
                        attendees[aIdx].responseStatus = response
                    }
                    storedEvents[idx].attendees = attendees
                }
            }
            return storedEvents[targetIdx]
        }
    }

    public func fetchTrello() async throws -> TrelloData {
        lock.withLock {
            TrelloData(boards: storedBoards, cards: storedCards)
        }
    }

    @discardableResult
    public func createTrelloCard(name: String, listId: String, desc: String?, due: String?) async throws -> String {
        lock.withLock {
            nextCardSeq += 1
            let id = "demo-card-\(nextCardSeq)"
            let boardMatch = storedBoards.first { ($0.lists ?? []).contains { $0.id == listId } } ?? storedBoards.first
            let listMatch = boardMatch?.lists?.first { $0.id == listId } ?? boardMatch?.lists?.first
            let card = Card(
                id: id,
                name: name,
                desc: desc,
                due: due,
                dueComplete: false,
                boardId: boardMatch?.id,
                boardName: boardMatch?.name,
                listId: listMatch?.id ?? listId,
                listName: listMatch?.name,
                checklists: [],
                checkDone: 0,
                checkTotal: 0
            )
            storedCards.append(card)
            return id
        }
    }

    public func updateTrelloCard(id: String, fields: [String: Any]) async throws {
        lock.withLock {
            if fields["closed"] as? Bool == true {
                storedCards.removeAll { $0.id == id }
                return
            }
            guard let idx = storedCards.firstIndex(where: { $0.id == id }) else { return }
            var card = storedCards[idx]
            if let name = fields["name"] as? String { card.name = name }
            if let desc = fields["desc"] as? String { card.desc = desc }
            if let due = fields["due"] as? String {
                card.due = due.isEmpty ? nil : due
            } else if fields["due"] is NSNull {
                card.due = nil
            }
            if let dueComplete = fields["dueComplete"] as? Bool { card.dueComplete = dueComplete }
            if let listId = fields["listId"] as? String {
                card.listId = listId
                if let board = storedBoards.first(where: { ($0.lists ?? []).contains { $0.id == listId } }) {
                    card.boardId = board.id
                    card.boardName = board.name
                    card.listName = board.lists?.first { $0.id == listId }?.name
                }
            }
            storedCards[idx] = card
        }
    }

    public func toggleTrelloCheckItem(cardId: String, checkItemId: String, complete: Bool) async throws {
        lock.withLock {
            guard let cIdx = storedCards.firstIndex(where: { $0.id == cardId }),
                  var checklists = storedCards[cIdx].checklists else { return }
            var done = 0
            var total = 0
            for lIdx in checklists.indices {
                guard var items = checklists[lIdx].items else { continue }
                for iIdx in items.indices {
                    if items[iIdx].id == checkItemId {
                        items[iIdx].complete = complete
                    }
                    total += 1
                    if items[iIdx].complete == true { done += 1 }
                }
                checklists[lIdx].items = items
            }
            storedCards[cIdx].checklists = checklists
            storedCards[cIdx].checkDone = done
            storedCards[cIdx].checkTotal = total
        }
    }

    public func listTimeblockLinks() -> [Timeblock] {
        lock.withLock {
            storedTimeblocks.sorted { ($0.start ?? "") < ($1.start ?? "") }
        }
    }

    public func saveTimeblockLink(_ link: Timeblock) {
        lock.withLock {
            storedTimeblocks.removeAll { $0.eventKey == link.eventKey }
            storedTimeblocks.append(link)
        }
    }

    public func deleteTimeblockLink(eventKey: String) {
        lock.withLock {
            storedTimeblocks.removeAll { $0.eventKey == eventKey }
        }
    }

    public func markTimeblockCompleted(eventKey: String) {
        lock.withLock {
            if let idx = storedTimeblocks.firstIndex(where: { $0.eventKey == eventKey }) {
                storedTimeblocks[idx].completed = true
                let cardId = storedTimeblocks[idx].cardId
                if !cardId.isEmpty, let cIdx = storedCards.firstIndex(where: { $0.id == cardId }) {
                    storedCards[cIdx].dueComplete = true
                }
            }
        }
    }

    public func fetchServerEntitlements() async -> ServerEntitlements? {
        nil
    }

    // MARK: - Reminders

    public func fetchReminders() -> RemindersData {
        lock.withLock {
            RemindersData(lists: storedReminderLists, items: sortedReminders(storedReminders))
        }
    }

    @discardableResult
    public func createReminder(
        title: String,
        listId: String?,
        due: Date?,
        allDay: Bool = false,
        notes: String? = nil,
        recurrence: ReminderRecurrence? = nil
    ) -> Reminder {
        lock.withLock {
            nextReminderSeq += 1
            let list = storedReminderLists.first { $0.id == listId } ?? storedReminderLists.first
            let dueStr = due.map { allDay ? dayString($0) : $0.ISO8601Format() }
            let reminder = Reminder(
                id: "demo-rem-\(nextReminderSeq)",
                listId: list?.id,
                listTitle: list?.title ?? "Reminders",
                title: title,
                notes: notes?.isEmpty == true ? nil : notes,
                due: dueStr,
                allDay: due != nil ? allDay : nil,
                flagged: false,
                completed: false,
                recurrence: recurrence
            )
            storedReminders.append(reminder)
            return reminder
        }
    }

    public func updateReminder(
        id: String,
        title: String,
        listId: String?,
        due: Date?,
        allDay: Bool,
        notes: String?,
        completed: Bool,
        recurrence: ReminderRecurrence?
    ) {
        lock.withLock {
            guard let idx = storedReminders.firstIndex(where: { $0.id == id }) else { return }
            let list = storedReminderLists.first { $0.id == listId } ?? storedReminderLists.first { $0.id == storedReminders[idx].listId }
            var r = storedReminders[idx]
            r.title = title
            r.listId = list?.id ?? listId
            r.listTitle = list?.title ?? r.listTitle
            r.due = due.map { allDay ? dayString($0) : $0.ISO8601Format() }
            r.allDay = due != nil ? allDay : nil
            r.notes = notes?.isEmpty == true ? nil : notes
            r.completed = completed
            r.recurrence = recurrence
            storedReminders[idx] = r
        }
    }

    public func setReminderRecurrence(id: String, _ recurrence: ReminderRecurrence?) {
        lock.withLock {
            guard let idx = storedReminders.firstIndex(where: { $0.id == id }) else { return }
            storedReminders[idx].recurrence = recurrence
        }
    }

    public func rescheduleReminder(id: String, due: Date?, allDay: Bool) {
        lock.withLock {
            guard let idx = storedReminders.firstIndex(where: { $0.id == id }) else { return }
            storedReminders[idx].due = due.map { allDay ? dayString($0) : $0.ISO8601Format() }
            storedReminders[idx].allDay = due != nil ? allDay : nil
        }
    }

    public func setReminderCompleted(id: String, completed: Bool) {
        lock.withLock {
            guard let idx = storedReminders.firstIndex(where: { $0.id == id }) else { return }
            storedReminders[idx].completed = completed
        }
    }

    public func deleteReminder(id: String) {
        lock.withLock {
            storedReminders.removeAll { $0.id == id }
        }
    }

    // MARK: - Busy Mirroring

    public func loadMirrorConfig() -> LocalMirrorConfig {
        lock.withLock { storedMirrorConfig }
    }

    public func saveMirrorConfig(_ config: LocalMirrorConfig) {
        lock.withLock { storedMirrorConfig = config }
    }

    public func runMirror(config: LocalMirrorConfig, dryRun: Bool) -> (plan: MirrorReconcilePlan, errors: [String]) {
        lock.withLock {
            guard let srcCal = storedCalendars.first(where: { $0.id == config.sourceCalendarId }),
                  let dstCal = storedCalendars.first(where: { $0.id == config.destinationCalendarId }) else {
                return (MirrorReconcilePlan(toCreate: [], toUpdate: [], toDelete: [], prunedPastKeys: [], unchanged: 0),
                        ["Choose two demo calendars to preview mirroring."])
            }
            var pairs = [
                MirrorPair(
                    sourceAccount: srcCal.account,
                    sourceCalendarId: srcCal.id,
                    destinationAccount: dstCal.account,
                    destinationCalendarId: dstCal.id,
                    clipToWorkHours: config.clipToWorkHours,
                    workStartHour: config.workStartHour,
                    workEndHour: config.workEndHour
                )
            ]
            if config.bidirectional {
                pairs.append(MirrorPair(
                    sourceAccount: dstCal.account,
                    sourceCalendarId: dstCal.id,
                    destinationAccount: srcCal.account,
                    destinationCalendarId: srcCal.id,
                    clipToWorkHours: false
                ))
            }
            let plan = BusyMirrorEngine.reconcileMirrors(
                events: storedEvents,
                existingMappings: storedMirrorMappings,
                pairs: pairs,
                label: config.label,
                daysAhead: config.daysAhead,
                now: referenceDay
            )
            if !dryRun {
                for item in plan.toCreate {
                    nextEventSeq += 1
                    let evId = "demo-mirror-\(nextEventSeq)"
                    let cal = resolveCalendar(account: item.dstAccount, calendarId: item.dstCalendarId)
                    let ev = Event(
                        id: evId,
                        account: cal.account,
                        sourceTitle: cal.sourceTitle,
                        calendarId: cal.id,
                        calendarName: cal.name,
                        summary: item.label,
                        description: BusyMirrorEngine.noteMarker,
                        start: item.startISO,
                        end: item.endISO,
                        allDay: false,
                        eventType: "default",
                        readOnly: false,
                        isLumettoMirror: true
                    )
                    storedEvents.append(ev)
                    storedMirrorMappings[item.srcKey] = MirrorMapping(
                        dstAccount: item.dstAccount,
                        dstCalendarId: item.dstCalendarId,
                        dstEventId: evId,
                        start: item.startISO,
                        end: item.endISO
                    )
                }
                for item in plan.toUpdate {
                    if let idx = storedEvents.firstIndex(where: { $0.id == item.dstEventId }) {
                        storedEvents[idx].summary = item.label
                        storedEvents[idx].start = item.startISO
                        storedEvents[idx].end = item.endISO
                    }
                    storedMirrorMappings[item.srcKey] = MirrorMapping(
                        dstAccount: item.dstAccount,
                        dstCalendarId: item.dstCalendarId,
                        dstEventId: item.dstEventId,
                        start: item.startISO,
                        end: item.endISO
                    )
                }
                for item in plan.toDelete {
                    storedEvents.removeAll { $0.id == item.dstEventId }
                    storedMirrorMappings.removeValue(forKey: item.srcKey)
                }
                for pastKey in plan.prunedPastKeys {
                    storedMirrorMappings.removeValue(forKey: pastKey)
                }
            }
            return (plan, [])
        }
    }

    // MARK: - In-Memory Vault

    public func vaultBrowse(_ path: String) -> LocalVaultListing {
        lock.withLock {
            let clean = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let prefix = clean.isEmpty ? "" : clean + "/"
            var childFolders: [String: Int] = [:]
            var directNotes: [LocalVaultNote] = []

            for note in storedNotes {
                if !prefix.isEmpty && !note.relPath.hasPrefix(prefix) { continue }
                let remainder = prefix.isEmpty ? note.relPath : String(note.relPath.dropFirst(prefix.count))
                if let slash = remainder.firstIndex(of: "/") {
                    let sub = String(remainder[..<slash])
                    childFolders[sub, default: 0] += 1
                } else {
                    directNotes.append(note)
                }
            }

            var crumbs = [LocalVaultListing.Crumb(name: vaultDisplayName, path: "")]
            if !clean.isEmpty {
                var built = ""
                for part in clean.split(separator: "/").map(String.init) {
                    built = built.isEmpty ? part : "\(built)/\(part)"
                    crumbs.append(LocalVaultListing.Crumb(name: part, path: built))
                }
            }

            let folders = childFolders.keys.sorted().map { name in
                LocalVaultFolder(name: name, path: prefix + name, noteCount: childFolders[name] ?? 0)
            }
            let notes = directNotes.sorted { ($0.date ?? "") > ($1.date ?? "") }
            return LocalVaultListing(path: clean, crumbs: crumbs, folders: folders, notes: notes)
        }
    }

    public func vaultSearch(query: String, scope: String = "all", limit: Int = 30) -> [LocalVaultNote] {
        lock.withLock {
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let folderScope = scope.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let filtered = storedNotes.filter { note in
                if !folderScope.isEmpty && folderScope != "all" {
                    let topFolder = note.relPath.split(separator: "/").first.map { $0.lowercased() } ?? ""
                    if topFolder != folderScope { return false }
                }
                guard !q.isEmpty else { return true }
                let haystack = [note.title, note.relPath, note.folder, note.snippet, note.content ?? ""]
                    .joined(separator: " ")
                    .lowercased()
                return haystack.contains(q)
            }
            return Array(filtered.prefix(max(1, limit)))
        }
    }

    public func vaultRead(relPath: String) throws -> LocalVaultNote {
        try lock.withLock {
            guard let note = storedNotes.first(where: { $0.relPath == relPath }) else {
                throw LocalCalendarService.Failure.notFound
            }
            return note
        }
    }

    public func vaultMatch(
        itemKey: String,
        title: String,
        date: String
    ) -> (pinned: [LocalVaultNote], exact: [LocalVaultNote], previous: [LocalVaultNote]) {
        lock.withLock {
            let byPath = Dictionary(uniqueKeysWithValues: storedNotes.map { ($0.relPath, $0) })
            let pinned = (storedPins[itemKey] ?? []).compactMap { byPath[$0] }
            let pinnedSet = Set(pinned.map(\.relPath))

            let tokens = title.lowercased()
                .split { !$0.isLetter && !$0.isNumber }
                .map(String.init)
                .filter { $0.count >= 3 && !["the", "and", "for", "with", "meeting", "sync", "call"].contains($0) }

            guard !tokens.isEmpty else { return (pinned, [], []) }

            let dayPrefix = String(date.prefix(10))
            var exact: [LocalVaultNote] = []
            var previous: [LocalVaultNote] = []

            for note in storedNotes where !pinnedSet.contains(note.relPath) {
                let hay = "\(note.title) \(note.relPath) \(note.snippet)".lowercased()
                if tokens.contains(where: { hay.contains($0) }) {
                    if !dayPrefix.isEmpty && (note.date?.hasPrefix(dayPrefix) == true || note.relPath.contains(dayPrefix)) {
                        exact.append(note)
                    } else {
                        previous.append(note)
                    }
                }
            }
            return (pinned, exact, previous)
        }
    }

    @discardableResult
    public func vaultCreatePrepNote(
        title: String,
        date: String,
        body: String? = nil,
        itemKey: String
    ) -> LocalVaultNote {
        lock.withLock {
            let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Meeting Prep" : title.trimmingCharacters(in: .whitespacesAndNewlines)
            let day = date.isEmpty ? dayString(referenceDay) : String(date.prefix(10))
            let relPath = "Meeting Notes/\(day) - \(cleanTitle).md"
            let content = body ?? demoPrepDraftUnlocked(eventTitle: cleanTitle, eventDate: day, attendees: [])
            let actionItems = extractActionItems(from: content)
            let note = LocalVaultNote(
                relPath: relPath,
                folder: "Meeting Notes",
                title: "\(day) - \(cleanTitle)",
                date: day,
                snippet: firstSnippet(from: content),
                obsidianUri: "",
                content: content,
                actionItems: actionItems
            )
            if let existingIdx = storedNotes.firstIndex(where: { $0.relPath == relPath }) {
                storedNotes[existingIdx] = note
            } else {
                storedNotes.append(note)
            }
            if !itemKey.isEmpty {
                var list = storedPins[itemKey] ?? []
                if !list.contains(relPath) { list.append(relPath) }
                storedPins[itemKey] = list
            }
            return note
        }
    }

    @discardableResult
    public func vaultSetPinned(itemKey: String, relPath: String, pinned: Bool) -> [String] {
        lock.withLock {
            var list = storedPins[itemKey] ?? []
            if pinned {
                if !list.contains(relPath) { list.append(relPath) }
            } else {
                list.removeAll { $0 == relPath }
            }
            storedPins[itemKey] = list
            return list
        }
    }

    public func vaultPinnedNotes(itemKey: String) -> [LocalVaultNote] {
        lock.withLock {
            let byPath = Dictionary(uniqueKeysWithValues: storedNotes.map { ($0.relPath, $0) })
            return (storedPins[itemKey] ?? []).compactMap { byPath[$0] }
        }
    }

    // MARK: - Demo AI Helpers

    public func demoPrepDraft(eventTitle: String, eventDate: String, eventTimeRange: String? = nil, attendees: [String]) -> String {
        lock.withLock {
            demoPrepDraftUnlocked(eventTitle: eventTitle, eventDate: eventDate, eventTimeRange: eventTimeRange, attendees: attendees)
        }
    }

    public func demoChatReply(prompt: String, visibleEvents: [Event], openTasks: [String]) -> String {
        let lower = prompt.lowercased()
        let eventLines = visibleEvents
            .filter { $0.allDay != true && $0.isLumettoMirror != true }
            .prefix(4)
            .map { "- \($0.summary ?? "Untitled")" }
        let taskLines = openTasks.prefix(3).map { "- \($0)" }

        if lower.contains("free") || lower.contains("slot") {
            return """
            You have clear focus windows today:

            - **11:00 AM – 12:15 PM** (75 min)
            - **1:00 PM – 2:00 PM** (60 min)
            - **2:45 PM – 4:00 PM** (75 min)

            Want to drop **Review pricing page copy** into the 11:00 AM block?
            """
        }

        if lower.contains("task") {
            let list = taskLines.isEmpty ? "- No open tasks found." : taskLines.joined(separator: "\n")
            return """
            Top open items to focus on:

            \(list)

            Start with the overdue draft, then protect your 4:00 PM core sync block.
            """
        }

        let summary = eventLines.isEmpty ? "- Light calendar today." : eventLines.joined(separator: "\n")
        return """
        Here is your snapshot for today:

        \(summary)

        You have a 75-minute gap at **11:00 AM** and another at **2:45 PM**. Keep **Lunch with Maya** protected — it is already mirrored as **Busy** on your Work calendar.
        """
    }

    // MARK: - Seeding

    private func seedData() {
        let workCal = CalendarInfo(id: "work-primary", account: "work", name: "Work", sourceTitle: "Work", color: "#c76565", writable: true, readOnly: false)
        let teamCal = CalendarInfo(id: "work-team", account: "work", name: "Product Team", sourceTitle: "Work", color: "#d49a3a", writable: true, readOnly: false)
        let personalCal = CalendarInfo(id: "personal-primary", account: "personal", name: "Personal", sourceTitle: "Personal", color: "#5b9a72", writable: true, readOnly: false)
        let icloudCal = CalendarInfo(id: "icloud-family", account: "icloud", name: "Home & Travel", sourceTitle: "iCloud", color: "#6b8fb8", writable: true, readOnly: false)
        storedCalendars = [workCal, teamCal, personalCal, icloudCal]

        let todayStr = dayOffsetString(0)
        let yesterdayStr = dayOffsetString(-1)
        let tomorrowStr = dayOffsetString(1)

        let samSelf = EventPerson(name: "Sam Chen", email: "sam@northstar.studio", responseStatus: "accepted", isSelf: true)
        let maya = EventPerson(name: "Maya Lin", email: "maya@northstar.studio", responseStatus: "accepted", isSelf: false)
        let alex = EventPerson(name: "Alex Rivera", email: "alex@northstar.studio", responseStatus: "accepted", isSelf: false)
        let jordan = EventPerson(name: "Jordan Patel", email: "jordan@acme.co", responseStatus: "accepted", isSelf: false)
        let samNeedsAction = EventPerson(name: "Sam Chen", email: "sam@northstar.studio", responseStatus: "needsAction", isSelf: true)

        func makeTimed(
            id: String,
            cal: CalendarInfo,
            dayOffset: Int,
            startHour: Int,
            startMin: Int,
            endHour: Int,
            endMin: Int,
            summary: String,
            location: String? = nil,
            description: String? = nil,
            myResponse: String? = nil,
            organizer: EventPerson? = nil,
            attendees: [EventPerson]? = nil,
            recurringEventId: String? = nil,
            isMirror: Bool = false
        ) -> Event {
            let s = at(dayOffset: dayOffset, hour: startHour, minute: startMin)
            let e = at(dayOffset: dayOffset, hour: endHour, minute: endMin)
            return Event(
                id: id,
                account: cal.account,
                sourceTitle: cal.sourceTitle,
                calendarId: cal.id,
                calendarName: cal.name,
                summary: summary,
                location: location,
                description: isMirror ? BusyMirrorEngine.noteMarker : description,
                start: s.ISO8601Format(),
                end: e.ISO8601Format(),
                allDay: false,
                eventType: "default",
                readOnly: false,
                myResponse: myResponse,
                organizer: organizer,
                attendees: attendees,
                recurringEventId: recurringEventId,
                isLumettoMirror: isMirror ? true : nil
            )
        }

        storedEvents = [
            // All-day spanning bar (Today through Today+2; exclusive end Today+3)
            Event(
                id: "demo-sprint-bar",
                account: teamCal.account,
                sourceTitle: teamCal.sourceTitle,
                calendarId: teamCal.id,
                calendarName: teamCal.name,
                summary: "Q2 Design Sprint",
                description: "Three-day focus sprint covering onboarding, timeline density, and launch prep.",
                start: dayOffsetString(0),
                end: dayOffsetString(3),
                allDay: true,
                eventType: "default",
                readOnly: false
            ),
            // Single-day all-day event (Tomorrow)
            Event(
                id: "demo-rc-freeze",
                account: workCal.account,
                sourceTitle: workCal.sourceTitle,
                calendarId: workCal.id,
                calendarName: workCal.name,
                summary: "Release candidate freeze",
                start: dayOffsetString(1),
                end: dayOffsetString(2),
                allDay: true,
                eventType: "default",
                readOnly: false
            ),

            // Yesterday (-1)
            makeTimed(id: "demo-y-arch", cal: workCal, dayOffset: -1, startHour: 9, startMin: 30, endHour: 10, endMin: 15,
                      summary: "Architecture sync", location: "https://meet.google.com/abc-defg-hij",
                      description: "Confirm EventKit caching boundaries and offline edits."),
            makeTimed(id: "demo-y-debrief", cal: teamCal, dayOffset: -1, startHour: 13, startMin: 0, endHour: 14, endMin: 0,
                      summary: "User interview debrief", description: "Synthesize notes from four calendar-switcher sessions."),
            makeTimed(id: "demo-y-grocery", cal: personalCal, dayOffset: -1, startHour: 17, startMin: 30, endHour: 18, endMin: 30,
                      summary: "Grocery pickup", location: "Fresh Market"),

            // Today (0)
            makeTimed(id: "demo-t-standup", cal: workCal, dayOffset: 0, startHour: 9, startMin: 0, endHour: 9, endMin: 30,
                      summary: "Daily design standup", location: "https://meet.google.com/abc-defg-hij",
                      description: "Quick blockers check and priority alignment.",
                      myResponse: "accepted", organizer: maya, attendees: [maya, alex, samSelf],
                      recurringEventId: "demo-series-standup"),
            makeTimed(id: "demo-design-critique", cal: workCal, dayOffset: 0, startHour: 10, startMin: 0, endHour: 11, endMin: 0,
                      summary: "Design critique", location: "Studio B · Zoom",
                      description: "Review onboarding flow, timeline density, and dark-mode contrast before Friday freeze.",
                      myResponse: "accepted", organizer: maya, attendees: [maya, alex, samSelf]),
            makeTimed(id: "demo-t-lunch", cal: personalCal, dayOffset: 0, startHour: 12, startMin: 15, endHour: 13, endMin: 0,
                      summary: "Lunch with Maya", location: "Caffè Verde"),
            makeTimed(id: "demo-t-lunch-mirror", cal: workCal, dayOffset: 0, startHour: 12, startMin: 15, endHour: 13, endMin: 0,
                      summary: "Busy", isMirror: true),
            makeTimed(id: "demo-t-onboarding", cal: workCal, dayOffset: 0, startHour: 14, startMin: 0, endHour: 14, endMin: 45,
                      summary: "Client onboarding", location: "https://zoom.us/j/5551234567",
                      description: "Walk through initial setup and calendar mirroring workflow.",
                      myResponse: "needsAction", organizer: jordan, attendees: [jordan, samNeedsAction]),
            makeTimed(id: "demo-focus-sync", cal: teamCal, dayOffset: 0, startHour: 16, startMin: 0, endHour: 17, endMin: 0,
                      summary: "Focus: Core sync", description: "Linked to Trello card: Review pricing page copy."),
            makeTimed(id: "demo-t-run", cal: icloudCal, dayOffset: 0, startHour: 18, startMin: 15, endHour: 19, endMin: 0,
                      summary: "Evening run", location: "Riverfront Trail"),

            // Tomorrow (+1)
            makeTimed(id: "demo-p1-standup", cal: workCal, dayOffset: 1, startHour: 9, startMin: 0, endHour: 9, endMin: 30,
                      summary: "Daily design standup", location: "https://meet.google.com/abc-defg-hij",
                      myResponse: "accepted", organizer: maya, attendees: [maya, alex, samSelf],
                      recurringEventId: "demo-series-standup"),
            makeTimed(id: "demo-p1-1on1", cal: workCal, dayOffset: 1, startHour: 10, startMin: 30, endHour: 11, endMin: 30,
                      summary: "1:1 with Alex", location: "Room 4A",
                      description: "Discuss roadmap milestones and App Store screenshot review.",
                      myResponse: "accepted", organizer: alex, attendees: [alex, samSelf]),
            makeTimed(id: "demo-p1-roadmap", cal: teamCal, dayOffset: 1, startHour: 13, startMin: 30, endHour: 14, endMin: 30,
                      summary: "Roadmap review", description: "Scope Q3 widget ideas and keyboard shortcuts."),
            makeTimed(id: "demo-p1-dentist", cal: personalCal, dayOffset: 1, startHour: 16, startMin: 30, endHour: 17, endMin: 15,
                      summary: "Dentist checkup", location: "Harbor Dental"),
            makeTimed(id: "demo-p1-dentist-mirror", cal: workCal, dayOffset: 1, startHour: 16, startMin: 30, endHour: 17, endMin: 15,
                      summary: "Busy", isMirror: true),

            // Day +2
            makeTimed(id: "demo-p2-standup", cal: workCal, dayOffset: 2, startHour: 9, startMin: 0, endHour: 9, endMin: 30,
                      summary: "Daily design standup", location: "https://meet.google.com/abc-defg-hij",
                      myResponse: "accepted", organizer: maya, attendees: [maya, alex, samSelf],
                      recurringEventId: "demo-series-standup"),
            makeTimed(id: "demo-p2-weekly", cal: teamCal, dayOffset: 2, startHour: 11, startMin: 0, endHour: 12, endMin: 0,
                      summary: "Weekly planning", description: "Lock sprint priorities and owners."),
            makeTimed(id: "demo-p2-usability", cal: workCal, dayOffset: 2, startHour: 14, startMin: 0, endHour: 15, endMin: 0,
                      summary: "Prototype usability test", location: "Studio Lab"),
            // Collapsed multi-calendar duplicate on both Work and Product Team
            makeTimed(id: "demo-p2-allhands-w", cal: workCal, dayOffset: 2, startHour: 15, startMin: 30, endHour: 16, endMin: 0,
                      summary: "All-hands kickoff", location: "Main Hall"),
            makeTimed(id: "demo-p2-allhands-t", cal: teamCal, dayOffset: 2, startHour: 15, startMin: 30, endHour: 16, endMin: 0,
                      summary: "All-hands kickoff", location: "Main Hall"),
            makeTimed(id: "demo-p2-dinner", cal: icloudCal, dayOffset: 2, startHour: 19, startMin: 0, endHour: 20, endMin: 30,
                      summary: "Dinner with Elena", location: "Osteria Nove"),

            // Day +3
            makeTimed(id: "demo-p3-retro", cal: teamCal, dayOffset: 3, startHour: 10, startMin: 0, endHour: 11, endMin: 0,
                      summary: "Sprint retro", description: "Reflect on what shipped cleanly and what to simplify."),
            makeTimed(id: "demo-p3-coffee", cal: personalCal, dayOffset: 3, startHour: 15, startMin: 0, endHour: 15, endMin: 45,
                      summary: "Coffee with Sam", location: "Roastery Corner"),

            // Day +4
            makeTimed(id: "demo-p4-farmers", cal: icloudCal, dayOffset: 4, startHour: 9, startMin: 30, endHour: 11, endMin: 0,
                      summary: "Farmers market", location: "Central Square"),
            makeTimed(id: "demo-p4-walkthrough", cal: workCal, dayOffset: 4, startHour: 11, startMin: 0, endHour: 12, endMin: 0,
                      summary: "Release checklist walkthrough", description: "Final metadata, screenshots, and privacy checks."),
        ]

        storedMirrorMappings = [
            "personal:demo-t-lunch": MirrorMapping(
                dstAccount: workCal.account,
                dstCalendarId: workCal.id,
                dstEventId: "demo-t-lunch-mirror",
                start: at(dayOffset: 0, hour: 12, minute: 15).ISO8601Format(),
                end: at(dayOffset: 0, hour: 13, minute: 0).ISO8601Format()
            ),
            "personal:demo-p1-dentist": MirrorMapping(
                dstAccount: workCal.account,
                dstCalendarId: workCal.id,
                dstEventId: "demo-p1-dentist-mirror",
                start: at(dayOffset: 1, hour: 16, minute: 30).ISO8601Format(),
                end: at(dayOffset: 1, hour: 17, minute: 15).ISO8601Format()
            ),
        ]

        // Reminders (3 lists, 10 items)
        let remWork = ReminderList(id: "demo-rem-list-work", title: "Work", color: "#c76565")
        let remPersonal = ReminderList(id: "demo-rem-list-personal", title: "Personal", color: "#5b9a72")
        let remErrands = ReminderList(id: "demo-rem-list-errands", title: "Errands", color: "#6b8fb8")
        storedReminderLists = [remWork, remPersonal, remErrands]

        storedReminders = [
            Reminder(id: "demo-rem-1", listId: remWork.id, listTitle: remWork.title, title: "Send Q2 draft to Maya",
                     notes: "Include updated timeline metrics before standup.", due: at(dayOffset: -1, hour: 17, minute: 0).ISO8601Format(),
                     allDay: false, flagged: true, completed: false),
            Reminder(id: "demo-rem-2", listId: remWork.id, listTitle: remWork.title, title: "Share design critique slides",
                     notes: "Highlight dark-mode surface contrast.", due: at(dayOffset: 0, hour: 10, minute: 0).ISO8601Format(),
                     allDay: false, flagged: true, completed: false),
            Reminder(id: "demo-rem-3", listId: remErrands.id, listTitle: remErrands.title, title: "Pick up espresso beans",
                     due: at(dayOffset: 0, hour: 17, minute: 30).ISO8601Format(), allDay: false, flagged: false, completed: false),
            Reminder(id: "demo-rem-4", listId: remPersonal.id, listTitle: remPersonal.title, title: "Water balcony plants",
                     due: dayOffsetString(0), allDay: true, flagged: false, completed: false,
                     recurrence: ReminderRecurrence(frequency: .weekly, interval: 1, weekdays: [2, 5])),
            Reminder(id: "demo-rem-5", listId: remWork.id, listTitle: remWork.title, title: "Renew domain SSL check",
                     due: at(dayOffset: 1, hour: 11, minute: 0).ISO8601Format(), allDay: false, flagged: false, completed: false),
            Reminder(id: "demo-rem-6", listId: remErrands.id, listTitle: remErrands.title, title: "Drop off library books",
                     due: dayOffsetString(1), allDay: true, flagged: false, completed: false),
            Reminder(id: "demo-rem-7", listId: remPersonal.id, listTitle: remPersonal.title, title: "Book train tickets",
                     notes: "Weekend coast trip with Elena.", due: at(dayOffset: 3, hour: 12, minute: 0).ISO8601Format(),
                     allDay: false, flagged: true, completed: false),
            Reminder(id: "demo-rem-8", listId: remWork.id, listTitle: remWork.title, title: "Audit release notes wording",
                     due: dayOffsetString(4), allDay: true, flagged: false, completed: false),
            Reminder(id: "demo-rem-9", listId: remPersonal.id, listTitle: remPersonal.title, title: "Organize travel photo album",
                     due: nil, allDay: nil, flagged: false, completed: false),
            Reminder(id: "demo-rem-10", listId: remErrands.id, listTitle: remErrands.title, title: "Buy spare USB-C cable",
                     due: nil, allDay: nil, flagged: false, completed: false),
        ]

        // Trello (2 boards, 7 cards)
        let launchBoard = Board(
            id: "demo-board-launch",
            name: "Product Launch",
            lists: [
                BoardList(id: "demo-list-todo", name: "To Do"),
                BoardList(id: "demo-list-doing", name: "In Progress"),
                BoardList(id: "demo-list-done", name: "Done"),
            ]
        )
        let opsBoard = Board(
            id: "demo-board-ops",
            name: "Studio Ops",
            lists: [
                BoardList(id: "demo-list-backlog", name: "Backlog"),
                BoardList(id: "demo-list-week", name: "This Week"),
            ]
        )
        storedBoards = [launchBoard, opsBoard]

        storedCards = [
            Card(
                id: "demo-card-1",
                name: "Finalize App Store shots",
                desc: "Export 6.9-inch iPhone and 16:10 macOS captures using clean demo workspace.",
                due: at(dayOffset: 0, hour: 15, minute: 0).ISO8601Format(),
                dueComplete: false,
                boardId: launchBoard.id,
                boardName: launchBoard.name,
                listId: "demo-list-doing",
                listName: "In Progress",
                checklists: [
                    Checklist(id: "demo-cl-1", name: "Screenshots", items: [
                        CheckItem(id: "demo-ci-1", name: "Today timeline", complete: true),
                        CheckItem(id: "demo-ci-2", name: "3-day week view", complete: true),
                        CheckItem(id: "demo-ci-3", name: "Vault & AI prep", complete: false),
                    ])
                ],
                checkDone: 2,
                checkTotal: 3
            ),
            Card(
                id: "demo-card-2",
                name: "Review pricing page copy",
                desc: "Double-check free local-first copy and Pro trial clarity.",
                due: at(dayOffset: 0, hour: 17, minute: 0).ISO8601Format(),
                dueComplete: false,
                boardId: launchBoard.id,
                boardName: launchBoard.name,
                listId: "demo-list-doing",
                listName: "In Progress",
                checklists: [
                    Checklist(id: "demo-cl-2", name: "Sections", items: [
                        CheckItem(id: "demo-ci-4", name: "Monthly vs Yearly", complete: true),
                        CheckItem(id: "demo-ci-5", name: "Lifetime option", complete: false),
                    ])
                ],
                checkDone: 1,
                checkTotal: 2
            ),
            Card(
                id: "demo-card-3",
                name: "Prepare Friday demo",
                desc: "Script a five-minute walkthrough covering Busy Mirroring and Auto-Schedule.",
                due: at(dayOffset: 2, hour: 14, minute: 0).ISO8601Format(),
                dueComplete: false,
                boardId: launchBoard.id,
                boardName: launchBoard.name,
                listId: "demo-list-todo",
                listName: "To Do"
            ),
            Card(
                id: "demo-card-4",
                name: "Verify privacy nutrition labels",
                desc: "Confirm zero tracking and local-only defaults across iOS and macOS.",
                due: at(dayOffset: 4, hour: 12, minute: 0).ISO8601Format(),
                dueComplete: false,
                boardId: launchBoard.id,
                boardName: launchBoard.name,
                listId: "demo-list-todo",
                listName: "To Do"
            ),
            Card(
                id: "demo-card-5",
                name: "Clean up archive tags",
                desc: "Consolidate old sprint labels in Studio Ops.",
                due: nil,
                dueComplete: false,
                boardId: opsBoard.id,
                boardName: opsBoard.name,
                listId: "demo-list-backlog",
                listName: "Backlog"
            ),
            Card(
                id: "demo-card-6",
                name: "Test dark mode contrast tokens",
                desc: "Verify readable text across Brass, Midnight, and Paper themes.",
                due: at(dayOffset: 1, hour: 16, minute: 0).ISO8601Format(),
                dueComplete: false,
                boardId: opsBoard.id,
                boardName: opsBoard.name,
                listId: "demo-list-week",
                listName: "This Week"
            ),
            Card(
                id: "demo-card-7",
                name: "Publish beta changelog",
                desc: "Posted summary of WeekView pinch-to-zoom and icon updates.",
                due: at(dayOffset: -2, hour: 18, minute: 0).ISO8601Format(),
                dueComplete: true,
                boardId: launchBoard.id,
                boardName: launchBoard.name,
                listId: "demo-list-done",
                listName: "Done"
            ),
        ]

        // Linked time-block for today's "Focus: Core sync"
        storedTimeblocks = [
            Timeblock(
                eventKey: "event:work:demo-focus-sync",
                cardId: "demo-card-2",
                cardName: "Review pricing page copy",
                completed: false,
                source: "trello",
                eventId: "demo-focus-sync",
                account: "work",
                calendarId: "work-team",
                summary: "Focus: Core sync",
                start: at(dayOffset: 0, hour: 16, minute: 0).ISO8601Format(),
                end: at(dayOffset: 0, hour: 17, minute: 0).ISO8601Format()
            )
        ]

        // In-memory Markdown Vault
        let critiquePath = "Meeting Notes/\(todayStr) - Design critique.md"
        let critiqueBody = """
        # Design critique — \(todayStr)

        Design critique: \(todayStr), with Maya
        Goal: lock timeline spacing and contrast before Friday's release candidate freeze.

        1. Timeline density (10 min): walk through 3-day WeekView spacing on iPhone and macOS. Anything still cramped?
        2. Contrast tokens (10 min): check Brass, Midnight, and Paper legibility plus dark-mode muted chips.
        3. Privacy Shield & frames (10 min): verify Busy block hatching and confirm updated onboarding frames and 6.9-inch screenshot captions.

        Good to know:
        - Release candidate freeze is Friday.
        - Maya owns updated onboarding frames.
        """

        let archPath = "Meeting Notes/\(yesterdayStr) - Architecture sync.md"
        let archBody = """
        # Architecture sync — \(yesterdayStr)

        ## Summary
        Aligned on local-first EventKit caching, direct Trello sync, and keeping CloudKit strictly for private preference syncing.

        ## Action items
        - [ ] Document retry backoff for offline Trello edits
        - [ ] Verify multi-day all-day spanning bar math
        """

        let launchPath = "Projects/Q2 Launch Checklist.md"
        let launchBody = """
        # Q2 Launch Checklist

        Everything needed for a calm, clean launch day.

        ## Milestones
        - [ ] Capture final iOS and macOS App Store screenshots
        - [ ] Verify StoreKit 2 trial & lifetime pricing sheet
        - [ ] Review privacy policy & support links on lumetto.dev
        - [ ] Send TestFlight release note to beta testers
        """

        let roadmapPath = "Projects/Smart Scheduling Spec.md"
        let roadmapBody = """
        # Smart Scheduling Spec

        Breaks large tasks into 30–120 minute focus chunks across free daytime windows while honoring mirrored Busy blocks and declined invites.

        ## Next steps
        - [ ] Tune buffer defaults around lunch hours
        - [ ] Add quick reschedule confirmation banner
        """

        let mayaPath = "People/Maya Lin.md"
        let mayaBody = """
        # Maya Lin

        Design lead at Northstar Studio. Prefers concise written agendas before design critiques.

        ## Follow-ups
        - [ ] Share Q2 draft ahead of \(tomorrowStr) standup
        """

        storedNotes = [
            LocalVaultNote(
                relPath: critiquePath,
                folder: "Meeting Notes",
                title: "Design critique",
                date: todayStr,
                snippet: "Final visual review before Friday's release candidate freeze. Focus on timeline density and contrast.",
                obsidianUri: "",
                content: critiqueBody,
                actionItems: extractActionItems(from: critiqueBody)
            ),
            LocalVaultNote(
                relPath: archPath,
                folder: "Meeting Notes",
                title: "Architecture sync",
                date: yesterdayStr,
                snippet: "Aligned on local-first EventKit caching and private CloudKit preference syncing.",
                obsidianUri: "",
                content: archBody,
                actionItems: extractActionItems(from: archBody)
            ),
            LocalVaultNote(
                relPath: launchPath,
                folder: "Projects",
                title: "Q2 Launch Checklist",
                date: todayStr,
                snippet: "Screenshots, StoreKit 2 pricing sheet, privacy checks, and TestFlight release notes.",
                obsidianUri: "",
                content: launchBody,
                actionItems: extractActionItems(from: launchBody)
            ),
            LocalVaultNote(
                relPath: roadmapPath,
                folder: "Projects",
                title: "Smart Scheduling Spec",
                date: yesterdayStr,
                snippet: "Breaks large tasks into 30–120 minute focus chunks while honoring Busy blocks.",
                obsidianUri: "",
                content: roadmapBody,
                actionItems: extractActionItems(from: roadmapBody)
            ),
            LocalVaultNote(
                relPath: mayaPath,
                folder: "People",
                title: "Maya Lin",
                date: todayStr,
                snippet: "Design lead at Northstar Studio. Prefers concise agendas before critiques.",
                obsidianUri: "",
                content: mayaBody,
                actionItems: extractActionItems(from: mayaBody)
            ),
        ]

        storedPins = [
            "vault:pinned": [critiquePath, launchPath],
            "event:work:demo-design-critique": [critiquePath],
        ]
    }

    // MARK: - Helpers

    private func resolveCalendar(account: String, calendarId: String?) -> CalendarInfo {
        if let cid = calendarId, let match = storedCalendars.first(where: { $0.id == cid }) {
            return match
        }
        return storedCalendars.first(where: { $0.account == account }) ?? storedCalendars[0]
    }

    private func events(in range: Range<Date>) -> [Event] {
        storedEvents.filter { ev in
            guard let s = ev.startDate, let e = ev.endDate else { return false }
            return s < range.upperBound && e > range.lowerBound
        }.sorted { ($0.start ?? "") < ($1.start ?? "") }
    }

    private func sortedReminders(_ items: [Reminder]) -> [Reminder] {
        items.sorted { lhs, rhs in
            let lDone = lhs.completed == true ? 1 : 0
            let rDone = rhs.completed == true ? 1 : 0
            if lDone != rDone { return lDone < rDone }
            let lDue = lhs.due ?? "9999-12-31T00:00:00Z"
            let rDue = rhs.due ?? "9999-12-31T00:00:00Z"
            if lDue != rDue { return lDue < rDue }
            return (lhs.title ?? "").localizedCaseInsensitiveCompare(rhs.title ?? "") == .orderedAscending
        }
    }

    private func at(dayOffset: Int, hour: Int, minute: Int) -> Date {
        let cal = Calendar.current
        let day = cal.date(byAdding: .day, value: dayOffset, to: referenceDay)!
        return cal.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
    }

    private func dayOffsetString(_ offset: Int) -> String {
        let day = Calendar.current.date(byAdding: .day, value: offset, to: referenceDay)!
        return dayString(day)
    }

    private func dayString(_ date: Date) -> String {
        DateParser.day.string(from: date)
    }

    private func extractActionItems(from markdown: String) -> [String] {
        markdown
            .components(separatedBy: .newlines)
            .compactMap { line -> String? in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("- [ ] ") {
                    return String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                }
                return nil
            }
    }

    private func firstSnippet(from markdown: String) -> String {
        markdown
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("- [") } ?? ""
    }

    private func demoPrepDraftUnlocked(eventTitle: String, eventDate: String, eventTimeRange: String? = nil, attendees: [String]) -> String {
        let who = attendees.isEmpty ? "the team" : attendees.joined(separator: ", ")
        let when: String
        if let range = eventTimeRange?.trimmingCharacters(in: .whitespacesAndNewlines), !range.isEmpty {
            when = "\(eventDate), \(range)"
        } else {
            when = eventDate
        }
        return """
        \(eventTitle): \(when), with \(who)
        Goal: leave with clear next steps and open blockers resolved before wrapping.

        1. Scope and goal (5 min): align on the one outcome that matters most from this session.
        2. Walkthrough and blockers (15 min): review progress from Studio Vault notes and open tasks. What still needs a decision before Friday's freeze?
        3. Wrap-up (5 min): confirm who owns each follow-up and whether any calendar holds are still unscheduled.

        Good to know:
        - Drafted from Studio Vault notes and open tasks.
        - Release freeze is Friday.
        """
    }
}
