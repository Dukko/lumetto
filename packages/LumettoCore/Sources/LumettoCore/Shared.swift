// What the apps and their widgets share: one folder in the App Group, and the deep links between
// them. Foundation only, so it builds into both apps and both widget extensions.
import Foundation

public enum Shared: Sendable {
    #if os(macOS)
    // On the Mac a group whose name starts with the team ID needs no registration or profile.
    public static let group = "7JMGXTD37C.app.lumetto.client"
    #else
    public static let group = "group.app.lumetto.client"
    #endif

    /// Cloudflare Access sends an unsigned request to its login page. A 403 that carries the server's
    /// own "detail" is a refusal of this one request, such as a missing calendar permission.
    public static func isSignedOut(_ http: HTTPURLResponse, _ body: Data, server: URL) -> Bool {
        if http.url?.host() != server.host() || http.statusCode == 401 { return true }
        let detail = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["detail"]
        return http.statusCode == 403 && detail == nil
    }

    public static var folder: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) }

    /// Changes an extension couldn't send, for the app to send later. One JSON file each, with
    /// "id", "method", "path" and "body" (see Outbox.swift).
    public static var shareInbox: URL? { folder?.appendingPathComponent("share-inbox", isDirectory: true) }

    public enum File: String, Sendable { case overview = "overview.json", session = "session.json", prefs = "prefs.json", checked = "checked.json" }

    public static func url(_ file: File) -> URL? { folder?.appendingPathComponent(file.rawValue) }

    public static func read<T: Decodable>(_ type: T.Type, _ file: File) -> T? {
        url(file).flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    public static func write(_ data: Data, _ file: File) {
        guard let url = url(file) else { return }
        // Readable while the phone is locked (after the first unlock), or Lock Screen widgets go blank.
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public static func write<T: Encodable>(_ value: T, _ file: File) {
        if let data = try? JSONEncoder().encode(value) { write(data, file) }
    }

    public static func remove(_ file: File) {
        if let url = url(file) { try? FileManager.default.removeItem(at: url) }
    }

    /// The choices in the app that change what a widget may show.
    public struct Prefs: Codable, Equatable, Sendable {
        /// `Source` raw values switched off.
        public var hidden: [String] = []
        public var hiddenLists: [String] = []
        public var calendarColors: [String: String] = [:]
        /// Each calendar's own color, by "account/calendarId".
        public var originalColors: [String: String] = [:]
        public var useICloud = false
        /// Keys of hidden events. Optional so choices saved before this still read.
        public var hiddenEvents: [String]?
        /// Allows meeting titles on CarPlay and Lock Screen widgets and Live Activities. Optional so older files decode.
        public var showTitlesWhenLocked: Bool?
        public var showsTitlesWhenLocked: Bool { showTitlesWhenLocked == true }

        /// The same rule as the apps: lists and main calendars start on, other calendars start off.
        public func isShown(_ key: String) -> Bool { hiddenLists.contains(key) == Prefs.startsHidden(key) }
        public static func startsHidden(_ key: String) -> Bool { key.hasPrefix("cal:") && !key.hasSuffix(":primary") }
        public static func calendarKey(_ account: String?, _ id: String?) -> String { "cal:\(account ?? "personal"):\(id ?? "primary")" }
        public init(hidden: [String] = [], hiddenLists: [String] = [], calendarColors: [String: String] = [:], originalColors: [String: String] = [:], useICloud: Bool = false, hiddenEvents: [String]? = nil, showTitlesWhenLocked: Bool? = nil) {
            self.hidden = hidden
            self.hiddenLists = hiddenLists
            self.calendarColors = calendarColors
            self.originalColors = originalColors
            self.useICloud = useICloud
            self.hiddenEvents = hiddenEvents
            self.showTitlesWhenLocked = showTitlesWhenLocked
        }
    }
}

/// `lumetto://` addresses: where a tap on a widget lands.
public enum DeepLink: Equatable, Sendable {
    case today, tasks, capture
    case day(Date)
    /// `Event.key`.
    case event(String)
    /// `TaskItem.id`.
    case task(String)
    case join(URL)

    public var url: URL {
        var parts = URLComponents()
        parts.scheme = "lumetto"
        switch self {
        case .today: parts.host = "today"
        case .tasks: parts.host = "tasks"
        case .capture: parts.host = "capture"
        case .day(let date):
            parts.host = "day"
            parts.queryItems = [URLQueryItem(name: "t", value: String(Int(date.timeIntervalSince1970)))]
        case .event(let key): parts.host = "event"; parts.queryItems = [URLQueryItem(name: "id", value: key)]
        case .task(let id): parts.host = "task"; parts.queryItems = [URLQueryItem(name: "id", value: id)]
        case .join(let link): parts.host = "join"; parts.queryItems = [URLQueryItem(name: "url", value: link.absoluteString)]
        }
        return parts.url!
    }

    public init?(_ url: URL) {
        guard url.scheme == "lumetto", let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let value = parts.queryItems?.first?.value
        switch parts.host {
        case "today": self = .today
        case "tasks": self = .tasks
        case "capture": self = .capture
        case "day": guard let t = value.flatMap(TimeInterval.init) else { return nil }; self = .day(Date(timeIntervalSince1970: t))
        case "event": guard let value else { return nil }; self = .event(value)
        case "task": guard let value else { return nil }; self = .task(value)
        case "join":
            // Anyone can write a lumetto:// link, so only meeting addresses are passed on.
            guard let value, let link = Event.meetingLink(in: value), link.absoluteString == value, link.scheme == "https" else { return nil }
            self = .join(link)
        default: return nil
        }
    }
}

/// Resolves the `openHour` preference: `0...23` for a fixed hour, or `-1` for the current time.
public enum OpenHour: Sendable {
    public static let currentTime = -1

    /// Target hour to scroll to at the top of a day/week grid (one hour before `now` when set to
    /// `currentTime`), clamped to `first..<last`.
    public static func scrollHour(_ stored: Int, first: Int, last: Int, now: Date = .now, calendar: Calendar = .current) -> Int {
        let upper = max(first, last - 1)
        let target = stored < 0 ? calendar.component(.hour, from: now) - 1 : stored
        return max(first, min(upper, target))
    }
}

public extension Bundle {
    /// Human-readable version and build string, e.g. `"1.0 (13)"`.
    var lumettoVersionDisplay: String {
        let short = infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        if let build = infoDictionary?["CFBundleVersion"] as? String, !build.isEmpty {
            return "\(short) (\(build))"
        }
        return short
    }
}

/// Pure calculations for Lamp Focus — the warm study-lamp spotlight over the next 3 hours.
public enum LampFocusWindow: Sendable {
    public static let leadMinutes = 15
    public static let durationMinutes = 180

    /// Date interval spanning `[now - 15m, now + 3h]`.
    public static func interval(now: Date = .now) -> DateInterval {
        let start = now.addingTimeInterval(TimeInterval(-leadMinutes * 60))
        let end = now.addingTimeInterval(TimeInterval(durationMinutes * 60))
        return DateInterval(start: start, end: end)
    }

    /// True when a timed event overlaps the next 3 hours. All-day events are dimmed during Lamp Focus.
    public static func contains(event: Event, now: Date = .now, calendar: Calendar = .current) -> Bool {
        guard event.allDay != true, let start = event.startDate, let end = event.endDate else { return false }
        let windowEnd = now.addingTimeInterval(TimeInterval(durationMinutes * 60))
        return start < windowEnd && end > now
    }

    /// True when an open task is overdue or due within the next 3 hours (all-day tasks due today included).
    public static func contains(
        taskDue due: Date?,
        allDay: Bool,
        done: Bool,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> Bool {
        guard !done, let due else { return false }
        if allDay {
            let startOfToday = calendar.startOfDay(for: now)
            let endOfToday = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? startOfToday.addingTimeInterval(86400)
            return due < endOfToday
        }
        let windowEnd = now.addingTimeInterval(TimeInterval(durationMinutes * 60))
        return due <= windowEnd
    }

    /// Clamped minute range within `[firstHour * 60, lastHour * 60]` for `day` if it is today.
    public static func minuteRange(
        on day: Date,
        now: Date = .now,
        firstHour: Int,
        lastHour: Int,
        calendar: Calendar = .current
    ) -> ClosedRange<Int>? {
        guard calendar.isDate(day, inSameDayAs: now) else { return nil }
        let nowMins = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
        let start = max(firstHour * 60, nowMins - leadMinutes)
        let end = min(lastHour * 60, nowMins + durationMinutes)
        return start < end ? start...end : nil
    }

    /// Human-readable range label for the spotlight bar, e.g. `"2:15 PM – 5:15 PM"`.
    public static func windowLabel(
        now: Date = .now,
        formatter: (Date) -> String = { $0.formatted(date: .omitted, time: .shortened) }
    ) -> String {
        let end = now.addingTimeInterval(TimeInterval(durationMinutes * 60))
        return "\(formatter(now)) – \(formatter(end))"
    }
}

/// Deduplicates dated Trello cards against calendar events that already represent them on the same day.
public enum TrelloCalendarFilter: Sendable {
    private static let chunkSuffixRegex = try! NSRegularExpression(pattern: #"\s*\(\d+/\d+\)$"#)

    /// Pre-indexed day buckets for O(E + T + C) deduplication across a calendar window.
    public struct Index: Sendable {
        struct Entry: Sendable {
            let keys: Set<String>
            let lowerDescriptions: [String]
            let normalizedTitle: String
        }

        private let linkedEventKeysByCard: [String: Set<String>]
        private let entriesByDay: [Date: [Entry]]
        private let calendar: Calendar

        public init(visibleEvents: [Event], timeblocks: [Timeblock], calendar: Calendar = .current) {
            self.calendar = calendar
            var linked: [String: Set<String>] = [:]
            for tb in timeblocks where !tb.cardId.isEmpty {
                linked[tb.cardId, default: []].insert(tb.eventKey)
            }
            self.linkedEventKeysByCard = linked

            var buckets: [Date: [Entry]] = [:]
            for event in visibleEvents {
                if event.isDeclined || event.isHiddenPreview == true { continue }
                guard let start = event.startDate, let end = event.endDate, end > start else { continue }
                let candidates = event.copies ?? [event]
                let entry = Entry(
                    keys: Set(candidates.map { "event:\($0.account ?? "personal"):\($0.id)" }),
                    lowerDescriptions: candidates.compactMap { $0.description?.lowercased() },
                    normalizedTitle: TrelloCalendarFilter.normalizedTitle(event.summary)
                )
                var day = calendar.startOfDay(for: start)
                while day < end {
                    buckets[day, default: []].append(entry)
                    guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                    day = next
                }
            }
            self.entriesByDay = buckets
        }

        public func isRepresented(card: Card, due: Date) -> Bool {
            let dayStart = calendar.startOfDay(for: due)
            guard let entries = entriesByDay[dayStart], !entries.isEmpty else { return false }
            let linkedKeys = linkedEventKeysByCard[card.id]
            let cardTitle = TrelloCalendarFilter.normalizedTitle(card.name)
            let marker = "trello card \(card.id.lowercased())"

            for entry in entries {
                if let linkedKeys, !linkedKeys.isDisjoint(with: entry.keys) { return true }
                if entry.lowerDescriptions.contains(where: { $0.contains(marker) }) { return true }
                if !cardTitle.isEmpty && entry.normalizedTitle == cardTitle { return true }
            }
            return false
        }
    }

    /// Trims, strips a trailing chunk suffix like `" (1/2)"`, collapses whitespace, and lowercases.
    public static func normalizedTitle(_ raw: String?) -> String {
        guard let raw else { return "" }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let stripped: String
        if trimmed.hasSuffix(")") {
            let nsRange = NSRange(trimmed.startIndex..., in: trimmed)
            stripped = chunkSuffixRegex.stringByReplacingMatches(in: trimmed, range: nsRange, withTemplate: "")
        } else {
            stripped = trimmed
        }
        return stripped
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .lowercased()
    }

    /// True when a visible, non-declined event on the same calendar day already represents `card`.
    public static func isRepresentedByEvent(
        card: Card,
        due: Date,
        visibleEvents: [Event],
        timeblocks: [Timeblock],
        calendar: Calendar = .current
    ) -> Bool {
        Index(visibleEvents: visibleEvents, timeblocks: timeblocks, calendar: calendar)
            .isRepresented(card: card, due: due)
    }
}

/// Default and clamped working hours for Organize my day (avoids expanding to evenings for personal accounts).
public enum OrganizeWorkHours: Sendable {
    public static let defaultStart = 9
    public static let defaultEnd = 16

    public static func clamped(start: Int, end: Int) -> (start: Int, end: Int) {
        let s = max(5, min(21, start))
        let e = max(s + 1, min(22, end))
        return (s, e)
    }
}

public struct OrganizeApplyItem: Equatable, Sendable {
    public var source: String?
    public var taskId: String?
    public var title: String
    public var start: Date
    public var end: Date
    public var startRaw: String
    public var endRaw: String

    public init(
        source: String?,
        taskId: String?,
        title: String,
        start: Date,
        end: Date,
        startRaw: String,
        endRaw: String
    ) {
        self.source = source
        self.taskId = taskId
        self.title = title
        self.start = start
        self.end = end
        self.startRaw = startRaw
        self.endRaw = endRaw
    }
}

public struct TrelloDueTarget: Equatable, Sendable {
    public var cardId: String
    public var start: Date
    public var startRaw: String

    public init(cardId: String, start: Date, startRaw: String) {
        self.cardId = cardId
        self.start = start
        self.startRaw = startRaw
    }
}

/// Partitions planned blocks so Trello items never route into calendar event creation.
public struct OrganizeApplyPartition: Equatable, Sendable {
    public var trelloUpdates: [TrelloDueTarget]
    public var eventBlocks: [OrganizeApplyItem]
    public var missingTrelloCardTitles: [String]

    public static func split(_ items: [OrganizeApplyItem]) -> OrganizeApplyPartition {
        var trelloByCard: [String: TrelloDueTarget] = [:]
        var eventBlocks: [OrganizeApplyItem] = []
        var missingTitles: [String] = []

        for item in items {
            let source = (item.source ?? "trello").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if source == "trello" {
                let cid = (item.taskId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if cid.isEmpty {
                    missingTitles.append(item.title)
                } else if let existing = trelloByCard[cid] {
                    if item.start < existing.start {
                        trelloByCard[cid] = TrelloDueTarget(cardId: cid, start: item.start, startRaw: item.startRaw)
                    }
                } else {
                    trelloByCard[cid] = TrelloDueTarget(cardId: cid, start: item.start, startRaw: item.startRaw)
                }
            } else {
                eventBlocks.append(item)
            }
        }

        let sortedTrello = trelloByCard.values.sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            return $0.cardId < $1.cardId
        }
        return OrganizeApplyPartition(
            trelloUpdates: sortedTrello,
            eventBlocks: eventBlocks,
            missingTrelloCardTitles: missingTitles
        )
    }
}

public struct FocusTimeBlock: Equatable, Identifiable, Sendable {
    public var id: String
    public var start: Date
    public var end: Date
    public var startRaw: String
    public var endRaw: String
    public var durationMinutes: Int
    public var taskCount: Int
    public var taskMinutes: Int
    public var title: String

    public init(
        id: String,
        start: Date,
        end: Date,
        startRaw: String,
        endRaw: String,
        durationMinutes: Int,
        taskCount: Int,
        taskMinutes: Int,
        title: String = "Focus Time"
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.startRaw = startRaw
        self.endRaw = endRaw
        self.durationMinutes = durationMinutes
        self.taskCount = taskCount
        self.taskMinutes = taskMinutes
        self.title = title
    }
}

/// Plans protected "Focus Time" blocks on the Work calendar when a work day accumulates several time-consuming tasks.
public enum FocusTimePlanner: Sendable {
    public static func isWorkDay(_ date: Date, existingEvents: [Event] = [], timeZone: TimeZone = .current) -> Bool {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let weekday = cal.component(.weekday, from: date)
        // Sunday = 1, Saturday = 7
        guard weekday >= 2 && weekday <= 6 else { return false }
        let dayStart = cal.startOfDay(for: date)
        guard let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) else { return true }
        for ev in existingEvents {
            guard ev.isOOO, ev.allDay == true, ev.myResponse != "declined" else { continue }
            guard let s = ev.startDate else { continue }
            let e = ev.endDate ?? cal.date(byAdding: .day, value: 1, to: s) ?? dayEnd
            if s < dayEnd && e > dayStart {
                return false
            }
        }
        return true
    }

    public static func plan(
        items: [OrganizeApplyItem],
        targetDate: Date,
        existingEvents: [Event] = [],
        targetCalendarAccount: String? = nil,
        targetCalendarId: String? = nil,
        timeZone: TimeZone = .current,
        maxGapMinutes: Int = 30
    ) -> [FocusTimeBlock] {
        guard isWorkDay(targetDate, existingEvents: existingEvents, timeZone: timeZone) else { return [] }
        let sorted = items
            .filter { $0.end > $0.start }
            .sorted { $0.start < $1.start }
        let dayTotalTasks = sorted.count
        guard dayTotalTasks >= 2 else { return [] }
        let dayTotalMinutes = sorted.reduce(0) { $0 + max(0, Int(($1.end.timeIntervalSince($1.start) / 60.0).rounded())) }

        struct Cluster {
            var start: Date
            var end: Date
            var startRaw: String
            var endRaw: String
            var taskCount: Int
            var taskMinutes: Int
        }

        let maxGap = TimeInterval(max(0, maxGapMinutes) * 60)
        var clusters: [Cluster] = []
        for item in sorted {
            let mins = max(0, Int((item.end.timeIntervalSince(item.start) / 60.0).rounded()))
            if let lastIdx = clusters.indices.last,
               item.start.timeIntervalSince(clusters[lastIdx].end) <= maxGap {
                if item.end > clusters[lastIdx].end {
                    clusters[lastIdx].end = item.end
                    clusters[lastIdx].endRaw = item.endRaw
                }
                clusters[lastIdx].taskCount += 1
                clusters[lastIdx].taskMinutes += mins
            } else {
                clusters.append(Cluster(
                    start: item.start,
                    end: item.end,
                    startRaw: item.startRaw,
                    endRaw: item.endRaw,
                    taskCount: 1,
                    taskMinutes: mins
                ))
            }
        }

        let isoFmt = ISO8601DateFormatter()
        isoFmt.timeZone = timeZone
        isoFmt.formatOptions = [.withInternetDateTime]

        let existingFocus = existingEvents.filter { ev in
            guard ev.myResponse != "declined", ev.allDay != true else { return false }
            guard (ev.summary ?? "").localizedCaseInsensitiveContains("focus time") else { return false }
            if let acct = targetCalendarAccount, !acct.isEmpty, let evAcct = ev.account, evAcct != acct {
                return false
            }
            if let cid = targetCalendarId, !cid.isEmpty, let evCid = ev.calendarId, evCid != cid {
                return false
            }
            return true
        }

        var result: [FocusTimeBlock] = []
        for (idx, cluster) in clusters.enumerated() {
            let qualifies = (cluster.taskCount >= 2 && cluster.taskMinutes >= 60)
                || (dayTotalTasks >= 2 && dayTotalMinutes >= 90 && cluster.taskMinutes >= 45)
            guard qualifies else { continue }
            let overlapsExisting = existingFocus.contains { ev in
                guard let es = ev.startDate, let ee = ev.endDate else { return false }
                return es < cluster.end && ee > cluster.start
            }
            if overlapsExisting { continue }
            let dur = max(15, Int((cluster.end.timeIntervalSince(cluster.start) / 60.0).rounded()))
            let startRaw = cluster.startRaw.isEmpty ? isoFmt.string(from: cluster.start) : cluster.startRaw
            let endRaw = cluster.endRaw.isEmpty ? isoFmt.string(from: cluster.end) : cluster.endRaw
            result.append(FocusTimeBlock(
                id: "focus-\(idx)-\(Int(cluster.start.timeIntervalSince1970))",
                start: cluster.start,
                end: cluster.end,
                startRaw: startRaw,
                endRaw: endRaw,
                durationMinutes: dur,
                taskCount: cluster.taskCount,
                taskMinutes: cluster.taskMinutes,
                title: "Focus Time"
            ))
        }
        return result
    }
}

/// Formats Markdown note content into the subset Granola preserves when pasted.
public enum GranolaMarkdown {
    private static let calloutRegex = try! NSRegularExpression(pattern: #"^>\s*\[![a-zA-Z0-9_-]+\][-+]?\s*(.*)$"#)
    private static let tableSepRegex = try! NSRegularExpression(pattern: #"^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)+\|?\s*$"#)
    private static let deepHeadingRegex = try! NSRegularExpression(pattern: #"^#{3,6}\s+"#)
    private static let trailingSpaceRegex = try! NSRegularExpression(pattern: #"\s+$"#)
    private static let multiBlankRegex = try! NSRegularExpression(pattern: #"\n{3,}"#)

    public static func format(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        if text.hasPrefix("---\n") {
            let lines = text.components(separatedBy: "\n")
            if let endIdx = lines.dropFirst().prefix(80).firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
                text = lines[(endIdx + 1)...].joined(separator: "\n")
            }
        }

        var output: [String] = []

        for rawLine in text.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed == "<!-- lumetto:granola-start -->" || trimmed == "<!-- lumetto:granola-end -->" {
                continue
            }
            let fullRange = NSRange(trimmed.startIndex..., in: trimmed)
            if let match = deepHeadingRegex.firstMatch(in: trimmed, range: fullRange),
               let r = Range(match.range, in: trimmed) {
                output.append("## " + String(trimmed[r.upperBound...]))
                continue
            }
            if let match = calloutRegex.firstMatch(in: trimmed, range: fullRange),
               match.numberOfRanges > 1, let r = Range(match.range(at: 1), in: trimmed) {
                let label = String(trimmed[r]).trimmingCharacters(in: .whitespaces)
                if !label.isEmpty { output.append("## " + label) }
                continue
            }
            if trimmed.hasPrefix(">") {
                var stripped = rawLine
                if let gt = stripped.firstIndex(of: ">") {
                    stripped.remove(at: gt)
                    if stripped.first == " " { stripped.removeFirst() }
                }
                output.append(stripped)
                continue
            }
            if tableSepRegex.firstMatch(in: trimmed, range: fullRange) != nil {
                continue
            }
            if trimmed.hasPrefix("|") && trimmed.hasSuffix("|") && trimmed.filter({ $0 == "|" }).count >= 2 {
                let inner = String(trimmed.dropFirst().dropLast())
                let cells = inner.split(separator: "|", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                if !cells.isEmpty { output.append("- " + cells.joined(separator: " — ")) }
                continue
            }
            output.append(trailingSpaceRegex.stringByReplacingMatches(
                in: rawLine,
                range: NSRange(rawLine.startIndex..., in: rawLine),
                withTemplate: ""
            ))
        }

        let joined = output.joined(separator: "\n")
        return multiBlankRegex.stringByReplacingMatches(
            in: joined,
            range: NSRange(joined.startIndex..., in: joined),
            withTemplate: "\n\n"
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum SearchScope: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case events = "Events"
    case tasks = "Tasks"
    case notes = "Notes"

    public var id: String { rawValue }

    public var apiValue: String {
        switch self {
        case .all: "all"
        case .events: "events"
        case .tasks: "tasks"
        case .notes: "notes"
        }
    }
}

/// Shared multi-token matcher, deduplicator, and ranker for unified Search across platforms.
public enum LumettoSearch: Sendable {
    public static func tokens(in query: String) -> [String] {
        query
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    public static func matches(query: String, fields: [String?]) -> Bool {
        let terms = tokens(in: query)
        guard !terms.isEmpty else { return false }
        let haystack = fields
            .compactMap { $0 }
            .joined(separator: " ")
            .lowercased()
        guard !haystack.isEmpty else { return false }
        return terms.allSatisfy { haystack.contains($0) }
    }

    public static func eventFields(_ event: Event) -> [String?] {
        var fields: [String?] = [
            event.summary,
            event.location,
            event.description,
            event.calendarName,
            event.account,
            event.organizer?.name,
            event.organizer?.email,
        ]
        for person in event.attendees ?? [] {
            fields.append(person.name)
            fields.append(person.email)
        }
        return fields
    }

    public static func reminderFields(_ reminder: Reminder) -> [String?] {
        [reminder.title, reminder.notes, reminder.listTitle]
    }

    public static func cardFields(_ card: Card) -> [String?] {
        var fields: [String?] = [card.name, card.desc, card.boardName, card.listName]
        for cl in card.checklists ?? [] {
            fields.append(cl.name)
            for item in cl.items ?? [] {
                fields.append(item.name)
            }
        }
        return fields
    }

    public static func deduplicateEvents(_ events: [Event]) -> [Event] {
        var seen = Set<String>()
        var out: [Event] = []
        for ev in events {
            if seen.insert(ev.key).inserted {
                out.append(ev)
            }
        }
        return out
    }

    /// Upcoming events first (ascending), then past events (most-recent-first), then undated events.
    public static func sortEvents(_ events: [Event], relativeTo now: Date = .now) -> [Event] {
        events.sorted { lhs, rhs in
            let ld = lhs.startDate
            let rd = rhs.startDate
            switch (ld, rd) {
            case (nil, nil):
                return (lhs.summary ?? "").localizedCaseInsensitiveCompare(rhs.summary ?? "") == .orderedAscending
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (let l?, let r?):
                let lUp = l >= now
                let rUp = r >= now
                if lUp != rUp { return lUp }
                return lUp ? (l < r) : (l > r)
            }
        }
    }
}

public enum EventResizeEdge: Equatable, Sendable {
    case top, bottom
}

/// Pure snap, clamp, date-conversion, and formatting helpers for interactive event resizing.
public enum EventResizeMath: Sendable {
    public static let snapMinutes = 15
    public static let minDurationMinutes = 15

    /// Computes snapped, clamped `[start, end]` minute offsets for dragging either the top or bottom edge.
    public static func resizedRange(
        edge: EventResizeEdge,
        originalStartMinutes: Int,
        originalEndMinutes: Int,
        deltaY: Double,
        hourHeight: Double,
        minMinute: Int,
        maxMinute: Int,
        step: Int = snapMinutes
    ) -> (start: Int, end: Int) {
        let safeStep = max(1, step)
        let rawMinutes = (deltaY / max(1.0, hourHeight)) * 60.0
        let deltaMinutes = Int((rawMinutes / Double(safeStep)).rounded()) * safeStep
        switch edge {
        case .top:
            let upper = max(minMinute, originalEndMinutes - minDurationMinutes)
            let newStart = max(minMinute, min(upper, originalStartMinutes + deltaMinutes))
            return (newStart, max(originalEndMinutes, newStart + minDurationMinutes))
        case .bottom:
            let lower = min(maxMinute, originalStartMinutes + minDurationMinutes)
            let newEnd = max(lower, min(maxMinute, originalEndMinutes + deltaMinutes))
            return (min(originalStartMinutes, newEnd - minDurationMinutes), newEnd)
        }
    }

    /// Converts snapped minute offsets on `day` back to `Date` values, handling midnight (`24 * 60`)
    /// and preserving the untouched endpoint on multi-day events.
    public static func dates(
        edge: EventResizeEdge,
        on day: Date,
        startMinutes: Int,
        endMinutes: Int,
        originalStart: Date,
        originalEnd: Date,
        calendar: Calendar = .current
    ) -> (start: Date, end: Date) {
        let dayStart = calendar.startOfDay(for: day)
        let newStart: Date = switch edge {
        case .top:
            calendar.date(byAdding: .minute, value: startMinutes, to: dayStart) ?? originalStart
        case .bottom:
            originalStart
        }
        let newEnd: Date = switch edge {
        case .top:
            originalEnd
        case .bottom:
            calendar.date(byAdding: .minute, value: endMinutes, to: dayStart) ?? originalEnd
        }
        let safeEnd = max(newEnd, newStart.addingTimeInterval(TimeInterval(minDurationMinutes * 60)))
        return (newStart, safeEnd)
    }

    /// Concise duration label, e.g. `"15m"`, `"45m"`, `"1h"`, `"1h 30m"`.
    public static func durationLabel(minutes: Int) -> String {
        let clamped = max(1, minutes)
        let hours = clamped / 60
        let mins = clamped % 60
        if hours == 0 { return "\(mins)m" }
        if mins == 0 { return "\(hours)h" }
        return "\(hours)h \(mins)m"
    }

    /// Signed delta label, e.g. `"+30m"`, `"−15m"`, `"+1h 15m"`, or `nil` when unchanged.
    public static func deltaLabel(deltaMinutes: Int) -> String? {
        guard deltaMinutes != 0 else { return nil }
        let sign = deltaMinutes > 0 ? "+" : "−"
        return sign + durationLabel(minutes: abs(deltaMinutes))
    }
}
