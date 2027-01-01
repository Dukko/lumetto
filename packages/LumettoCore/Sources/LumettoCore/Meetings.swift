// Which meeting and which tasks to put in front of someone: the next-up bar, the menu bar,
// Shortcuts and the Live Activity all ask here.
import Foundation

extension Array where Element == Event {
    /// The meeting going on, or the next one later today.
    public func nextMeeting(after now: Date, calendar: Calendar = .current) -> Event? {
        upcomingMeetings(after: now, limit: 1, calendar: calendar).first
    }

    /// Up to `limit` remaining meetings today, starting with any meeting in progress.
    public func upcomingMeetings(after now: Date, limit: Int = 3, calendar: Calendar = .current) -> [Event] {
        guard limit > 0 else { return [] }
        let found = filter { e in
            // Not Out of Office, where you are, or a hidden event that is only being shown.
            guard e.allDay != true, !e.isDeclined, !e.isOOO, !e.isWorkLocation, e.isHiddenPreview != true,
                  let s = e.startDate, let f = e.endDate else { return false }
            return f > now && calendar.isDate(s, inSameDayAs: now)
        }
        .sorted { $0.startDate! < $1.startDate! }
        return Array(found.prefix(limit))
    }

    /// The first remaining meeting today that carries a physical destination rather than a video link.
    public func nextNavigableMeeting(after now: Date, calendar: Calendar = .current) -> Event? {
        upcomingMeetings(after: now, limit: count, calendar: calendar).first { $0.physicalLocation != nil }
    }

    /// The next meeting, once it is close enough to keep on the Lock Screen.
    public func imminentMeeting(at now: Date, within lead: TimeInterval = 30 * 60, calendar: Calendar = .current) -> Event? {
        nextMeeting(after: now, calendar: calendar).flatMap { $0.startDate!.timeIntervalSince(now) <= lead ? $0 : nil }
    }

    /// The first remaining meeting today with a video link that is in progress or starts within `lead`.
    public func joinableImminentMeeting(at now: Date, within lead: TimeInterval = 15 * 60, calendar: Calendar = .current) -> Event? {
        upcomingMeetings(after: now, limit: count, calendar: calendar).first { event in
            guard event.meetingURL != nil, let start = event.startDate else { return false }
            return start.timeIntervalSince(now) <= lead
        }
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

    private static let urlRegex = try! NSRegularExpression(pattern: #"https?://[^\s<>"')\]]+"#, options: .caseInsensitive)
    private static let bareLinkRegex = try! NSRegularExpression(
        pattern: #"\b(?:meet\.google\.com|(?:[\w-]+\.)*zoom\.(?:us|com)|(?:[\w-]+\.)*zoomgov\.com|teams\.(?:microsoft|live)\.com|(?:[\w-]+\.)*webex\.com)/[^\s<>"')\]]+"#,
        options: .caseInsensitive
    )
    private static let emptyBracketsRegex = try! NSRegularExpression(pattern: #"\(\s*\)|\[\s*\]"#)
    private static let whitespaceRegex = try! NSRegularExpression(pattern: #"\s+"#)
    private static let virtualLabels: Set<String> = [
        "zoom", "zoom meeting", "zoom link", "google meet", "google meet link", "meet",
        "microsoft teams", "microsoft teams meeting", "teams", "teams meeting",
        "webex", "webex meeting", "cisco webex", "facetime", "slack huddle",
        "online", "virtual", "remote", "video call", "phone", "phone call", "call"
    ]

    /// A cleaned street address or room name, or nil for online-only links and generic virtual labels.
    public var physicalLocation: String? {
        guard var raw = location?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        // Strip full URLs (Zoom, Meet, Teams, Webex, etc.) and bare schemeless meeting links.
        if raw.range(of: "http", options: .caseInsensitive) != nil {
            raw = Self.urlRegex.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: " ")
        }
        if raw.contains(".") {
            raw = Self.bareLinkRegex.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: " ")
        }
        // Drop only empty wrapper brackets left behind after removing a link; preserve real parentheticals like "(Suite 400)".
        raw = Self.emptyBracketsRegex.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: " ")
        raw = Self.whitespaceRegex.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: " ")
        raw = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "|,;-:")))
        guard !raw.isEmpty else { return nil }
        if Self.virtualLabels.contains(raw.lowercased()) { return nil }
        return raw
    }

    /// First segment of `physicalLocation` before the comma (e.g. "120 Market St" or "Studio B").
    public var shortLocation: String? {
        guard let place = physicalLocation else { return nil }
        let head = place.split(separator: ",", maxSplits: 1).first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        return head.isEmpty ? place : head
    }
}

/// Concise, plain-prose spoken summaries for CarPlay and Siri commute queries.
public enum CommuteBrief {
    public static func deterministic(events: [Event], now: Date = .now, calendar: Calendar = .current) -> String {
        let upcoming = events.upcomingMeetings(after: now, limit: 3, calendar: calendar)
        guard !upcoming.isEmpty else {
            return "Your calendar is clear for the rest of today."
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        let parts: [String] = upcoming.map { event in
            let trimmed = (event.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let name = trimmed.isEmpty ? "Untitled meeting" : trimmed
            let start = event.startDate ?? now
            let end = event.endDate ?? start
            let whereSuffix: String
            if let place = event.shortLocation {
                whereSuffix = " at \(place)"
            } else if event.meetingURL != nil {
                whereSuffix = " online"
            } else {
                whereSuffix = ""
            }
            if start <= now {
                return "Now: \(name) until \(formatter.string(from: end))\(whereSuffix)."
            }
            return "At \(formatter.string(from: start)): \(name)\(whereSuffix)."
        }
        return parts.joined(separator: " ")
    }
}
