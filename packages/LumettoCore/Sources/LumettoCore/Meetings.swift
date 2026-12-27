// Which meeting and which tasks to put in front of someone: the next-up bar, the menu bar,
// Shortcuts and the Live Activity all ask here.
import Foundation

extension Array where Element == Event {
    /// The meeting going on, or the next one later today.
    public func nextMeeting(after now: Date, calendar: Calendar = .current) -> Event? {
        filter { e in
            // Not Out of Office, where you are, or a hidden event that is only being shown.
            guard e.allDay != true, !e.isDeclined, !e.isOOO, !e.isWorkLocation, e.isHiddenPreview != true,
                  let s = e.startDate, let f = e.endDate else { return false }
            return f > now && calendar.isDate(s, inSameDayAs: now)
        }
        .min { $0.startDate! < $1.startDate! }
    }

    /// The next meeting, once it is close enough to keep on the Lock Screen.
    public func imminentMeeting(at now: Date, within lead: TimeInterval = 30 * 60, calendar: Calendar = .current) -> Event? {
        nextMeeting(after: now, calendar: calendar).flatMap { $0.startDate!.timeIntervalSince(now) <= lead ? $0 : nil }
    }
}

extension Array where Element == TaskItem {
    /// Overdue or due today and still open, the longest waiting first.
    public func dueByToday(_ now: Date = .now, calendar: Calendar = .current) -> [TaskItem] {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        return filter { !$0.done && ($0.due ?? .distantFuture) < tomorrow }
            .sorted { ($0.due!, $0.title) < ($1.due!, $1.title) }
    }
}

extension Event {
    /// The one word for whose calendar it is on.
    public var accountWord: String {
        switch account {
        case "work": "Work"
        case "icloud": "iCloud"
        default: "Personal"
        }
    }
}
