import EventKit
import Foundation

extension CGColor {
    /// "#rrggbb" in sRGB.
    var hex: String? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let parts = converted(to: space, intent: .defaultIntent, options: nil)?.components,
              parts.count >= 3 else { return nil }
        let byte = { (part: CGFloat) in Int((min(max(part, 0), 1) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", byte(parts[0]), byte(parts[1]), byte(parts[2]))
    }
}

/// Direct on-device Apple Reminders access via EventKit.
/// When authorized, native Mac and iOS apps read, create, edit dates/notes/lists,
/// complete, and delete reminders directly through iCloud instead of EventKit CLI.
@MainActor
final class EventKitReminders {
    private let store = EKEventStore()

    enum ReminderError: LocalizedError {
        case notAuthorized
        case noDefaultList
        case notFound

        var errorDescription: String? {
            switch self {
            case .notAuthorized: "Allow access to Apple Reminders in System Settings to edit reminders."
            case .noDefaultList: "No Apple Reminders list is available."
            case .notFound: "That reminder could not be found in Apple Reminders."
            }
        }
    }

    var authorizationStatus: EKAuthorizationStatus {
        EKEventStore.authorizationStatus(for: .reminder)
    }

    var isAuthorized: Bool {
        authorizationStatus == .fullAccess
    }

    func requestAccess() async -> Bool {
        if isAuthorized { return true }
        guard authorizationStatus == .notDetermined else { return false }
        return (try? await store.requestFullAccessToReminders()) ?? false
    }

    func observeChanges(_ handler: @escaping @MainActor () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { _ in
            Task { @MainActor in handler() }
        }
    }

    func fetch(refreshSources: Bool = false, includeCompleted: Bool = true, recentCompletedDays: Int? = nil) async -> RemindersData? {
        guard isAuthorized else { return nil }
        if refreshSources {
            store.refreshSourcesIfNecessary()
        }
        let calendars = store.calendars(for: .reminder)
        let lists = calendars
            .map { ReminderList(id: $0.calendarIdentifier, title: $0.title, color: $0.cgColor?.hex) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        let items: [Reminder]
        if includeCompleted {
            items = await fetchReminders(matching: store.predicateForReminders(in: calendars))
        } else if let days = recentCompletedDays, days > 0 {
            let cutoff = Date.now.addingTimeInterval(-Double(days) * 86400)
            async let open = fetchReminders(matching: store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: calendars))
            async let recent = fetchReminders(matching: store.predicateForCompletedReminders(withCompletionDateStarting: cutoff, ending: nil, calendars: calendars))
            var merged: [String: Reminder] = [:]
            for item in await open { merged[item.id] = item }
            for item in await recent where merged[item.id] == nil { merged[item.id] = item }
            items = Self.sortReminders(Array(merged.values))
        } else {
            items = await fetchReminders(matching: store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: calendars))
        }
        return RemindersData(lists: lists, items: items, error: nil, code: nil)
    }

    private func fetchReminders(matching predicate: NSPredicate) async -> [Reminder] {
        await withCheckedContinuation { (cont: CheckedContinuation<[Reminder], Never>) in
            store.fetchReminders(matching: predicate) { fetched in
                let mapped = (fetched ?? []).map { ek -> Reminder in
                    let dueInfo = Self.readDue(from: ek)
                    return Reminder(
                        id: ek.calendarItemIdentifier,
                        listId: ek.calendar?.calendarIdentifier,
                        listTitle: ek.calendar?.title ?? "Reminders",
                        title: ek.title,
                        notes: ek.notes,
                        due: dueInfo.iso,
                        allDay: dueInfo.allDay,
                        flagged: false,
                        completed: ek.isCompleted,
                        recurrence: Self.readRecurrence(from: ek)
                    )
                }
                // Every reminder ever completed may be in here, so sort before coming back to the main thread.
                cont.resume(returning: Self.sortReminders(mapped))
            }
        }
    }

    private static func sortReminders(_ items: [Reminder]) -> [Reminder] {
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

    @discardableResult
    func create(title: String, listId: String?, due: Date?, allDay: Bool, notes: String?,
                recurrence: ReminderRecurrence? = nil) throws -> String {
        guard isAuthorized else { throw ReminderError.notAuthorized }
        let ek = EKReminder(eventStore: store)
        ek.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        ek.notes = notes?.isEmpty == true ? nil : notes
        guard let calendar = targetCalendar(for: listId) ?? store.defaultCalendarForNewReminders() ?? store.calendars(for: .reminder).first else {
            throw ReminderError.noDefaultList
        }
        ek.calendar = calendar
        applyDue(due, allDay: allDay, to: ek)
        if due != nil, let recurrence {
            applyRecurrence(recurrence, to: ek)
        }
        try store.save(ek, commit: true)
        return ek.calendarItemIdentifier
    }

    /// What an edit sheet changed. Nil means leave the reminder's own value alone.
    struct Changes {
        var title: String?
        var listId: String?
        var due: (date: Date?, allDay: Bool)?
        /// Empty clears the notes.
        var notes: String?
        var completed: Bool?
        /// Double optional: `nil` = unchanged, `.some(nil)` = remove repeat, `.some(rule)` = replace.
        var recurrence: ReminderRecurrence??

        var isEmpty: Bool {
            title == nil && listId == nil && due == nil && notes == nil && completed == nil && recurrence == nil
        }

        /// Compares the sheet's fields with the reminder it was opened on. Writing an untouched
        /// due date would replace its alerts, and an untouched "completed" its completion date.
        static func from(_ old: Reminder, title: String, listId: String?, due: Date?, allDay: Bool,
                         notes: String?, completed: Bool, recurrence: ReminderRecurrence? = nil) -> Changes {
            var changes = Changes()
            if title != old.title ?? "" { changes.title = title }
            if listId != old.listId { changes.listId = listId }
            if (notes ?? "") != old.notes ?? "" { changes.notes = notes ?? "" }
            if completed != (old.completed == true) { changes.completed = completed }
            let oldDue = DateParser.parse(old.due)
            let dueChanged = if let due, let oldDue {
                // An all-day reminder has no time to compare.
                allDay != (old.allDay == true)
                    || !Calendar.current.isDate(due, equalTo: oldDue, toGranularity: allDay ? .day : .minute)
            } else {
                (due == nil) != (oldDue == nil)
            }
            if dueChanged { changes.due = (due, allDay) }
            let targetRec = due == nil ? nil : recurrence
            // With no due date before or after, the repeat wasn't on screen to edit: leave it.
            if (due != nil || oldDue != nil) && !ReminderRecurrence.equivalent(targetRec, old.recurrence) {
                changes.recurrence = .some(targetRec)
            }
            return changes
        }
    }

    func update(id: String, _ changes: Changes) throws {
        let ek = try lookup(id)
        guard !changes.isEmpty else { return }
        apply(changes, to: ek)
        try store.save(ek, commit: true)
    }

    /// Changes the reminder in memory only.
    func apply(_ changes: Changes, to ek: EKReminder) {
        if let title = changes.title { ek.title = title.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let notes = changes.notes { ek.notes = notes.isEmpty ? nil : notes }
        if let listId = changes.listId, let cal = targetCalendar(for: listId) { ek.calendar = cal }
        if let due = changes.due { applyDue(due.date, allDay: due.allDay, to: ek) }
        if let rec = changes.recurrence {
            applyRecurrence(ek.dueDateComponents == nil ? nil : rec, to: ek)
        }
        if let completed = changes.completed { ek.isCompleted = completed }
    }

    func setRecurrence(id: String, _ recurrence: ReminderRecurrence?) throws {
        let ek = try lookup(id)
        applyRecurrence(ek.dueDateComponents == nil ? nil : recurrence, to: ek)
        try store.save(ek, commit: true)
    }

    func reschedule(id: String, due: Date?, allDay: Bool) throws {
        let ek = try lookup(id)
        applyDue(due, allDay: allDay, to: ek)
        try store.save(ek, commit: true)
    }

    func setCompleted(id: String, completed: Bool) throws {
        let ek = try lookup(id)
        ek.isCompleted = completed
        try store.save(ek, commit: true)
    }

    func delete(id: String) throws {
        let ek = try lookup(id)
        try store.remove(ek, commit: true)
    }

    // MARK: Helpers

    private func lookup(_ id: String) throws -> EKReminder {
        guard isAuthorized else { throw ReminderError.notAuthorized }
        guard let item = store.calendarItem(withIdentifier: id) as? EKReminder else {
            throw ReminderError.notFound
        }
        return item
    }

    private func targetCalendar(for listId: String?) -> EKCalendar? {
        guard let listId, !listId.isEmpty else { return nil }
        return store.calendars(for: .reminder).first { $0.calendarIdentifier == listId }
    }

    private func applyDue(_ due: Date?, allDay: Bool, to ek: EKReminder) {
        ek.alarms?
            .filter { $0.absoluteDate != nil }
            .forEach { ek.removeAlarm($0) }
        guard let due else {
            ek.dueDateComponents = nil
            ek.startDateComponents = nil
            applyRecurrence(nil, to: ek)
            return
        }
        let cal = Calendar.current
        if allDay {
            ek.dueDateComponents = cal.dateComponents([.year, .month, .day], from: due)
        } else {
            ek.dueDateComponents = cal.dateComponents([.year, .month, .day, .hour, .minute], from: due)
            ek.addAlarm(EKAlarm(absoluteDate: due))
        }
        // Keep startDateComponents at or before due so moving a recurring reminder earlier validates.
        if let startComps = ek.startDateComponents, let startDate = cal.date(from: startComps), startDate > due {
            ek.startDateComponents = ek.dueDateComponents
        }
    }

    private func applyRecurrence(_ recurrence: ReminderRecurrence?, to ek: EKReminder) {
        for existing in ek.recurrenceRules ?? [] {
            ek.removeRecurrenceRule(existing)
        }
        if let recurrence {
            ek.addRecurrenceRule(Self.makeRule(from: recurrence))
        }
    }

    private static func makeRule(from rec: ReminderRecurrence) -> EKRecurrenceRule {
        let ekFreq: EKRecurrenceFrequency = switch rec.frequency {
        case .daily: .daily
        case .weekly: .weekly
        case .monthly: .monthly
        case .yearly: .yearly
        }
        let ekDays: [EKRecurrenceDayOfWeek]? = if rec.frequency == .weekly && !rec.weekdays.isEmpty {
            Set(rec.weekdays).sorted().compactMap { raw in
                EKWeekday(rawValue: raw).map { EKRecurrenceDayOfWeek($0) }
            }
        } else {
            nil
        }
        let ekEnd: EKRecurrenceEnd? = if let endDate = rec.endDate {
            EKRecurrenceEnd(end: Calendar.current.date(bySettingHour: 23, minute: 59, second: 59, of: endDate) ?? endDate)
        } else if let count = rec.occurrenceCount, count > 0 {
            EKRecurrenceEnd(occurrenceCount: count)
        } else {
            nil
        }
        return EKRecurrenceRule(
            recurrenceWith: ekFreq,
            interval: max(1, rec.interval),
            daysOfTheWeek: ekDays,
            daysOfTheMonth: nil,
            monthsOfTheYear: nil,
            weeksOfTheYear: nil,
            daysOfTheYear: nil,
            setPositions: nil,
            end: ekEnd
        )
    }

    private static func readRecurrence(from ek: EKReminder) -> ReminderRecurrence? {
        guard let rules = ek.recurrenceRules, let rule = rules.first else { return nil }
        let frequency: ReminderRecurrence.Frequency = switch rule.frequency {
        case .daily: .daily
        case .weekly: .weekly
        case .monthly: .monthly
        case .yearly: .yearly
        @unknown default: .daily
        }
        let days = rule.daysOfTheWeek ?? []
        let isComplex = rules.count > 1
            || days.contains { $0.weekNumber != 0 }
            || !(rule.daysOfTheMonth ?? []).isEmpty
            || !(rule.monthsOfTheYear ?? []).isEmpty
            || !(rule.daysOfTheYear ?? []).isEmpty
            || !(rule.weeksOfTheYear ?? []).isEmpty
            || !(rule.setPositions ?? []).isEmpty
            || (rule.frequency != .weekly && !days.isEmpty)
        let weekdays = (!isComplex && frequency == .weekly)
            ? Set(days.map { $0.dayOfTheWeek.rawValue }).sorted()
            : []
        let endDate = rule.recurrenceEnd?.endDate
        let rawCount = rule.recurrenceEnd?.occurrenceCount ?? 0
        let occurrenceCount = rawCount > 0 ? rawCount : nil
        let customSummary = isComplex
            ? (rule.interval == 1 ? "\(frequency.label) (custom)" : "Every \(rule.interval) \(frequency.pluralUnit) (custom)")
            : nil
        return ReminderRecurrence(
            frequency: frequency,
            interval: max(1, rule.interval),
            weekdays: weekdays,
            endDate: endDate,
            occurrenceCount: occurrenceCount,
            isComplex: isComplex,
            customSummary: customSummary
        )
    }

    private static func readDue(from ek: EKReminder) -> (iso: String?, allDay: Bool) {
        guard let comps = ek.dueDateComponents else { return (nil, false) }
        let isAllDay = comps.hour == nil
        let date: Date?
        if isAllDay {
            date = Calendar.current.date(from: DateComponents(year: comps.year, month: comps.month, day: comps.day, hour: 9, minute: 0))
        } else {
            date = Calendar.current.date(from: comps)
        }
        return (date?.ISO8601Format(), isAllDay)
    }
}
