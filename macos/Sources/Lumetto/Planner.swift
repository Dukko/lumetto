// "Organize my day" and auto-scheduling one task in blocks. The server proposes the times and
// nothing is booked until you say so. Shared with the iOS app, so no AppKit or UIKit here.
import SwiftUI

/// What to find time for.
enum PlanRequest: Hashable {
    /// Tasks into one day's free time, or into the stretch given.
    case day(window: DateInterval?)
    /// One card or reminder, split into blocks over the next two weeks.
    case task(TaskItem)

    var title: String {
        switch self {
        case .day(nil): "Organize my day"
        case .day: "Plan tasks"
        case .task: "Auto-schedule"
        }
    }
}

/// A block the server suggests.
struct Proposal: Identifiable {
    var id: Int
    var title: String
    var detail: String
    var start: Date
    var end: Date
    /// The server's own strings, sent back as they came.
    var startRaw: String
    var endRaw: String
    var source: String?
    var taskID: String?
    /// An iCloud event in the way. The server can't see those calendars.
    var clash: String?
}

func planLength(_ minutes: Int) -> String {
    let hours = minutes / 60, rest = minutes % 60
    if hours == 0 { return "\(rest) min" }
    return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
}

private struct DayReply: Decodable {
    struct Block: Decodable {
        var taskId: String?
        var source: String?
        var title: String
        var listLabel: String?
        var start: String
        var end: String
        var durationMinutes: Int?
        var estimatedMinutes: Int?
        var isPartial: Bool?
        var reason: String?
    }
    struct Left: Decodable {
        var title: String
        var reason: String?
        var estimatedMinutes: Int?
    }
    var date: String?
    var blocks: [Block]
    var unscheduled: [Left]?
}

private struct ChunkReply: Decodable {
    struct Chunk: Decodable {
        var start: String
        var end: String
        var durationMinutes: Int?
    }
    var chunks: [Chunk]
    var scheduledMinutes: Int?
    var requestedMinutes: Int?
    var remainingMinutes: Int?
}

private struct BookReply: Decodable {
    struct Made: Decodable { var id: String; var calendarId: String? }
    struct Link: Decodable { var eventKey: String? }
    struct UpdatedCard: Decodable { var cardId: String; var due: String?; var previousDue: String? }
    var created: [Made]?
    var focusCreated: [Made]?
    var updatedCards: [UpdatedCard]?
    var links: [Link]?
    var errors: [String]?
}

@MainActor
final class PlanModel: ObservableObject {
    let request: PlanRequest

    /// "account::calendar", empty until one is picked.
    @Published var calendarKey = ""
    @Published var addFocusTime: Bool = NewItemDefaults.autoFocusTime
    @Published var focusCalendarKey = ""
    private var dayEvents: [Event] = []
    // Organizing a day.
    @Published var day: Date?
    @Published var from: Date
    @Published var to: Date
    @Published var lookahead = 14
    @Published var sources = "all"
    @Published var undated = true
    private var adjustingHours = false
    @Published var workStart: Int {
        didSet {
            guard !adjustingHours else { return }
            adjustingHours = true
            let clamped = OrganizeWorkHours.clamped(start: workStart, end: max(workStart + 1, workEnd))
            if workStart != clamped.start { workStart = clamped.start }
            if workEnd != clamped.end { workEnd = clamped.end }
            UserDefaults.standard.set(workStart, forKey: "organize.workStart")
            UserDefaults.standard.set(workEnd, forKey: "organize.workEnd")
            adjustingHours = false
        }
    }
    @Published var workEnd: Int {
        didSet {
            guard !adjustingHours else { return }
            adjustingHours = true
            let s = min(workStart, max(5, workEnd - 1))
            let clamped = OrganizeWorkHours.clamped(start: s, end: workEnd)
            if workStart != clamped.start { workStart = clamped.start }
            if workEnd != clamped.end { workEnd = clamped.end }
            UserDefaults.standard.set(workStart, forKey: "organize.workStart")
            UserDefaults.standard.set(workEnd, forKey: "organize.workEnd")
            adjustingHours = false
        }
    }
    // One task.
    @Published var minutes = 120
    @Published var shortest = 30
    @Published var longest = 120
    @Published var hasDeadline: Bool
    @Published var deadline: Date

    @Published private(set) var proposals: [Proposal] = []
    @Published var picked: Set<Int> = []
    @Published private(set) var leftOver: [String] = []
    @Published private(set) var summary = ""
    /// The day the server chose when none was.
    @Published private(set) var shownDay: Date?
    @Published private(set) var loading = true
    @Published private(set) var booking = false
    @Published private(set) var problem: String?
    @Published private(set) var bookProblem: String?

    init(_ request: PlanRequest) {
        self.request = request
        let storedStart = UserDefaults.standard.object(forKey: "organize.workStart") as? Int ?? OrganizeWorkHours.defaultStart
        let storedEnd = UserDefaults.standard.object(forKey: "organize.workEnd") as? Int ?? OrganizeWorkHours.defaultEnd
        let clamped = OrganizeWorkHours.clamped(start: storedStart, end: storedEnd)
        self.workStart = clamped.start
        self.workEnd = clamped.end
        var window = DateInterval(start: .now, duration: 3600)
        if case .day(let given?) = request { window = given }
        from = window.start
        to = window.end
        var due: Date?
        if case .task(let task) = request, let date = task.due, date > .now { due = date }
        hasDeadline = due != nil
        deadline = due ?? Calendar.current.date(byAdding: .day, value: 7, to: .now)!
    }

    var isWindow: Bool { if case .day(.some) = request { true } else { false } }
    var task: TaskItem? { if case .task(let task) = request { task } else { nil } }

    /// Every choice that changes the suggestions.
    var key: String {
        "\(calendarKey)|\(day?.timeIntervalSince1970 ?? 0)|\(from.timeIntervalSince1970)|\(to.timeIntervalSince1970)|"
            + "\(lookahead)|\(sources)|\(undated)|\(workStart)|\(workEnd)|\(minutes)|\(shortest)|\(longest)|\(hasDeadline)|\(deadline.timeIntervalSince1970)"
    }

    func focusCalendar(in store: Store) -> CalendarInfo {
        if let chosen = store.calendar(forKey: focusCalendarKey) { return chosen }
        return store.defaultCalendar(for: .work) ?? calendar(in: store)
    }

    func focusBlocks(in store: Store) -> [FocusTimeBlock] {
        guard task == nil else { return [] }
        let chosen = proposals.filter { picked.contains($0.id) }
        guard !chosen.isEmpty else { return [] }
        let items = chosen.map {
            OrganizeApplyItem(
                source: $0.source,
                taskId: $0.taskID,
                title: $0.title,
                start: $0.start,
                end: $0.end,
                startRaw: $0.startRaw,
                endRaw: $0.endRaw
            )
        }
        let targetDate = shownDay ?? day ?? .now
        let focusCal = focusCalendar(in: store)
        return FocusTimePlanner.plan(
            items: items,
            targetDate: targetDate,
            existingEvents: dayEvents,
            targetCalendarAccount: focusCal.account,
            targetCalendarId: focusCal.id,
            timeZone: .current
        )
    }

    private var preferredAccount: String {
        switch task {
        case .card: "work"
        case .reminder: "personal"
        case nil: NewItemDefaults.account
        }
    }

    func calendar(in store: Store) -> CalendarInfo {
        let all = store.writableCalendars
        if all.isEmpty {
            return CalendarInfo(id: "primary", account: "personal", name: "Calendar", sourceTitle: "Local")
        }
        if let chosen = store.calendar(forKey: calendarKey) { return chosen }
        let role: Store.CalendarRole = preferredAccount == "work" ? .work : .personal
        return store.defaultCalendar(for: role) ?? all[0]
    }

    /// The boards and lists switched off in Settings, as the server names them.
    private func excluded(_ store: Store) -> [String] {
        store.hiddenLists.compactMap { key in
            if key.hasPrefix("list:") { return "trello/" + key.dropFirst(5) }
            guard key.hasPrefix("rem:") else { return nil }
            return store.lists.first { Store.reminderKey($0.id) == key }.map { "reminders/" + $0.title }
        }
    }

    private static func dayString(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    func load(_ store: Store) async {
        loading = true
        problem = nil
        bookProblem = nil
        proposals = []
        picked = []
        leftOver = []
        summary = ""
        guard EntitlementStore.shared.has(.smartScheduling) else {
            loading = false
            return
        }
        // A stepper held down shouldn't ask once per step.
        try? await Task.sleep(for: .milliseconds(300))
        if Task.isCancelled { return }
        if store.isLocalMode {
            await loadLocal(store)
            return
        }
        let target = calendar(in: store)
        let account = target.account
        let hours = OrganizeWorkHours.clamped(start: workStart, end: workEnd)
        let isCardTask: Bool = { if case .card = task { return true }; return false }()
        do {
            var found: [Proposal] = []
            if let task {
                var body: [String: Any] = ["totalMinutes": minutes, "minChunkMinutes": shortest,
                                           "maxChunkMinutes": max(shortest, longest), "days": 14,
                                           "account": account, "calendarId": target.id,
                                           "workStart": hours.start, "workEnd": hours.end,
                                           "includeWeekends": !isCardTask && account == "personal"]
                if hasDeadline { body["deadline"] = Self.dayString(deadline) }
                let reply: ChunkReply = try await post("/timeblocks/plan", body)
                for chunk in reply.chunks {
                    guard let start = DateParser.parse(chunk.start), let end = DateParser.parse(chunk.end) else { continue }
                    found.append(Proposal(id: found.count, title: task.title,
                                          detail: planLength(chunk.durationMinutes ?? Int(end.timeIntervalSince(start) / 60)),
                                          start: start, end: end, startRaw: chunk.start, endRaw: chunk.end))
                }
                let asked = reply.requestedMinutes ?? minutes, fitted = reply.scheduledMinutes ?? 0
                let short = reply.remainingMinutes ?? max(0, asked - fitted)
                summary = short > 0 ? "\(planLength(fitted)) of \(planLength(asked)) fits. \(planLength(short)) left over."
                    : "\(planLength(fitted)) in \(found.count) block\(found.count == 1 ? "" : "s")"
            } else {
                var body: [String: Any] = ["account": account, "calendarId": target.id,
                                           "lookaheadDays": lookahead, "sources": sources,
                                           "includeUndated": undated, "excludeLists": excluded(store),
                                           "excludeTitles": Array(store.excludedTaskTitleKeys)]
                if isWindow {
                    // The part of the stretch already gone isn't offered. Up to the next quarter hour.
                    let soonest = Date(timeIntervalSinceReferenceDate: (Date.now.timeIntervalSinceReferenceDate / 900).rounded(.up) * 900)
                    let start = max(from, soonest)
                    guard to > start, to.timeIntervalSince(start) <= 24 * 3600 else {
                        loading = false
                        problem = "Pick an end that is still ahead, within 24 hours of the start."
                        return
                    }
                    body["windowStart"] = start.ISO8601Format()
                    body["windowEnd"] = to.ISO8601Format()
                } else {
                    body["workStart"] = hours.start
                    body["workEnd"] = hours.end
                    if let day { body["date"] = Self.dayString(day) }
                }
                let reply: DayReply = try await post("/timeblocks/organize-day", body)
                for block in reply.blocks {
                    guard let start = DateParser.parse(block.start), let end = DateParser.parse(block.end) else { continue }
                    var detail = [block.source == "reminder" ? "Reminder" : "Trello"]
                    if let list = block.listLabel, !list.isEmpty { detail.append(list) }
                    if let reason = block.reason { detail.append(reason) }
                    if block.isPartial == true, let whole = block.estimatedMinutes { detail.append("part of \(planLength(whole))") }
                    found.append(Proposal(id: found.count, title: block.title, detail: detail.joined(separator: " · "),
                                          start: start, end: end, startRaw: block.start, endRaw: block.end,
                                          source: block.source, taskID: block.taskId))
                }
                leftOver = (reply.unscheduled ?? []).map { left in
                    [left.title, left.estimatedMinutes.map(planLength), left.reason].compactMap { $0 }.joined(separator: " · ")
                }
                shownDay = reply.date.flatMap(DateParser.parse)
                let targetDay = shownDay ?? day ?? .now
                let cal = Calendar.current
                dayEvents = store.events.filter { ev in
                    guard let s = ev.startDate else { return false }
                    let dayStart = cal.startOfDay(for: targetDay)
                    let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart)!
                    let e = ev.endDate ?? dayEnd
                    return s < dayEnd && e > dayStart
                }
                let total = found.reduce(0) { $0 + Int($1.end.timeIntervalSince($1.start) / 60) }
                let tasks = Set(found.map { $0.taskID ?? $0.title }).count
                summary = "\(planLength(total)) for \(tasks) task\(tasks == 1 ? "" : "s")"
            }
            await markClashes(&found, store)
            if Task.isCancelled { return }
            proposals = found
            picked = Set(found.filter { $0.clash == nil }.map(\.id))
            loading = false
        } catch is NeedsSignIn {
            store.needsSignIn = true
            loading = false
            problem = "Sign in again, then try once more."
        } catch {
            if Task.isCancelled { return }
            loading = false
            problem = error.localizedDescription
        }
    }

    private func loadLocal(_ store: Store) async {
        let cal = Calendar.current
        let target = calendar(in: store)
        let isPersonal = target.account == "personal" || target.account == "icloud"
        let isCardTask: Bool = { if case .card = task { return true }; return false }()
        let hours = OrganizeWorkHours.clamped(start: workStart, end: workEnd)
        let startRange = cal.startOfDay(for: day ?? .now)
        let endRange = cal.date(byAdding: .day, value: 21, to: startRange)!
        let fetched = await store.fetchLocalEvents(from: startRange, to: endRange)
        if Task.isCancelled { return }
        let busyEvents = fetched.events.filter { store.isVisible($0) }
        dayEvents = fetched.events
        var found: [Proposal] = []

        if let task {
            let plan = SchedulingEngine.planChunks(
                events: busyEvents,
                totalMinutes: minutes,
                minChunkMinutes: shortest,
                maxChunkMinutes: max(shortest, longest),
                timeZone: .current,
                startDate: .now,
                deadline: hasDeadline ? deadline : nil,
                days: 14,
                workStartHour: hours.start,
                workEndHour: hours.end,
                includeWeekends: !isCardTask && isPersonal
            )
            for ch in plan.chunks {
                found.append(Proposal(
                    id: found.count,
                    title: task.title,
                    detail: planLength(ch.durationMinutes),
                    start: ch.start,
                    end: ch.end,
                    startRaw: ch.startISO,
                    endRaw: ch.endISO
                ))
            }
            summary = plan.remainingMinutes > 0
                ? "\(planLength(plan.scheduledMinutes)) of \(planLength(plan.requestedMinutes)) fits. \(planLength(plan.remainingMinutes)) left over."
                : "\(planLength(plan.scheduledMinutes)) in \(found.count) block\(found.count == 1 ? "" : "s")"
        } else {
            var organizeTasks: [OrganizeDayTask] = []
            if sources != "reminders" {
                organizeTasks += store.cards.map { c in
                    OrganizeDayTask(
                        id: c.id, source: "trello", title: c.name ?? "",
                        listLabel: c.listName ?? c.boardName ?? "",
                        due: DateParser.parse(c.due), completed: c.isDone, flagged: false
                    )
                }
            }
            if sources != "trello" {
                organizeTasks += store.reminders.map { r in
                    OrganizeDayTask(
                        id: r.id, source: "reminder", title: r.title ?? "",
                        listLabel: r.listTitle ?? "Reminders",
                        due: DateParser.parse(r.due), completed: r.completed == true, flagged: r.flagged == true
                    )
                }
            }
            let targetDate = day ?? .now
            let targetKey = Self.dayString(targetDate)
            let existingLinks = store.dataSource.listTimeblockLinks().filter { ($0.start ?? "").hasPrefix(targetKey) }
            let linkedCards = Set(existingLinks.filter { !$0.cardId.isEmpty }.map(\.cardId))
            let linkedRemIds = Set(existingLinks.compactMap(\.reminderId).filter { !$0.isEmpty })
            let linkedRemTitles = Set(existingLinks.compactMap(\.reminderTitle).map(SchedulingEngine.normalizeTaskTitle))

            var winS: Date? = nil
            var winE: Date? = nil
            if isWindow {
                let soonest = Date(timeIntervalSinceReferenceDate: (Date.now.timeIntervalSinceReferenceDate / 900).rounded(.up) * 900)
                let start = max(from, soonest)
                guard to > start, to.timeIntervalSince(start) <= 24 * 3600 else {
                    loading = false
                    problem = "Pick an end that is still ahead, within 24 hours of the start."
                    return
                }
                winS = start
                winE = to
            }

            let res = SchedulingEngine.organizeDay(
                events: busyEvents,
                tasks: organizeTasks,
                targetDate: targetDate,
                timeZone: .current,
                lookaheadDays: lookahead,
                includeUndated: undated,
                workStartHour: hours.start,
                workEndHour: hours.end,
                linkedCardIdsOnDay: linkedCards,
                linkedReminderIdsOnDay: linkedRemIds,
                linkedReminderTitlesOnDay: linkedRemTitles,
                excludedTaskTitles: store.excludedTaskTitleKeys,
                windowStart: winS,
                windowEnd: winE
            )
            for block in res.blocks {
                var detail = [block.source == "reminder" ? "Reminder" : "Trello"]
                if !block.listLabel.isEmpty { detail.append(block.listLabel) }
                detail.append(block.reason)
                if block.isPartial { detail.append("part of \(planLength(block.estimatedMinutes))") }
                found.append(Proposal(
                    id: found.count,
                    title: block.title,
                    detail: detail.joined(separator: " · "),
                    start: block.start,
                    end: block.end,
                    startRaw: block.startISO,
                    endRaw: block.endISO,
                    source: block.source,
                    taskID: block.taskId
                ))
            }
            leftOver = res.unscheduled.map {
                [$0.title, planLength($0.estimatedMinutes), $0.reason].joined(separator: " · ")
            }
            shownDay = targetDate
            let total = found.reduce(0) { $0 + Int($1.end.timeIntervalSince($1.start) / 60) }
            let taskCount = Set(found.map { $0.taskID ?? $0.title }).count
            summary = "\(planLength(total)) for \(taskCount) task\(taskCount == 1 ? "" : "s")"
        }
        proposals = found
        picked = Set(found.map(\.id))
        loading = false
    }

    private func post<T: Decodable>(_ path: String, _ body: [String: Any]) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await API.send("POST", path, body: body))
    }

    private func markClashes(_ found: inout [Proposal], _ store: Store) async {
        guard store.useICloud, let first = found.map(\.start).min(), let last = found.map(\.end).max() else { return }
        let cal = Calendar.current
        let events = await store.iCloud.fetch(from: cal.startOfDay(for: first),
                                              to: cal.date(byAdding: .day, value: 1, to: last)!).events
        for i in found.indices {
            found[i].clash = events.first { event in
                guard event.allDay != true, let start = event.startDate, let end = event.endDate else { return false }
                return start < found[i].end && end > found[i].start
            }.map { $0.summary ?? "an iCloud event" }
        }
    }

    /// Books the ticked blocks. True once something is on the calendar. Never queued offline:
    /// times that were free now may not be by the time it could be sent.
    func book(_ store: Store) async -> Bool {
        let chosen = proposals.filter { picked.contains($0.id) }
        let limit = task == nil ? 30 : 40
        guard !chosen.isEmpty, !booking else { return false }
        guard chosen.count <= limit else {
            bookProblem = "Book up to \(limit) blocks at a time."
            return false
        }
        booking = true
        bookProblem = nil
        defer { booking = false }
        let calendar = calendar(in: store)

        // Single Trello card: always PATCH due time directly in both Local-First and Self-Hosted modes.
        if let task, case .card(let card) = task {
            guard let earliest = chosen.min(by: { $0.start < $1.start }) else { return false }
            let prevDue = store.allCards.first { $0.id == card.id }?.due ?? card.due
            do {
                if store.isLocalMode {
                    try await store.dataSource.updateTrelloCard(id: card.id, fields: ["due": earliest.start.ISO8601Format()])
                } else {
                    _ = try await API.send("PATCH", "/trello/cards/\(API.escape(card.id))", body: ["due": earliest.startRaw])
                }
            } catch is NeedsSignIn {
                store.needsSignIn = true
                bookProblem = "Sign in again, then schedule."
                return false
            } catch {
                bookProblem = error.localizedDescription
                return false
            }
            let restore: Any = prevDue ?? NSNull()
            store.show("Scheduled “\(card.name ?? "card")”") {
                await store.write("PATCH", "/trello/cards/\(API.escape(card.id))", ["due": restore])
            }
            Task { await store.refresh(force: true) }
            return true
        }

        let applyItems = chosen.map { block in
            OrganizeApplyItem(
                source: task != nil ? "reminder" : block.source,
                taskId: block.taskID,
                title: String(block.title.prefix(200)),
                start: block.start,
                end: block.end,
                startRaw: block.startRaw,
                endRaw: block.endRaw
            )
        }
        let partition = OrganizeApplyPartition.split(applyItems)
        let focusToBook = (task == nil && addFocusTime) ? focusBlocks(in: store) : []
        let targetFocusCal = focusCalendar(in: store)
        var updatedCardRestores: [(cardId: String, previousDue: String?)] = []
        var updatedReminderRestores: [(reminder: Reminder, previousDue: Date?, previousAllDay: Bool)] = []
        var createdLocalFocus: [Event] = []
        var createdICloudFocusIDs: [String] = []
        var errors: [String] = partition.missingTrelloCardTitles.map { "Missing Trello card ID for “\($0)”" }

        func focusDescription(_ fb: FocusTimeBlock) -> String {
            "Protected focus block scheduled by Lumetto (\(fb.taskCount) tasks · \(planLength(fb.durationMinutes)))"
        }

        if store.isLocalMode {
            var createdEvents: [Event] = []
            var createdLinkKeys: [String] = []

            for target in partition.trelloUpdates {
                let prevDue = store.allCards.first { $0.id == target.cardId }?.due
                do {
                    try await store.dataSource.updateTrelloCard(id: target.cardId, fields: ["due": target.start.ISO8601Format()])
                    updatedCardRestores.append((cardId: target.cardId, previousDue: prevDue))
                } catch {
                    errors.append(error.localizedDescription)
                }
            }

            if task == nil && (store.usingEventKit || store.isDemoMode) {
                for block in partition.eventBlocks {
                    if let rid = block.taskId, let rem = store.allReminders.first(where: { $0.id == rid }) {
                        let oldDue = DateParser.parse(rem.due)
                        let oldAllDay = rem.allDay == true
                        do {
                            if store.isDemoMode {
                                store.demoDataSource.rescheduleReminder(id: rem.id, due: block.start, allDay: false)
                            } else {
                                try store.eventKit.reschedule(id: rem.id, due: block.start, allDay: false)
                            }
                            updatedReminderRestores.append((reminder: rem, previousDue: oldDue, previousAllDay: oldAllDay))
                        } catch {
                            errors.append(error.localizedDescription)
                        }
                    } else {
                        errors.append("Couldn’t match reminder “\(block.title)”")
                    }
                }
            } else {
                for (idx, block) in partition.eventBlocks.enumerated() {
                    let suffix = task != nil && partition.eventBlocks.count > 1 ? " (\(idx + 1)/\(partition.eventBlocks.count))" : ""
                    let title = String((block.title + suffix).prefix(200))
                    do {
                        let ev = try await store.dataSource.createEvent(CalendarEventInput(
                            account: calendar.account,
                            calendarId: calendar.id,
                            summary: title,
                            start: block.start,
                            end: block.end,
                            allDay: false
                        ))
                        createdEvents.append(ev)
                        let key = "event:\(ev.account ?? calendar.account):\(ev.id)"
                        let remId: String?
                        let remTitle: String?
                        if let task, case .reminder(let r) = task {
                            remId = r.id; remTitle = r.title
                        } else {
                            remId = block.taskId; remTitle = block.title
                        }
                        store.dataSource.saveTimeblockLink(Timeblock(
                            eventKey: key, cardId: "", cardName: nil,
                            completed: false, reminderTitle: remTitle, source: "reminder",
                            reminderId: remId, eventId: ev.id, account: ev.account ?? calendar.account,
                            calendarId: ev.calendarId, summary: title, start: ev.start, end: ev.end
                        ))
                        createdLinkKeys.append(key)
                    } catch {
                        errors.append(error.localizedDescription)
                    }
                }
            }

            for fb in focusToBook {
                do {
                    let fev = try await store.dataSource.createEvent(CalendarEventInput(
                        account: targetFocusCal.account,
                        calendarId: targetFocusCal.id,
                        summary: fb.title,
                        start: fb.start,
                        end: fb.end,
                        allDay: false,
                        description: focusDescription(fb)
                    ))
                    createdLocalFocus.append(fev)
                } catch {
                    errors.append(error.localizedDescription)
                }
            }

            guard !createdEvents.isEmpty || !updatedCardRestores.isEmpty || !updatedReminderRestores.isEmpty || !createdLocalFocus.isEmpty else {
                bookProblem = errors.first ?? "Nothing was scheduled."
                return false
            }
            let undo: () async -> Void = {
                for item in updatedCardRestores {
                    let restore: Any = item.previousDue ?? NSNull()
                    await store.write("PATCH", "/trello/cards/\(API.escape(item.cardId))", ["due": restore])
                }
                for item in updatedReminderRestores {
                    if store.isDemoMode {
                        store.demoDataSource.rescheduleReminder(id: item.reminder.id, due: item.previousDue, allDay: item.previousAllDay)
                    } else {
                        try? store.eventKit.reschedule(id: item.reminder.id, due: item.previousDue, allDay: item.previousAllDay)
                    }
                }
                for k in createdLinkKeys { store.dataSource.deleteTimeblockLink(eventKey: k) }
                for ev in createdEvents + createdLocalFocus { await store.write("DELETE", store.eventPath(ev)) }
                await store.refresh(force: true)
            }
            let scheduledCount = updatedCardRestores.count + updatedReminderRestores.count
            var parts: [String] = []
            if scheduledCount > 0 {
                parts.append("Scheduled \(scheduledCount) task\(scheduledCount == 1 ? "" : "s")")
            }
            if !createdEvents.isEmpty {
                let n = createdEvents.count
                parts.append("\(parts.isEmpty ? "Booked" : "booked") \(n) block\(n == 1 ? "" : "s")")
            }
            if !createdLocalFocus.isEmpty {
                let label = createdLocalFocus.count == 1 ? "Focus Time" : "\(createdLocalFocus.count) Focus Time blocks"
                parts.append("\(parts.isEmpty ? "Added" : "added") \(label) on \(targetFocusCal.name)")
            }
            let summaryMsg = parts.joined(separator: " + ")
            if let first = errors.first {
                store.show("\(summaryMsg). \(errors.count) failed: \(first)", isError: true, undo: undo)
            } else {
                store.show(summaryMsg, undo: undo)
            }
            Task { await store.refresh(force: true) }
            return true
        }

        // Self-Hosted: PATCH Trello cards directly, reschedule EventKit reminders directly when available,
        // and create Focus Time on the user's default Work calendar (iCloud or Google).
        for target in partition.trelloUpdates {
            let prevDue = store.allCards.first { $0.id == target.cardId }?.due
            do {
                _ = try await API.send("PATCH", "/trello/cards/\(API.escape(target.cardId))", body: ["due": target.startRaw])
                updatedCardRestores.append((cardId: target.cardId, previousDue: prevDue))
            } catch is NeedsSignIn {
                store.needsSignIn = true
                bookProblem = "Sign in again, then schedule."
                return false
            } catch {
                errors.append(error.localizedDescription)
            }
        }

        var remainingEventBlocks: [OrganizeApplyItem] = []
        if task == nil && store.usingEventKit {
            for block in partition.eventBlocks {
                if let rid = block.taskId, let rem = store.allReminders.first(where: { $0.id == rid }) {
                    let oldDue = DateParser.parse(rem.due)
                    let oldAllDay = rem.allDay == true
                    do {
                        try store.eventKit.reschedule(id: rem.id, due: block.start, allDay: false)
                        updatedReminderRestores.append((reminder: rem, previousDue: oldDue, previousAllDay: oldAllDay))
                    } catch {
                        errors.append(error.localizedDescription)
                    }
                } else {
                    remainingEventBlocks.append(block)
                }
            }
        } else {
            remainingEventBlocks = partition.eventBlocks
        }

        var serverFocusBlocks: [[String: Any]] = []
        if targetFocusCal.account == ICloudCalendars.account {
            for fb in focusToBook {
                do {
                    let createdID = try store.iCloud.save([
                        "summary": fb.title,
                        "description": focusDescription(fb),
                        "start": fb.startRaw,
                        "end": fb.endRaw,
                        "allDay": false,
                    ], id: nil, newIn: targetFocusCal.id)
                    createdICloudFocusIDs.append(createdID)
                } catch {
                    errors.append(error.localizedDescription)
                }
            }
        } else {
            serverFocusBlocks = focusToBook.map { fb in
                [
                    "title": fb.title,
                    "description": focusDescription(fb),
                    "start": fb.startRaw,
                    "end": fb.endRaw,
                ]
            }
        }

        var made: [BookReply.Made] = []
        var focusMade: [BookReply.Made] = []
        var keys: [String] = []
        if !remainingEventBlocks.isEmpty || !serverFocusBlocks.isEmpty {
            var body: [String: Any] = ["account": calendar.account, "calendarId": calendar.id]
            let path: String
            if let task, case .reminder(let reminder) = task {
                path = "/timeblocks/batch"
                body["title"] = String(task.title.prefix(200))
                body["chunks"] = remainingEventBlocks.map { ["start": $0.startRaw, "end": $0.endRaw] }
                body["reminderId"] = reminder.id
            } else {
                path = "/timeblocks/organize-day/apply"
                body["blocks"] = remainingEventBlocks.map { block in
                    var out: [String: Any] = [
                        "title": String(block.title.prefix(200)),
                        "start": block.startRaw,
                        "end": block.endRaw,
                        "source": block.source ?? "reminder",
                    ]
                    if let taskId = block.taskId { out["taskId"] = taskId }
                    return out
                }
                if !serverFocusBlocks.isEmpty {
                    body["focusBlocks"] = serverFocusBlocks
                    body["focusAccount"] = targetFocusCal.account == "personal" ? "personal" : "work"
                    body["focusCalendarId"] = targetFocusCal.id
                }
            }
            do {
                let reply: BookReply = try await post(path, body)
                made = reply.created ?? []
                focusMade = reply.focusCreated ?? []
                keys = (reply.links ?? []).compactMap(\.eventKey)
                errors.append(contentsOf: reply.errors ?? [])
                for item in reply.updatedCards ?? [] {
                    updatedCardRestores.append((cardId: item.cardId, previousDue: item.previousDue))
                }
            } catch is NeedsSignIn {
                store.needsSignIn = true
                bookProblem = "Sign in again, then book."
                return false
            } catch is URLError {
                bookProblem = "Couldn’t confirm the booking. Check your calendar before trying again."
                return false
            } catch {
                errors.append(error.localizedDescription)
            }
        }

        let totalFocusCount = createdICloudFocusIDs.count + focusMade.count
        guard !made.isEmpty || !updatedCardRestores.isEmpty || !updatedReminderRestores.isEmpty || totalFocusCount > 0 else {
            bookProblem = errors.first ?? "Nothing was scheduled."
            return false
        }
        let account = calendar.account
        let focusAcct = targetFocusCal.account == "personal" ? "personal" : "work"
        let focusCalID = targetFocusCal.id
        let undo: () async -> Void = {
            for item in updatedCardRestores {
                let restore: Any = item.previousDue ?? NSNull()
                await store.write("PATCH", "/trello/cards/\(API.escape(item.cardId))", ["due": restore])
            }
            for item in updatedReminderRestores {
                try? store.eventKit.reschedule(id: item.reminder.id, due: item.previousDue, allDay: item.previousAllDay)
            }
            for id in createdICloudFocusIDs {
                try? store.iCloud.delete(id)
            }
            for key in keys {
                do {
                    _ = try await API.send("DELETE", "/timeblocks/\(API.escape(key))", query: ["deleteEvent": "true"])
                } catch {
                    store.show(error.localizedDescription, isError: true)
                }
            }
            for event in made where !keys.contains("event:\(account):\(event.id)") {
                let calendarID = event.calendarId ?? calendar.id
                await store.write("DELETE", "/calendar/events/\(account)/\(API.escape(calendarID))/\(API.escape(event.id))")
            }
            for event in focusMade {
                let calendarID = event.calendarId ?? focusCalID
                await store.write("DELETE", "/calendar/events/\(focusAcct)/\(API.escape(calendarID))/\(API.escape(event.id))")
            }
            await store.refresh(force: true)
        }
        let scheduledCount = updatedCardRestores.count + updatedReminderRestores.count
        var parts: [String] = []
        if scheduledCount > 0 {
            parts.append("Scheduled \(scheduledCount) task\(scheduledCount == 1 ? "" : "s")")
        }
        if !made.isEmpty {
            let n = made.count
            parts.append("\(parts.isEmpty ? "Booked" : "booked") \(n) block\(n == 1 ? "" : "s")")
        }
        if totalFocusCount > 0 {
            let label = totalFocusCount == 1 ? "Focus Time" : "\(totalFocusCount) Focus Time blocks"
            parts.append("\(parts.isEmpty ? "Added" : "added") \(label) on \(targetFocusCal.name)")
        }
        let summaryMsg = parts.joined(separator: " + ")
        if let first = errors.first {
            store.show("\(summaryMsg). \(errors.count) failed: \(first)", isError: true, undo: undo)
        } else {
            store.show(summaryMsg, undo: undo)
        }
        Task { await store.refresh(force: true) }
        return true
    }

    func excludeFromPlanning(_ block: Proposal, store: Store) {
        let norm = SchedulingEngine.normalizeTaskTitle(block.title)
        store.setUnplannable(title: block.title, true, withUndo: true)
        let removedIds = Set(proposals.filter { SchedulingEngine.normalizeTaskTitle($0.title) == norm }.map(\.id))
        proposals.removeAll { removedIds.contains($0.id) }
        picked.subtract(removedIds)
        Task { await load(store) }
    }

    func bookLabel(in store: Store) -> String {
        if case .card = task {
            return booking ? "Scheduling…" : "Schedule on timeline"
        }
        let chosen = proposals.filter { picked.contains($0.id) }
        if booking { return task == nil ? "Scheduling…" : "Booking…" }
        guard !chosen.isEmpty else { return task == nil ? "Schedule" : "Book" }
        if task == nil {
            let willFocus = addFocusTime && !focusBlocks(in: store).isEmpty
            let base = "Schedule \(chosen.count) task\(chosen.count == 1 ? "" : "s")"
            return willFocus ? "\(base) + Focus Time" : base
        }
        return "Book \(chosen.count) block\(chosen.count == 1 ? "" : "s")"
    }
}

/// The choices and the suggestions, as sections of a form.
struct PlanSections: View {
    @ObservedObject var model: PlanModel
    @EnvironmentObject var store: Store

    private var isTrelloOnly: Bool {
        if case .card = model.task { return true }
        return model.task == nil && model.sources == "trello"
    }

    private var includesTrello: Bool {
        if case .card = model.task { return true }
        return model.task == nil && model.sources != "reminders"
    }

    private var schedulesTasksDirectly: Bool {
        if case .card = model.task { return true }
        return model.task == nil && (model.sources == "trello" || store.usingEventKit || store.isDemoMode)
    }

    var body: some View {
        let focus = model.task == nil ? model.focusBlocks(in: store) : []
        Section {
            if let task = model.task {
                taskOptions(task)
            } else {
                dayOptions
            }
            if !schedulesTasksDirectly {
                calendarPicker
            }
        } footer: {
            if model.task == nil {
                Text("Tasks update their scheduled time on the timeline. On work days with multiple tasks, Lumetto protects that time with a Focus Time block on your work calendar.")
            } else if case .card = model.task {
                Text("Trello cards update their due time on the timeline without creating calendar events.")
            }
        }
        if model.task == nil && !focus.isEmpty {
            focusTimeSection(focus)
        }
        suggestions
    }

    @ViewBuilder
    private func focusTimeSection(_ blocks: [FocusTimeBlock]) -> some View {
        let groups = Dictionary(grouping: store.writableCalendars) { $0.sourceTitle ?? $0.account.capitalized }
        let orderedKeys = groups.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        Section("Focus Time") {
            Toggle("Add \"Focus Time\" to Work calendar", isOn: $model.addFocusTime)
            if model.addFocusTime {
                Picker("Work calendar", selection: Binding(
                    get: { let c = model.focusCalendar(in: store); return "\(c.account)::\(c.id)" },
                    set: { model.focusCalendarKey = $0 }
                )) {
                    ForEach(orderedKeys, id: \.self) { groupName in
                        if let mine = groups[groupName], !mine.isEmpty {
                            Section(groupName) {
                                ForEach(mine, id: \.self) { Text($0.name).tag("\($0.account)::\($0.id)") }
                            }
                        }
                    }
                }
                ForEach(blocks) { fb in
                    let times = "\(fb.start.formatted(date: .omitted, time: .shortened)) – \(fb.end.formatted(date: .omitted, time: .shortened))"
                    HStack(spacing: 10) {
                        Image(systemName: "clock.badge.checkmark")
                            .foregroundStyle(Color.brass)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(fb.title).font(.subheadline.weight(.semibold))
                            Text("\(times) · \(planLength(fb.durationMinutes)) · \(fb.taskCount) tasks")
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
            }
        }
    }

    private static func formatHour(_ hour: Int) -> String {
        let h = ((hour % 24) + 24) % 24
        if h == 0 { return "12 AM" }
        if h < 12 { return "\(h) AM" }
        if h == 12 { return "12 PM" }
        return "\(h - 12) PM"
    }

    @ViewBuilder private var dayOptions: some View {
        if model.isWindow {
            DatePicker("From", selection: $model.from)
            DatePicker("To", selection: $model.to)
        } else {
            DatePicker("Day", selection: Binding(get: { model.day ?? model.shownDay ?? .now }, set: { model.day = $0 }),
                       in: Calendar.current.startOfDay(for: .now)..., displayedComponents: .date)
            Picker("Work start", selection: $model.workStart) {
                ForEach(6...12, id: \.self) { Text(Self.formatHour($0)).tag($0) }
            }
            Picker("Work end", selection: $model.workEnd) {
                ForEach(12...20, id: \.self) { Text(Self.formatHour($0)).tag($0) }
            }
        }
        Picker("Pull from the next", selection: $model.lookahead) {
            ForEach([3, 7, 14, 30], id: \.self) { Text("\($0) days").tag($0) }
        }
        Picker("Tasks", selection: $model.sources) {
            Text("Trello and reminders").tag("all")
            Text("Trello").tag("trello")
            Text("Reminders").tag("reminders")
        }
        Toggle("Include undated tasks", isOn: $model.undated)
    }

    @ViewBuilder private func taskOptions(_ task: TaskItem) -> some View {
        Text(task.title).font(.headline).lineLimit(2)
        Stepper(value: $model.minutes, in: 30...2400, step: 30) {
            LabeledContent("Total time", value: planLength(model.minutes))
        }
        Picker("Shortest block", selection: $model.shortest) {
            ForEach([15, 30, 45, 60, 90], id: \.self) { Text(planLength($0)).tag($0) }
        }
        Picker("Longest block", selection: $model.longest) {
            ForEach([60, 90, 120, 180], id: \.self) { Text(planLength($0)).tag($0) }
        }
        Toggle("Deadline", isOn: $model.hasDeadline)
        if model.hasDeadline {
            DatePicker("Finish by", selection: $model.deadline, displayedComponents: .date)
        }
    }

    private var calendarPicker: some View {
        let groups = Dictionary(grouping: store.writableCalendars) { $0.sourceTitle ?? $0.account.capitalized }
        let orderedKeys = groups.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        return Picker("Calendar", selection: Binding(
            get: { let c = model.calendar(in: store); return "\(c.account)::\(c.id)" },
            set: { model.calendarKey = $0 })) {
            ForEach(orderedKeys, id: \.self) { groupName in
                if let mine = groups[groupName], !mine.isEmpty {
                    Section(groupName) {
                        ForEach(mine, id: \.self) { Text($0.name).tag("\($0.account)::\($0.id)") }
                    }
                }
            }
        }
    }

    @ViewBuilder private var suggestions: some View {
        if model.loading {
            Section {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Finding free time…").foregroundStyle(.secondary)
                }
            }
        } else if let problem = model.problem {
            Section {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Color.brass)
                Button("Try Again") { Task { await model.load(store) } }
            }
        } else {
            Section {
                if model.proposals.isEmpty {
                    Text(model.task == nil ? "Nothing to plan: there’s no free time or nothing waiting."
                         : "No free time found. Try a shorter block, a later deadline or another calendar.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.proposals) { row($0) }
                if let problem = model.bookProblem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Color.brass)
                }
            } header: {
                if !model.proposals.isEmpty { Text(model.summary) }
            } footer: {
                if model.task == nil, model.sources != "trello", store.data.reminders?.error != nil {
                    Text("The server can’t read your reminders right now, so they aren’t included.")
                }
            }
            if !model.leftOver.isEmpty {
                Section {
                    DisclosureGroup("Didn’t fit (\(model.leftOver.count))") {
                        ForEach(Array(model.leftOver.enumerated()), id: \.offset) { Text($0.element).foregroundStyle(.secondary) }
                    }
                }
            }
        }
    }

    private func row(_ block: Proposal) -> some View {
        let on = model.picked.contains(block.id)
        let times = "\(block.start.formatted(date: .omitted, time: .shortened)) – \(block.end.formatted(date: .omitted, time: .shortened))"
        let when = model.task == nil ? times : block.start.formatted(.dateTime.weekday(.abbreviated).month().day()) + ", " + times
        return HStack(spacing: 8) {
            Button {
                if on { model.picked.remove(block.id) } else { model.picked.insert(block.id) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(on ? Color.brass : Color.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.task == nil ? block.title : when).lineLimit(2)
                        Text(model.task == nil ? when + " · " + block.detail : block.detail)
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        if let clash = block.clash {
                            Label("Overlaps \(clash)", systemImage: "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(Color.brass)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.booking)
            .accessibilityAddTraits(on ? .isSelected : [])
            if model.task == nil {
                Button {
                    model.excludeFromPlanning(block, store: store)
                } label: {
                    Image(systemName: "calendar.badge.minus")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 28, minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(model.booking)
                .help("Never suggest in Organize my day")
                .accessibilityLabel("Exclude \(block.title) from auto-planning")
            }
        }
    }
}
