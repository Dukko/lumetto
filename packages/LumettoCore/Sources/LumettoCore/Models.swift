import Foundation

// Shape of GET /api/v1/overview. Fields are optional so a missing source doesn't break decoding.
public struct Overview: Codable, Equatable, Sendable {
    public var timeblocks: [Timeblock]?
    public var status: Status?
    public var calendar: CalendarData?
    public var reminders: RemindersData?
    public var trello: TrelloData?
    public var errors: [String: String]?
    public init(timeblocks: [Timeblock]? = nil, status: Status? = nil, calendar: CalendarData? = nil, reminders: RemindersData? = nil, trello: TrelloData? = nil, errors: [String: String]? = nil) {
        self.timeblocks = timeblocks
        self.status = status
        self.calendar = calendar
        self.reminders = reminders
        self.trello = trello
        self.errors = errors
    }
}

public struct Timeblock: Codable, Equatable, Sendable {
    public var eventKey: String
    public var cardId: String
    public var cardName: String?
    public var completed: Bool?
    /// Set on a reminder's block, which has an empty `cardId`.
    public var reminderTitle: String?
    public var source: String?
    public var reminderId: String?
    public var eventId: String?
    public var account: String?
    public var calendarId: String?
    public var summary: String?
    public var start: String?
    public var end: String?
    public init(eventKey: String, cardId: String, cardName: String? = nil, completed: Bool? = nil, reminderTitle: String? = nil, source: String? = nil, reminderId: String? = nil, eventId: String? = nil, account: String? = nil, calendarId: String? = nil, summary: String? = nil, start: String? = nil, end: String? = nil) {
        self.eventKey = eventKey
        self.cardId = cardId
        self.cardName = cardName
        self.completed = completed
        self.reminderTitle = reminderTitle
        self.source = source
        self.reminderId = reminderId
        self.eventId = eventId
        self.account = account
        self.calendarId = calendarId
        self.summary = summary
        self.start = start
        self.end = end
    }
}

public struct Status: Codable, Equatable, Sendable {
    public struct Google: Codable, Equatable, Sendable {
        public var accounts: [String: Account]?
        public init(accounts: [String: Account]? = nil) {
            self.accounts = accounts
        }
    }
    public struct Account: Codable, Equatable, Sendable {
        public var connected: Bool?
        public init(connected: Bool? = nil) {
            self.connected = connected
        }
    }
    public struct EventKitStatus: Codable, Equatable, Sendable {
        public var connected: Bool?
        public init(connected: Bool? = nil) {
            self.connected = connected
        }
    }
    public struct Trello: Codable, Equatable, Sendable {
        public var configured: Bool?
        public init(configured: Bool? = nil) {
            self.configured = configured
        }
    }
    public struct Obsidian: Codable, Equatable, Sendable {
        public var connected: Bool?
        public var noteCount: Int?
        public init(connected: Bool? = nil, noteCount: Int? = nil) {
            self.connected = connected
            self.noteCount = noteCount
        }
    }
    public var obsidian: Obsidian?
    public var google: Google?
    public var eventkit: EventKitStatus?
    public var trello: Trello?
    public init(obsidian: Obsidian? = nil, google: Google? = nil, eventkit: EventKitStatus? = nil, trello: Trello? = nil) {
        self.obsidian = obsidian
        self.google = google
        self.eventkit = eventkit
        self.trello = trello
    }
}

public struct CalendarProblems: Decodable, Equatable, Sendable {
    public var errors: [String: String]?
    public init(errors: [String: String]? = nil) {
        self.errors = errors
    }
}

public struct CalendarData: Codable, Equatable, Sendable {
    public var events: [Event]?
    public var sources: [String: String]?

    public enum Keys: String, CodingKey, Sendable { case events, sources }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        events = try c.decodeIfPresent([Event].self, forKey: .events)
        sources = try? c.decodeIfPresent([String: String].self, forKey: .sources)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encodeIfPresent(events, forKey: .events)
        try c.encodeIfPresent(sources, forKey: .sources)
    }
    public init(events: [Event]? = nil, sources: [String: String]? = nil) {
        self.events = events
        self.sources = sources
    }
}

public struct OOOProperties: Codable, Hashable, Sendable {
    public var autoDeclineMode: String?
    public var declineMessage: String?
    public init(autoDeclineMode: String? = nil, declineMessage: String? = nil) {
        self.autoDeclineMode = autoDeclineMode
        self.declineMessage = declineMessage
    }
}

/// One calendar inside an account (EventKit source or self-hosted server account).
public struct CalendarInfo: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var account: String
    public var name: String
    /// Display name of the parent account (e.g. `EKCalendar.source.title` like "iCloud", "Google", "Exchange").
    public var sourceTitle: String?
    /// Its own color, as "#rrggbb".
    public var color: String?
    /// Only known for EventKit calendars.
    public var writable: Bool?
    /// Calendars you can see but not add to.
    public var readOnly: Bool?
    public var isSubscribed: Bool?
    public var isImmutable: Bool?
    public var subscriptionURL: String?
    public var lastError: String?
    public var lastSyncedAt: Date?
    public var isPrimary: Bool?
    public var accessRole: String?
    public var provider: String?

    public enum CodingKeys: String, CodingKey, Sendable {
        case id, account, name, sourceTitle, color, writable, readOnly
        case isSubscribed, isImmutable, subscriptionURL, lastError, lastSyncedAt
        case isPrimary = "primary"
        case accessRole, provider
    }

    public var isLumettoSubscription: Bool { account == SubscribedCalendar.accountSlug }
    public var isGoogleManaged: Bool {
        provider == "google"
            || provider == "google-server"
            || account.hasPrefix(DirectGoogleCalendarClient.accountPrefix)
    }
    public var isGoogleOwner: Bool { accessRole == "owner" || isPrimary == true }
    public var canDeletePermanentlyInGoogle: Bool { isGoogleManaged && isGoogleOwner && isPrimary != true }
    public var canUnsubscribeInGoogle: Bool { isGoogleManaged && isPrimary != true }
    public var canManageInLumetto: Bool {
        isLumettoSubscription || isGoogleManaged || (isImmutable != true && writable == true)
    }

    public init(
        id: String,
        account: String,
        name: String,
        sourceTitle: String? = nil,
        color: String? = nil,
        writable: Bool? = nil,
        readOnly: Bool? = nil,
        isSubscribed: Bool? = nil,
        isImmutable: Bool? = nil,
        subscriptionURL: String? = nil,
        lastError: String? = nil,
        lastSyncedAt: Date? = nil,
        isPrimary: Bool? = nil,
        accessRole: String? = nil,
        provider: String? = nil
    ) {
        self.id = id
        self.account = account
        self.name = name
        self.sourceTitle = sourceTitle
        self.color = color
        self.writable = writable
        self.readOnly = readOnly
        self.isSubscribed = isSubscribed
        self.isImmutable = isImmutable
        self.subscriptionURL = subscriptionURL
        self.lastError = lastError
        self.lastSyncedAt = lastSyncedAt
        self.isPrimary = isPrimary
        self.accessRole = accessRole
        self.provider = provider
    }
}

/// A guest or organizer of an invitation.
public struct EventPerson: Codable, Hashable, Sendable {
    public var name: String?
    public var email: String?
    public var responseStatus: String?
    public var isSelf: Bool?
    public var label: String? { [name, email].compactMap { $0 }.first { !$0.isEmpty } }
    public enum CodingKeys: String, CodingKey, Sendable {
        case name, email, responseStatus
        case isSelf = "self"
    }
    public init(name: String? = nil, email: String? = nil, responseStatus: String? = nil, isSelf: Bool? = nil) {
        self.name = name
        self.email = email
        self.responseStatus = responseStatus
        self.isSelf = isSelf
    }
}

public enum EventDeleteScope: String, Codable, Hashable, Sendable {
    case thisEvent = "this"
    case allEvents = "all"
}

public struct Event: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var account: String?
    public var sourceTitle: String?
    public var calendarId: String?
    public var calendarName: String?
    /// Only on events given their own color.
    public var color: String?
    public var summary: String?
    public var location: String?
    public var description: String?
    public var conferenceUrl: String?
    public var start: String?
    public var end: String?
    public var allDay: Bool?
    public var eventType: String?
    public var transparency: String?
    public var outOfOfficeProperties: OOOProperties?
    public var readOnly: Bool?
    /// Your reply, if you are on the guest list: needsAction, accepted, tentative or declined.
    public var myResponse: String?
    public var organizer: EventPerson?
    public var attendees: [EventPerson]?
    public var recurringEventId: String?
    /// A busy block Lumetto copied to another calendar.
    public var isLumettoMirror: Bool?
    /// The same meeting on every calendar it is on, this one first. Set by `collapsed`.
    public var copies: [Event]?
    /// Hidden, and only drawn because hidden events are being shown. Set by the store.
    public var isHiddenPreview: Bool?
    /// EventKit's own external id, which is what the web app knows an iCloud event by. Set on this device.
    public var externalID: String?

    /// Use this to tell events apart: a shared invite has the same `id` on both accounts.
    public var key: String { "\(account ?? "personal"):\(id)" }
    public var isOOO: Bool { eventType == "outOfOffice" }
    /// Google's "Home" or "Office" entry: where you are, not something that happens.
    /// Matches Google's explicit `workingLocation` type as well as EventKit-synced all-day
    /// free working-location entries that lose Google's `eventType` over CalDAV.
    public var isWorkLocation: Bool {
        if eventType == "workingLocation" { return true }
        guard eventType == nil,
              allDay == true,
              (attendees ?? []).isEmpty,
              (location ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (description ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        let title = (summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return Self.workLocationTitles.contains(title)
    }

    private static let workLocationTitles: Set<String> = [
        "home", "office", "in office", "work from home", "working from home", "remote", "working remotely"
    ]
    /// Google ends the id of each repeat with that repeat's date.
    private static let repeatSuffixRegex = try! NSRegularExpression(pattern: #"_\d{8}(T\d{6}Z)?$"#)
    public var isRepeating: Bool {
        let range = NSRange(id.startIndex..., in: id)
        return Self.repeatSuffixRegex.firstMatch(in: id, range: range) != nil
    }
    /// The master series identifier for recurring Google or EventKit events, if this event belongs to a series.
    public var seriesEventID: String? {
        if let rec = recurringEventId?.trimmingCharacters(in: .whitespacesAndNewlines), !rec.isEmpty {
            return rec
        }
        let nsRange = NSRange(id.startIndex..., in: id)
        if let match = Self.repeatSuffixRegex.firstMatch(in: id, range: nsRange),
           let range = Range(match.range, in: id) {
            let base = String(id[..<range.lowerBound])
            return base.isEmpty ? nil : base
        }
        if let bar = id.firstIndex(of: "|") {
            let base = String(id[..<bar])
            return base.isEmpty ? nil : base
        }
        return nil
    }
    public var isInSeries: Bool { seriesEventID != nil }
    public var isReadOnly: Bool { readOnly == true }
    /// Someone else's event that you are a guest of.
    public var isInvite: Bool {
        guard myResponse != nil else { return false }
        guard let mine = attendees?.first(where: { $0.isSelf == true })?.email else { return true }
        return mine.caseInsensitiveCompare(organizer?.email ?? "") != .orderedSame
    }
    public var isDeclined: Bool { isInvite && myResponse == "declined" }
    /// All-day events are read as calendar days, whatever time zone offset they arrive with.
    public var startDate: Date? {
        guard allDay == true, let start, !start.hasSuffix("Z") else { return DateParser.parse(start) }
        return DateParser.parse(String(start.prefix(10)))
    }
    /// Exclusive end. All-day events without a later end last one day.
    public var endDate: Date? {
        guard let s = startDate else { return nil }
        var parsed: Date?
        if allDay == true, let end, !end.hasSuffix("Z") {
            parsed = DateParser.parse(String(end.prefix(10)))
            // An end partway through a day still includes that day.
            if end.count > 10 && !end.dropFirst(11).hasPrefix("00:00:00") {
                parsed = parsed.flatMap { Calendar.current.date(byAdding: .day, value: 1, to: $0) }
            }
        } else {
            parsed = DateParser.parse(end)
        }
        if let e = parsed, e > s { return e }
        return allDay == true ? Calendar.current.date(byAdding: .day, value: 1, to: s) : s.addingTimeInterval(3600)
    }
    /// The last day an all-day event covers, which is what an end date picker shows.
    public var lastDay: Date? {
        endDate.flatMap { Calendar.current.date(byAdding: .day, value: -1, to: $0) }
    }
    /// `start` and `end` for saving an all-day event, given the first and last day picked.
    /// The server takes the last day itself for Out of Office, and the day after otherwise.
    public static func allDayRange(from first: Date, through last: Date, ooo: Bool) -> (start: String, end: String) {
        let last = max(first, last)
        let end = ooo ? last : Calendar.current.date(byAdding: .day, value: 1, to: last)!
        return (DateParser.day.string(from: first), DateParser.day.string(from: end))
    }
    private var directMeetingURL: URL? {
        if let raw = conferenceUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           raw.lowercased().hasPrefix("http://") || raw.lowercased().hasPrefix("https://"),
           let url = URL(string: raw) {
            return url
        }
        return Event.meetingLink(in: "\(location ?? "") \(description ?? "")")
    }

    public var meetingURL: URL? {
        if let direct = directMeetingURL { return direct }
        return copies?.lazy.compactMap(\.directMeetingURL).first
    }

    public var meetingProvider: String? {
        meetingURL.flatMap(Event.meetingProvider(for:))
    }

    public var meetingJoinLabel: String {
        meetingProvider.map { "Join \($0)" } ?? "Join Meeting"
    }

    public var meetingShortJoinLabel: String {
        meetingProvider.map { "Join \($0)" } ?? "Join"
    }

    public static func meetingProvider(for url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        let path = url.path.lowercased()
        func matches(_ domain: String) -> Bool {
            host == domain || host.hasSuffix(".\(domain)")
        }
        if matches("zoom.us") || matches("zoom.com") || matches("zoomgov.com") { return "Zoom" }
        if host == "meet.google.com" { return "Meet" }
        if host == "teams.microsoft.com" || host == "teams.live.com" { return "Teams" }
        if matches("webex.com") { return "Webex" }
        if host == "facetime.apple.com" { return "FaceTime" }
        if host == "meet.jit.si" { return "Jitsi" }
        if matches("whereby.com") { return "Whereby" }
        if matches("gotomeeting.com") || host == "meet.goto.com" { return "GoTo" }
        if matches("ringcentral.com") { return "RingCentral" }
        if host == "chime.aws" { return "Chime" }
        if matches("bluejeans.com") { return "BlueJeans" }
        if host == "app.slack.com" && path.hasPrefix("/huddle") { return "Slack" }
        if matches("gather.town") { return "Gather" }
        if host == "around.co" { return "Around" }
        if host == "cal.com" && path.hasPrefix("/video") { return "Cal" }
        if host == "discord.gg" || host == "discord.com" { return "Discord" }
        return nil
    }

    private static let meetingLinkRegex = try! NSRegularExpression(
        pattern: #"https?://(?:meet\.google\.com|(?:[\w-]+\.)*zoom\.(?:us|com)|(?:[\w-]+\.)*zoomgov\.com|teams\.(?:microsoft|live)\.com|(?:[\w-]+\.)*webex\.com|meet\.jit\.si|(?:[\w-]+\.)*whereby\.com|(?:app\.)?gather\.town|around\.co|facetime\.apple\.com|(?:[\w-]+\.)*bluejeans\.com|(?:global\.)?gotomeeting\.com|meet\.goto\.com|chime\.aws|(?:[\w-]+\.)*ringcentral\.com|app\.slack\.com/huddle|cal\.com/video)/[^\s<>"')\]]+"#,
        options: .caseInsensitive
    )

    /// The first video call address in some text.
    public static func meetingLink(in text: String) -> URL? {
        guard text.range(of: "http", options: .caseInsensitive) != nil else { return nil }
        let normalized = text.contains("&amp;") ? text.replacingOccurrences(of: "&amp;", with: "&") : text
        let nsRange = NSRange(normalized.startIndex..., in: normalized)
        guard let match = meetingLinkRegex.firstMatch(in: normalized, range: nsRange),
              let range = Range(match.range, in: normalized) else { return nil }
        var raw = String(normalized[range])
        while let last = raw.last, ".,;:!?])".contains(last) {
            raw.removeLast()
        }
        return URL(string: raw)
    }
    public init(id: String, account: String? = nil, sourceTitle: String? = nil, calendarId: String? = nil, calendarName: String? = nil, color: String? = nil, summary: String? = nil, location: String? = nil, description: String? = nil, conferenceUrl: String? = nil, start: String? = nil, end: String? = nil, allDay: Bool? = nil, eventType: String? = nil, transparency: String? = nil, outOfOfficeProperties: OOOProperties? = nil, readOnly: Bool? = nil, myResponse: String? = nil, organizer: EventPerson? = nil, attendees: [EventPerson]? = nil, recurringEventId: String? = nil, isLumettoMirror: Bool? = nil, copies: [Event]? = nil, isHiddenPreview: Bool? = nil, externalID: String? = nil) {
        self.id = id
        self.account = account
        self.sourceTitle = sourceTitle
        self.calendarId = calendarId
        self.calendarName = calendarName
        self.color = color
        self.summary = summary
        self.location = location
        self.description = description
        self.conferenceUrl = conferenceUrl
        self.start = start
        self.end = end
        self.allDay = allDay
        self.eventType = eventType
        self.transparency = transparency
        self.outOfOfficeProperties = outOfOfficeProperties
        self.readOnly = readOnly
        self.myResponse = myResponse
        self.organizer = organizer
        self.attendees = attendees
        self.recurringEventId = recurringEventId
        self.isLumettoMirror = isLumettoMirror
        self.copies = copies
        self.isHiddenPreview = isHiddenPreview
        self.externalID = externalID
    }
}

// Hidden events are shared with the web app through the "hiddenEvents" preferences, keyed
// "account/calendar/eventId". iCloud calendar ids differ between devices, so those use the name.
extension Event {
    private func hiddenKey(_ id: String) -> String {
        let account = account ?? "personal"
        let calendar = account == "icloud" ? calendarName ?? calendarId ?? "iCloud" : calendarId ?? "primary"
        return "\(account)/\(calendar)/\(id)"
    }
    /// The date part of one repeat of an iCloud event, as "|1234567890".
    private var repeatStamp: Substring? {
        account == "icloud" ? id.firstIndex(of: "|").map { id[$0...] } : nil
    }
    /// What this one event may be hidden under. New choices are saved under the first.
    public var hiddenKeys: [String] {
        guard let externalID else { return [hiddenKey(id)] }
        let stamp = repeatStamp.map(String.init) ?? ""
        return [hiddenKey(externalID + stamp), hiddenKey(id)] + (stamp.isEmpty ? [] : [hiddenKey(externalID)])
    }
    public var seriesKey: String? {
        (recurringEventId ?? (repeatStamp == nil ? nil : externalID)).map { hiddenKey("series:" + $0) }
    }
    public func isHidden(in keys: Set<String>) -> Bool {
        !keys.isEmpty && (hiddenKeys.contains(where: keys.contains) || seriesKey.map(keys.contains) == true)
    }

    /// Stable calendar identifier key matching `Store.calendarKey`.
    public static func calendarKey(_ account: String?, _ calendarId: String?) -> String {
        "cal:\(account ?? "personal"):\(calendarId ?? "primary")"
    }

    /// True if this event (or at least one collapsed copy of it) belongs to a visible calendar
    /// whose notifications are enabled (not in `mutedCalendarKeys`).
    public func isAlertAllowed(
        mutedCalendarKeys: Set<String>,
        isCalendarVisible: (String?, String?) -> Bool = { _, _ in true }
    ) -> Bool {
        if let copies, !copies.isEmpty {
            return copies.contains { copy in
                isCalendarVisible(copy.account, copy.calendarId)
                    && !mutedCalendarKeys.contains(Self.calendarKey(copy.account, copy.calendarId))
            }
        }
        return isCalendarVisible(account, calendarId)
            && !mutedCalendarKeys.contains(Self.calendarKey(account, calendarId))
    }

    /// Spoken summary shared by macOS and iOS VoiceOver labels.
    public func accessibilitySummary(
        timeFormatter: (Date) -> String = { $0.formatted(date: .omitted, time: .shortened) }
    ) -> String {
        var parts = [(summary?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled event"]
        if allDay == true {
            parts.append("All day")
        } else if let s = startDate, let e = endDate {
            parts.append("\(timeFormatter(s)) to \(timeFormatter(e))")
        }
        if let cal = calendarName?.trimmingCharacters(in: .whitespacesAndNewlines), !cal.isEmpty {
            parts.append(cal)
        }
        if let place = location?.trimmingCharacters(in: .whitespacesAndNewlines), !place.isEmpty {
            parts.append(place)
        }
        if isOOO { parts.append("out of office") }
        if isDeclined { parts.append("declined") }
        if myResponse == "needsAction" { parts.append("not answered") }
        if myResponse == "tentative" { parts.append("maybe") }
        if isHiddenPreview == true { parts.append("hidden") }
        if meetingURL != nil { parts.append("video call") }
        if isReadOnly { parts.append("read only") }
        return parts.joined(separator: ", ")
    }
    /// What the list of hidden events calls it.
    public func hiddenLabel(series: Bool) -> String {
        let name = (summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let title = name.isEmpty ? "Event" : name
        let detail = series ? " (series)" : startDate.map { " · " + $0.formatted(.dateTime.month(.abbreviated).day()) } ?? ""
        return String((title + detail).prefix(140))
    }

    /// Shows a meeting that is on several calendars once. Events match on type, title and times,
    /// and two on the same calendar stay apart. The same rules as the web app.
    public static func collapsed(_ events: [Event]) -> [Event] {
        var groups: [[Event]] = []
        var found: [String: [Int]] = [:]
        let calendar = { (e: Event) in "\(e.account ?? "personal")/\(e.calendarId ?? "primary")" }
        for event in events {
            let title = (event.summary ?? "").lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard event.isLumettoMirror != true, !title.isEmpty, let start = event.startDate, let end = event.endDate else {
                groups.append([event])
                continue
            }
            let key = [event.isHiddenPreview == true ? "H" : "V", event.eventType ?? "default", event.allDay == true ? "A" : "T",
                       "\(Int((start.timeIntervalSince1970 / 60).rounded()))", "\(Int((end.timeIntervalSince1970 / 60).rounded()))",
                       title].joined(separator: "|")
            if let i = found[key]?.first(where: { i in !groups[i].contains { calendar($0) == calendar(event) } }) {
                groups[i].append(event)
            } else {
                found[key, default: []].append(groups.count)
                groups.append([event])
            }
        }
        // Which copy stands for the rest: one you can edit and haven't turned down comes first.
        let rank = { (e: Event) -> (Int, Int, Int, Int, Int, String, String) in
            (e.isReadOnly ? 1 : 0, e.myResponse == "declined" ? 1 : 0, e.myResponse == "needsAction" ? 0 : 1,
             ["work": 0, "personal": 1, "icloud": 2][e.account ?? "personal"] ?? 9,
             (e.calendarId ?? "primary") == "primary" ? 0 : 1, e.calendarName ?? "", e.id)
        }
        return groups.map { group in
            guard group.count > 1 else { return group[0] }
            let sorted = group.sorted {
                let a = rank($0), b = rank($1)
                if (a.0, a.1, a.2) != (b.0, b.1, b.2) { return (a.0, a.1, a.2) < (b.0, b.1, b.2) }
                return (a.3, a.4, a.5, a.6) < (b.3, b.4, b.5, b.6)
            }
            var first = sorted[0]
            first.copies = sorted
            return first
        }
    }
}

public struct RemindersData: Codable, Equatable, Sendable {
    public var lists: [ReminderList]?
    public var items: [Reminder]?
    public var error: String?
    public var code: String?
    public init(lists: [ReminderList]? = nil, items: [Reminder]? = nil, error: String? = nil, code: String? = nil) {
        self.lists = lists
        self.items = items
        self.error = error
        self.code = code
    }
}
public struct ReminderList: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var color: String?
    public init(id: String, title: String, color: String? = nil) {
        self.id = id
        self.title = title
        self.color = color
    }
}
public struct ReminderRecurrence: Codable, Hashable, Sendable {
    public enum Frequency: String, Codable, CaseIterable, Hashable, Sendable {
        case daily, weekly, monthly, yearly

        public var unit: String {
            switch self {
            case .daily: "day"
            case .weekly: "week"
            case .monthly: "month"
            case .yearly: "year"
            }
        }
        public var pluralUnit: String { unit + "s" }
        public var label: String {
            switch self {
            case .daily: "Daily"
            case .weekly: "Weekly"
            case .monthly: "Monthly"
            case .yearly: "Yearly"
            }
        }
    }

    public var frequency: Frequency
    public var interval: Int = 1
    /// Calendar weekday numbers (1 = Sun ... 7 = Sat), sorted unique when non-empty. Used for `.weekly`.
    public var weekdays: [Int] = []
    public var endDate: Date? = nil
    public var occurrenceCount: Int? = nil
    /// True when EventKit has a rule beyond simple frequency/interval/weekdays (e.g. "2nd Tuesday" or multiple rules).
    public var isComplex: Bool = false
    public var customSummary: String? = nil

    public enum Preset: String, CaseIterable, Identifiable, Sendable {
        case never, daily, weekdays, weekends, weekly, biweekly, monthly, quarterly, semiannually, yearly, custom
        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .never: "Never"
            case .daily: "Daily"
            case .weekdays: "Weekdays"
            case .weekends: "Weekends"
            case .weekly: "Weekly"
            case .biweekly: "Biweekly"
            case .monthly: "Monthly"
            case .quarterly: "Every 3 Months"
            case .semiannually: "Every 6 Months"
            case .yearly: "Yearly"
            case .custom: "Custom…"
            }
        }

        public static func of(_ rec: ReminderRecurrence?) -> Preset {
            guard let rec else { return .never }
            if rec.isComplex { return .custom }
            let days = Set(rec.weekdays)
            switch (rec.frequency, rec.interval, days.isEmpty) {
            case (.daily, 1, true): return .daily
            case (.weekly, 1, false) where days == [2, 3, 4, 5, 6]: return .weekdays
            case (.weekly, 1, false) where days == [1, 7]: return .weekends
            case (.weekly, 1, true): return .weekly
            case (.weekly, 2, true): return .biweekly
            case (.monthly, 1, true): return .monthly
            case (.monthly, 3, true): return .quarterly
            case (.monthly, 6, true): return .semiannually
            case (.yearly, 1, true): return .yearly
            default: return .custom
            }
        }

        public func make(preserving existing: ReminderRecurrence?) -> ReminderRecurrence? {
            let keepEnd = existing?.isComplex == true ? nil : existing?.endDate
            let keepCount = existing?.isComplex == true ? nil : existing?.occurrenceCount
            switch self {
            case .never:
                return nil
            case .daily:
                return ReminderRecurrence(frequency: .daily, interval: 1, endDate: keepEnd, occurrenceCount: keepCount)
            case .weekdays:
                return ReminderRecurrence(frequency: .weekly, interval: 1, weekdays: [2, 3, 4, 5, 6], endDate: keepEnd, occurrenceCount: keepCount)
            case .weekends:
                return ReminderRecurrence(frequency: .weekly, interval: 1, weekdays: [1, 7], endDate: keepEnd, occurrenceCount: keepCount)
            case .weekly:
                return ReminderRecurrence(frequency: .weekly, interval: 1, endDate: keepEnd, occurrenceCount: keepCount)
            case .biweekly:
                return ReminderRecurrence(frequency: .weekly, interval: 2, endDate: keepEnd, occurrenceCount: keepCount)
            case .monthly:
                return ReminderRecurrence(frequency: .monthly, interval: 1, endDate: keepEnd, occurrenceCount: keepCount)
            case .quarterly:
                return ReminderRecurrence(frequency: .monthly, interval: 3, endDate: keepEnd, occurrenceCount: keepCount)
            case .semiannually:
                return ReminderRecurrence(frequency: .monthly, interval: 6, endDate: keepEnd, occurrenceCount: keepCount)
            case .yearly:
                return ReminderRecurrence(frequency: .yearly, interval: 1, endDate: keepEnd, occurrenceCount: keepCount)
            case .custom:
                if var copy = existing {
                    copy.isComplex = false
                    copy.customSummary = nil
                    return copy
                }
                return ReminderRecurrence(frequency: .weekly, interval: 1)
            }
        }
    }

    public var shortLabel: String {
        if isComplex { return customSummary ?? frequency.label }
        switch Preset.of(self) {
        case .daily: return "Daily"
        case .weekdays: return "Weekdays"
        case .weekends: return "Weekends"
        case .weekly: return "Weekly"
        case .biweekly: return "Biweekly"
        case .monthly: return "Monthly"
        case .quarterly: return "Every 3 mo"
        case .semiannually: return "Every 6 mo"
        case .yearly: return "Yearly"
        case .never, .custom:
            let shortUnit: String = switch frequency {
            case .daily: interval == 1 ? "day" : "d"
            case .weekly: interval == 1 ? "wk" : "w"
            case .monthly: "mo"
            case .yearly: "yr"
            }
            return interval == 1 ? frequency.label : "Every \(interval) \(shortUnit)"
        }
    }

    public var summary: String {
        let base: String
        if isComplex {
            base = customSummary ?? (interval == 1 ? "\(frequency.label) (custom)" : "Every \(interval) \(frequency.pluralUnit) (custom)")
        } else {
            let days = Set(weekdays)
            if frequency == .weekly && !days.isEmpty && interval == 1 && days == [2, 3, 4, 5, 6] {
                base = "Weekdays"
            } else if frequency == .weekly && !days.isEmpty && interval == 1 && days == [1, 7] {
                base = "Weekends"
            } else if frequency == .weekly && !days.isEmpty {
                let symbols = Calendar.current.shortWeekdaySymbols
                let names = days.sorted().compactMap { d in (1...7).contains(d) ? symbols[d - 1] : nil }
                let head = interval == 1 ? "Weekly" : "Every \(interval) weeks"
                base = "\(head) on \(names.joined(separator: ", "))"
            } else if frequency == .weekly && interval == 2 {
                base = "Biweekly"
            } else if interval == 1 {
                base = frequency.label
            } else {
                base = "Every \(interval) \(frequency.pluralUnit)"
            }
        }
        if let endDate {
            return "\(base) · until \(endDate.formatted(date: .abbreviated, time: .omitted))"
        }
        if let occurrenceCount, occurrenceCount > 0 {
            return "\(base) · \(occurrenceCount) time\(occurrenceCount == 1 ? "" : "s")"
        }
        return base
    }

    public static func equivalent(_ a: ReminderRecurrence?, _ b: ReminderRecurrence?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (lhs?, rhs?):
            guard lhs.frequency == rhs.frequency,
                  lhs.interval == rhs.interval,
                  Set(lhs.weekdays) == Set(rhs.weekdays),
                  lhs.isComplex == rhs.isComplex,
                  lhs.customSummary == rhs.customSummary,
                  lhs.occurrenceCount == rhs.occurrenceCount else { return false }
            switch (lhs.endDate, rhs.endDate) {
            case (nil, nil): return true
            case let (d1?, d2?): return Calendar.current.isDate(d1, inSameDayAs: d2)
            default: return false
            }
        default: return false
        }
    }
    public init(frequency: Frequency, interval: Int = 1, weekdays: [Int] = [], endDate: Date? = nil, occurrenceCount: Int? = nil, isComplex: Bool = false, customSummary: String? = nil) {
        self.frequency = frequency
        self.interval = interval
        self.weekdays = weekdays
        self.endDate = endDate
        self.occurrenceCount = occurrenceCount
        self.isComplex = isComplex
        self.customSummary = customSummary
    }
}

public struct Reminder: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var listId: String?
    public var listTitle: String?
    public var title: String?
    public var notes: String?
    public var due: String?
    public var allDay: Bool?
    public var flagged: Bool?
    public var completed: Bool?
    public var recurrence: ReminderRecurrence? = nil
    public init(id: String, listId: String? = nil, listTitle: String? = nil, title: String? = nil, notes: String? = nil, due: String? = nil, allDay: Bool? = nil, flagged: Bool? = nil, completed: Bool? = nil, recurrence: ReminderRecurrence? = nil) {
        self.id = id
        self.listId = listId
        self.listTitle = listTitle
        self.title = title
        self.notes = notes
        self.due = due
        self.allDay = allDay
        self.flagged = flagged
        self.completed = completed
        self.recurrence = recurrence
    }
}

public struct TrelloData: Codable, Equatable, Sendable {
    public var boards: [Board]?
    public var cards: [Card]?
    public var error: String?
    public var code: String?
    public init(boards: [Board]? = nil, cards: [Card]? = nil, error: String? = nil, code: String? = nil) {
        self.boards = boards
        self.cards = cards
        self.error = error
        self.code = code
    }
}
public struct Board: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var lists: [BoardList]?
    public init(id: String, name: String, lists: [BoardList]? = nil) {
        self.id = id
        self.name = name
        self.lists = lists
    }
}
public struct BoardList: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}
public struct CheckItem: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String?
    public var complete: Bool?
    public init(id: String, name: String? = nil, complete: Bool? = nil) {
        self.id = id
        self.name = name
        self.complete = complete
    }
}
public struct Checklist: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String?
    public var items: [CheckItem]?
    public init(id: String, name: String? = nil, items: [CheckItem]? = nil) {
        self.id = id
        self.name = name
        self.items = items
    }
}
public struct Card: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String?
    public var desc: String?
    public var due: String?
    public var dueComplete: Bool?
    public var boardId: String?
    public var boardName: String?
    public var listId: String?
    public var listName: String?
    public var checklists: [Checklist]?
    public var checkDone: Int?
    public var checkTotal: Int?
    public var shortUrl: String?

    private static let doneListRegex = try! NSRegularExpression(pattern: #"\bdone\b"#, options: .caseInsensitive)
    public var inDoneList: Bool {
        guard let name = listName, !name.isEmpty else { return false }
        return Self.doneListRegex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }
    public var isDone: Bool { dueComplete == true || inDoneList }
    public init(id: String, name: String? = nil, desc: String? = nil, due: String? = nil, dueComplete: Bool? = nil, boardId: String? = nil, boardName: String? = nil, listId: String? = nil, listName: String? = nil, checklists: [Checklist]? = nil, checkDone: Int? = nil, checkTotal: Int? = nil, shortUrl: String? = nil) {
        self.id = id
        self.name = name
        self.desc = desc
        self.due = due
        self.dueComplete = dueComplete
        self.boardId = boardId
        self.boardName = boardName
        self.listId = listId
        self.listName = listName
        self.checklists = checklists
        self.checkDone = checkDone
        self.checkTotal = checkTotal
        self.shortUrl = shortUrl
    }
}

/// A reminder or a Trello card, as shown in the queue and on the calendar.
public enum TaskItem: Identifiable, Hashable, Sendable {
    case reminder(Reminder)
    case card(Card)

    public var id: String {
        switch self {
        case .reminder(let r): "reminder:" + r.id
        case .card(let c): "trello:" + c.id
        }
    }
    public var title: String {
        switch self {
        case .reminder(let r): r.title ?? "Untitled"
        case .card(let c): c.name ?? "Untitled"
        }
    }
    public var due: Date? {
        switch self {
        case .reminder(let r): DateParser.parse(r.due)
        case .card(let c): DateParser.parse(c.due)
        }
    }
    public var allDay: Bool {
        if case .reminder(let r) = self { return r.allDay == true }
        return false
    }
    /// Checked off (drives the checkbox).
    public var checked: Bool {
        switch self {
        case .reminder(let r): r.completed == true
        case .card(let c): c.dueComplete == true
        }
    }
    /// Hidden unless "Done" is on.
    public var done: Bool {
        if case .card(let c) = self { return c.isDone }
        return checked
    }
    public var context: String {
        switch self {
        case .reminder(let r): r.listTitle ?? "Reminders"
        case .card(let c): "\(c.boardName ?? "") · \(c.listName ?? "")"
        }
    }
}

public enum Bucket: String, CaseIterable, Sendable {
    case overdue = "Overdue", today = "Today", tomorrow = "Tomorrow", week = "Next 7 Days", later = "Later"

    public static func of(_ due: Date) -> Bucket {
        let cal = Calendar.current
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: .now), to: cal.startOfDay(for: due)).day ?? 0
        if days < 0 { return .overdue }
        if days == 0 { return .today }
        if days == 1 { return .tomorrow }
        return days < 7 ? .week : .later
    }
}

/// Rows for the all-day area, where something lasting several days is one bar.
public enum DayRows: Sendable {
    /// The row for each span of day columns: the highest one still free on all of its days, taking
    /// the spans in the order given.
    public static func place(_ spans: [ClosedRange<Int>]) -> [Int] {
        var taken: [[ClosedRange<Int>]] = []
        return spans.map { span in
            let row = taken.firstIndex { !$0.contains { $0.overlaps(span) } } ?? taken.count
            if row == taken.count { taken.append([]) }
            taken[row].append(span)
            return row
        }
    }

    /// The order to place all-day events in: longer runs first, earliest of them first, so single
    /// days fill the gaps around them.
    public static func order(_ events: [Event]) -> [Event] {
        let cal = Calendar.current
        let keyed = events.map { event -> (event: Event, start: Date, days: Int) in
            let s = event.startDate
            let f = event.endDate
            let days = if let s, let f { cal.dateComponents([.day], from: s, to: f).day ?? 0 } else { 0 }
            return (event, s ?? .distantPast, days)
        }
        return keyed.sorted {
            if ($0.days > 1) != ($1.days > 1) { return $0.days > 1 }
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.days != $1.days { return $0.days > $1.days }
            return $0.event.key < $1.event.key
        }.map(\.event)
    }
}

extension Event {
    /// Which of these consecutive days the event covers, as indexes into them.
    public func columns(in days: [Date]) -> ClosedRange<Int>? {
        guard let s = startDate, let e = endDate,
              let first = days.firstIndex(where: { Calendar.current.date(byAdding: .day, value: 1, to: $0)! > s }),
              let last = days.lastIndex(where: { $0 < e }), first <= last else { return nil }
        return first...last
    }
}

extension Event {
    /// Minutes to shift by when this event's block is dragged `dragged` minutes down `day`'s column
    /// of the hour grid. An event wholly inside that grid snaps to quarter hours and stays inside it.
    /// One that runs past it, say over midnight, only shows in part, so it just moves by the drag.
    public func dragShift(_ dragged: Double, on day: Date, hours: Range<Int>) -> Int? {
        let cal = Calendar.current
        let next = cal.date(byAdding: .day, value: 1, to: day)!
        func at(_ hour: Int) -> Date { hour < 24 ? cal.date(bySettingHour: hour, minute: 0, second: 0, of: day)! : next }
        guard let s = startDate, let e = endDate else { return nil }
        guard s >= at(hours.lowerBound), e <= at(hours.upperBound) else { return Int((dragged / 15).rounded()) * 15 }
        let from = cal.component(.hour, from: s) * 60 + cal.component(.minute, from: s)
        let length = max(15, Int(e.timeIntervalSince(s) / 60))
        let snapped = Int(((Double(from) + dragged) / 15).rounded()) * 15
        return max(hours.lowerBound * 60, min(hours.upperBound * 60 - length, snapped)) - from
    }
}

extension Array where Element == Event {
    /// The events on each of these consecutive days, worked out in one pass.
    public func byDay(_ days: [Date]) -> [Date: [Event]] {
        let ends = days.map { Calendar.current.date(byAdding: .day, value: 1, to: $0)! }
        var found: [Date: [Event]] = [:]
        for event in self {
            guard let s = event.startDate, let e = event.endDate, var i = ends.firstIndex(where: { $0 > s }) else { continue }
            while i < days.count && days[i] < e {
                found[days[i], default: []].append(event)
                i += 1
            }
        }
        return found
    }
}

public enum DateParser: Sendable {
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private static let isoFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static func local(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        // Follows a change of time zone while the app is running.
        f.timeZone = .autoupdatingCurrent
        f.dateFormat = format
        return f
    }
    public static let day = local("yyyy-MM-dd")
    private static let fallbacks = [local("yyyy-MM-dd'T'HH:mm:ss"), local("yyyy-MM-dd'T'HH:mm"), day]

    // Views ask for the same dates thousands of times per redraw, so each string is read once.
    // Parsing happens off the main thread too (widgets, iCloud), hence the lock.
    nonisolated(unsafe) private static var cache: [String: Date?] = [:]
    private static let lock = NSLock()
    /// Dates without an offset were read in the old time zone, so they are read again.
    nonisolated(unsafe) private static let zoneChanges = NotificationCenter.default.addObserver(
        forName: .NSSystemTimeZoneDidChange, object: nil, queue: nil
    ) { _ in lock.withLock { cache = [:] } }

    public static func parse(_ string: String?) -> Date? {
        guard let string, !string.isEmpty else { return nil }
        _ = zoneChanges
        return lock.withLock {
            if let hit = cache[string] { return hit }
            let date = read(string)
            // Far more than one load holds, so this only trims a very long session.
            if cache.count >= 8192 { cache = [:] }
            cache[string] = date
            return date
        }
    }

    private static let fractionRegex = try! NSRegularExpression(pattern: #"\.\d+"#)

    private static func read(_ string: String) -> Date? {
        if string.count == 10, let d = day.date(from: string) { return d }
        if let d = iso.date(from: string) ?? isoFraction.date(from: string) { return d }
        // The server writes microseconds, so try again without the fraction.
        if string.contains(".") {
            let nsRange = NSRange(string.startIndex..., in: string)
            let stripped = fractionRegex.stringByReplacingMatches(in: string, range: nsRange, withTemplate: "")
            if let d = iso.date(from: stripped) { return d }
        }
        return fallbacks.lazy.compactMap { $0.date(from: string) }.first
    }
}
