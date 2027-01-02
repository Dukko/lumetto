import Foundation

// MARK: - SubscribedCalendar model

public struct SubscribedCalendar: Codable, Identifiable, Hashable, Sendable {
    public static let accountSlug = "subscribed"
    public static let sourceTitle = "Subscribed"

    public var id: String
    public var name: String
    public var url: String
    public var color: String
    public var lastSyncedAt: Date?
    public var lastError: String?

    public init(
        id: String = UUID().uuidString.lowercased(),
        name: String,
        url: String,
        color: String,
        lastSyncedAt: Date? = nil,
        lastError: String? = nil
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.color = color
        self.lastSyncedAt = lastSyncedAt
        self.lastError = lastError
    }

    public func toCalendarInfo() -> CalendarInfo {
        CalendarInfo(
            id: id,
            account: Self.accountSlug,
            name: name,
            sourceTitle: Self.sourceTitle,
            color: color,
            writable: false,
            readOnly: true,
            isSubscribed: true,
            isImmutable: false,
            subscriptionURL: url,
            lastError: lastError,
            lastSyncedAt: lastSyncedAt
        )
    }
}

public struct ParsedICalFeed: Sendable {
    public var calendarName: String?
    public var timeZoneId: String?
    public var events: [Event]

    public init(calendarName: String?, timeZoneId: String?, events: [Event]) {
        self.calendarName = calendarName
        self.timeZoneId = timeZoneId
        self.events = events
    }
}

public struct ICSImportEvent: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var start: Date
    /// For `allDay == true`, this is the exclusive RFC 5545 end date.
    public var end: Date
    public var allDay: Bool
    public var location: String
    public var notes: String
    public var isRecurring: Bool

    /// Inclusive last day for all-day events so editors like `EventDraft` avoid off-by-one dates.
    public var inclusiveEndDay: Date {
        let cal = Calendar.current
        let startDay = cal.startOfDay(for: start)
        guard allDay else { return end }
        let prevDay = cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: end)) ?? startDay
        return max(startDay, prevDay)
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        title: String,
        start: Date,
        end: Date,
        allDay: Bool = false,
        location: String = "",
        notes: String = "",
        isRecurring: Bool = false
    ) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.allDay = allDay
        self.location = location
        self.notes = notes
        self.isRecurring = isRecurring
    }
}

public struct ICSImportResult: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var fileName: String
    public var calendarName: String?
    public var events: [ICSImportEvent]

    public init(
        id: UUID = UUID(),
        fileName: String,
        calendarName: String? = nil,
        events: [ICSImportEvent]
    ) {
        self.id = id
        self.fileName = fileName
        self.calendarName = calendarName
        self.events = events
    }
}

public enum ICSImportError: LocalizedError, Sendable {
    case unreadableFile(String)
    case noEvents(String)
    case unsupportedFile

    public var errorDescription: String? {
        switch self {
        case .unreadableFile(let name): "Couldn’t read “\(name)”."
        case .noEvents(let name): "No importable events were found in “\(name)”."
        case .unsupportedFile: "Only .ics calendar files can be imported."
        }
    }
}

// MARK: - RFC 5545 Parser

public enum ICalParser {
    private struct DateValue {
        var date: Date
        var allDay: Bool
        var timeZone: TimeZone
    }

    private struct ByDayRule {
        var ordinal: Int? // nil = every matching weekday; e.g. 2 = 2nd, -1 = last
        var weekday: Int  // Calendar weekday: 1 = Sun ... 7 = Sat
    }

    private struct RecurrenceRule {
        var freq: String
        var interval: Int = 1
        var count: Int?
        var until: Date?
        var byDay: [ByDayRule] = []
        var byMonth: [Int] = []
        var byMonthDay: [Int] = []
        var weekStart: Int = 2 // MO = 2
    }

    private struct RawEvent {
        var uid: String = ""
        var summary: String?
        var description: String?
        var location: String?
        var url: String?
        var conferenceUrl: String?
        var status: String?
        var transparency: String?
        var dtStart: DateValue?
        var dtEnd: DateValue?
        var durationSeconds: TimeInterval?
        var durationDays: Int?
        var rrule: RecurrenceRule?
        var exdates: [DateValue] = []
        var recurrenceId: DateValue?
    }

    public static func extractMetadata(_ icsText: String) -> (name: String?, timeZoneId: String?, veventCount: Int) {
        let lines = unfoldedLines(from: icsText)
        var calName: String?
        var altName: String?
        var tzId: String?
        var count = 0
        var stack: [String] = []

        for line in lines {
            guard let (propName, params, value) = parseProperty(line) else { continue }
            if propName == "BEGIN" {
                let comp = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                stack.append(comp)
                if comp == "VEVENT" { count += 1 }
                continue
            }
            if propName == "END" {
                if !stack.isEmpty { stack.removeLast() }
                continue
            }
            if stack.last == "VCALENDAR" {
                let unescaped = unescape(value).trimmingCharacters(in: .whitespacesAndNewlines)
                if propName == "X-WR-CALNAME", !unescaped.isEmpty {
                    calName = unescaped
                } else if propName == "NAME", !unescaped.isEmpty {
                    altName = unescaped
                } else if propName == "X-WR-TIMEZONE", !unescaped.isEmpty {
                    tzId = unescaped
                }
            }
            _ = params
        }

        return (calName ?? altName, tzId, count)
    }

    public static func parse(
        _ icsText: String,
        subscription: SubscribedCalendar,
        windowStart: Date,
        windowEnd: Date,
        defaultTimeZone: TimeZone = .current
    ) -> ParsedICalFeed {
        let lines = unfoldedLines(from: icsText)
        var calName: String?
        var altName: String?
        var feedTZId: String?
        var feedTZ: TimeZone?
        var rawEvents: [RawEvent] = []
        var current: RawEvent?
        var stack: [String] = []

        for line in lines {
            guard let (propName, params, value) = parseProperty(line) else { continue }
            if propName == "BEGIN" {
                let comp = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                stack.append(comp)
                if comp == "VEVENT" {
                    current = RawEvent()
                }
                continue
            }
            if propName == "END" {
                let ended = stack.popLast()
                if ended == "VEVENT", let ev = current {
                    rawEvents.append(ev)
                    current = nil
                }
                continue
            }

            let active = stack.last
            if active == "VCALENDAR" {
                let unescaped = unescape(value).trimmingCharacters(in: .whitespacesAndNewlines)
                switch propName {
                case "X-WR-CALNAME":
                    if !unescaped.isEmpty { calName = unescaped }
                case "NAME":
                    if !unescaped.isEmpty { altName = unescaped }
                case "X-WR-TIMEZONE":
                    if !unescaped.isEmpty {
                        feedTZId = unescaped
                        feedTZ = resolveTimeZone(unescaped)
                    }
                default:
                    break
                }
                continue
            }

            // Strictly ignore properties inside VALARM or any nested sub-component of VEVENT.
            guard active == "VEVENT", current != nil else { continue }
            let fallbackTZ = feedTZ ?? defaultTimeZone

            switch propName {
            case "UID":
                current?.uid = unescape(value).trimmingCharacters(in: .whitespacesAndNewlines)
            case "SUMMARY":
                current?.summary = unescape(value)
            case "DESCRIPTION":
                current?.description = unescape(value)
            case "LOCATION":
                current?.location = unescape(value)
            case "URL":
                current?.url = value.trimmingCharacters(in: .whitespacesAndNewlines)
            case "X-GOOGLE-CONFERENCE":
                current?.conferenceUrl = value.trimmingCharacters(in: .whitespacesAndNewlines)
            case "STATUS":
                current?.status = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            case "TRANSP":
                current?.transparency = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            case "DTSTART":
                current?.dtStart = parseDateValue(value, params: params, fallbackTZ: fallbackTZ)
            case "DTEND":
                current?.dtEnd = parseDateValue(value, params: params, fallbackTZ: fallbackTZ)
            case "DURATION":
                if let parsed = parseDuration(value) {
                    current?.durationDays = parsed.days
                    current?.durationSeconds = parsed.seconds
                }
            case "RRULE":
                current?.rrule = parseRRule(value, fallbackTZ: fallbackTZ)
            case "EXDATE":
                for token in value.split(separator: ",") {
                    if let dv = parseDateValue(String(token), params: params, fallbackTZ: fallbackTZ) {
                        current?.exdates.append(dv)
                    }
                }
            case "RECURRENCE-ID":
                current?.recurrenceId = parseDateValue(value, params: params, fallbackTZ: fallbackTZ)
            default:
                break
            }
        }

        // Collect recurrence overrides (including cancelled overrides so master series skips them).
        var overriddenKeys = Set<String>()
        for ev in rawEvents {
            guard !ev.uid.isEmpty, let recId = ev.recurrenceId else { continue }
            overriddenKeys.insert(occurrenceKey(uid: ev.uid, dateValue: recId))
        }

        var emitted: [Event] = []
        for (index, ev) in rawEvents.enumerated() {
            guard let dtStart = ev.dtStart else { continue }
            let uid = ev.uid.isEmpty ? "\(subscription.id)-\(index)" : ev.uid
            let isCancelled = ev.status == "CANCELLED"
            if isCancelled { continue }

            let isRecurring = ev.rrule != nil
            let tz = dtStart.timeZone
            let endDate = computeEndDate(start: dtStart, dtEnd: ev.dtEnd, durationDays: ev.durationDays, durationSeconds: ev.durationSeconds, calendar: gregorian(tz))
            let duration = endDate.timeIntervalSince(dtStart.date)
            let daySpan: Int = {
                if dtStart.allDay {
                    let cal = gregorian(tz)
                    let comps = cal.dateComponents([.day], from: cal.startOfDay(for: dtStart.date), to: cal.startOfDay(for: endDate))
                    return max(1, comps.day ?? 1)
                }
                return 0
            }()

            if let rule = ev.rrule {
                let exdateKeys = Set(ev.exdates.map { occurrenceKey(uid: uid, dateValue: $0) })
                let occurrences = expandRRule(
                    rule,
                    start: dtStart,
                    duration: duration,
                    daySpan: daySpan,
                    windowStart: windowStart,
                    windowEnd: windowEnd
                )
                var emittedCount = 0
                for occStart in occurrences {
                    guard emittedCount < 500 else { break }
                    let occDV = DateValue(date: occStart, allDay: dtStart.allDay, timeZone: tz)
                    let occKey = occurrenceKey(uid: uid, dateValue: occDV)
                    if exdateKeys.contains(occKey) || overriddenKeys.contains(occKey) { continue }
                    let occEnd: Date
                    if dtStart.allDay {
                        occEnd = gregorian(tz).date(byAdding: .day, value: daySpan, to: gregorian(tz).startOfDay(for: occStart)) ?? occStart.addingTimeInterval(86400)
                    } else {
                        occEnd = occStart.addingTimeInterval(duration)
                    }
                    guard occEnd > windowStart && occStart < windowEnd else { continue }
                    emitted.append(buildEvent(
                        from: ev,
                        uid: uid,
                        eventId: "\(uid)|\(Int(occStart.timeIntervalSince1970))",
                        start: occStart,
                        end: occEnd,
                        allDay: dtStart.allDay,
                        timeZone: tz,
                        subscription: subscription,
                        isRecurringInstance: true
                    ))
                    emittedCount += 1
                }
            } else {
                guard endDate > windowStart && dtStart.date < windowEnd else { continue }
                let eventId: String
                if let recId = ev.recurrenceId {
                    eventId = "\(uid)|\(Int(recId.date.timeIntervalSince1970))"
                } else {
                    eventId = uid
                }
                emitted.append(buildEvent(
                    from: ev,
                    uid: uid,
                    eventId: eventId,
                    start: dtStart.date,
                    end: endDate,
                    allDay: dtStart.allDay,
                    timeZone: tz,
                    subscription: subscription,
                    isRecurringInstance: isRecurring || ev.recurrenceId != nil
                ))
            }
        }

        emitted.sort { ($0.start ?? "") < ($1.start ?? "") }
        return ParsedICalFeed(calendarName: calName ?? altName, timeZoneId: feedTZId, events: emitted)
    }

    // MARK: - Event construction

    private static func buildEvent(
        from raw: RawEvent,
        uid: String,
        eventId: String,
        start: Date,
        end: Date,
        allDay: Bool,
        timeZone: TimeZone,
        subscription: SubscribedCalendar,
        isRecurringInstance: Bool
    ) -> Event {
        let startStr: String
        let endStr: String
        if allDay {
            startStr = dayString(start, timeZone: timeZone)
            endStr = dayString(end, timeZone: timeZone)
        } else {
            startStr = start.ISO8601Format()
            endStr = end.ISO8601Format()
        }

        var notes = raw.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let url = raw.url?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
            if notes.isEmpty {
                notes = url
            } else if !notes.localizedCaseInsensitiveContains(url) {
                notes += "\n\n\(url)"
            }
        }

        let cleanLoc = raw.location?.trimmingCharacters(in: .whitespacesAndNewlines)
        let transp = raw.transparency == "TRANSPARENT" ? "transparent" : "opaque"
        let cleanConf = raw.conferenceUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
        let conferenceUrl = (cleanConf?.isEmpty == false ? cleanConf : nil)
            ?? raw.url.flatMap { Event.meetingLink(in: $0)?.absoluteString }

        return Event(
            id: eventId,
            account: SubscribedCalendar.accountSlug,
            sourceTitle: SubscribedCalendar.sourceTitle,
            calendarId: subscription.id,
            calendarName: subscription.name,
            summary: raw.summary?.isEmpty == false ? raw.summary : "Untitled",
            location: cleanLoc?.isEmpty == true ? nil : cleanLoc,
            description: notes.isEmpty ? nil : notes,
            conferenceUrl: conferenceUrl,
            start: startStr,
            end: endStr,
            allDay: allDay,
            transparency: transp,
            readOnly: true,
            recurringEventId: isRecurringInstance ? uid : nil,
            externalID: uid
        )
    }

    // MARK: - Line unfolding & property parsing

    private static func unfoldedLines(from text: String) -> [String] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var result: [String] = []
        for line in normalized.components(separatedBy: "\n") {
            if let first = line.first, (first == " " || first == "\t"), !result.isEmpty {
                result[result.count - 1].append(contentsOf: line.dropFirst())
            } else if !line.isEmpty {
                result.append(line)
            }
        }
        return result
    }

    private static func parseProperty(_ line: String) -> (name: String, params: [String: String], value: String)? {
        var inQuotes = false
        var colonIndex: String.Index?
        for idx in line.indices {
            let ch = line[idx]
            if ch == "\"" {
                inQuotes.toggle()
            } else if ch == ":", !inQuotes {
                colonIndex = idx
                break
            }
        }
        guard let colon = colonIndex else { return nil }
        let left = String(line[..<colon])
        let value = String(line[line.index(after: colon)...])

        let parts = splitOutsideQuotes(left, separator: ";")
        guard let rawName = parts.first, !rawName.isEmpty else { return nil }
        var params: [String: String] = [:]
        for rawParam in parts.dropFirst() {
            guard let eq = rawParam.firstIndex(of: "=") else { continue }
            let key = rawParam[..<eq].trimmingCharacters(in: .whitespaces).uppercased()
            var val = String(rawParam[rawParam.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if val.hasPrefix("\""), val.hasSuffix("\""), val.count >= 2 {
                val = String(val.dropFirst().dropLast())
            }
            params[key] = val
        }
        return (rawName.trimmingCharacters(in: .whitespaces).uppercased(), params, value)
    }

    private static func splitOutsideQuotes(_ s: String, separator: Character) -> [String] {
        var parts: [String] = []
        var current = ""
        var inQuotes = false
        for ch in s {
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
            } else if ch == separator, !inQuotes {
                parts.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        parts.append(current)
        return parts
    }

    private static func unescape(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        var escaping = false
        for ch in raw {
            if escaping {
                switch ch {
                case "n", "N": out.append("\n")
                case ",", ";", "\\": out.append(ch)
                default:
                    out.append("\\")
                    out.append(ch)
                }
                escaping = false
            } else if ch == "\\" {
                escaping = true
            } else {
                out.append(ch)
            }
        }
        if escaping { out.append("\\") }
        return out
    }

    // MARK: - Date & timezone parsing

    private static func gregorian(_ timeZone: TimeZone) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal
    }

    private static func dayString(_ date: Date, timeZone: TimeZone) -> String {
        let c = gregorian(timeZone).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func occurrenceKey(uid: String, dateValue: DateValue) -> String {
        if dateValue.allDay {
            return "\(uid)|D|\(dayString(dateValue.date, timeZone: dateValue.timeZone))"
        }
        return "\(uid)|T|\(Int(dateValue.date.timeIntervalSince1970))"
    }

    private static func parseDateValue(_ raw: String, params: [String: String], fallbackTZ: TimeZone) -> DateValue? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let isDateOnly = params["VALUE"]?.uppercased() == "DATE" || (trimmed.count == 8 && trimmed.allSatisfy(\.isNumber))
        let tz: TimeZone = {
            if trimmed.hasSuffix("Z") || trimmed.hasSuffix("z") {
                return TimeZone(secondsFromGMT: 0)!
            }
            if let tzid = params["TZID"], let resolved = resolveTimeZone(tzid) {
                return resolved
            }
            return fallbackTZ
        }()

        let cal = gregorian(tz)
        if isDateOnly {
            guard trimmed.count >= 8,
                  let y = Int(trimmed.prefix(4)),
                  let m = Int(trimmed.dropFirst(4).prefix(2)),
                  let d = Int(trimmed.dropFirst(6).prefix(2)),
                  let date = cal.date(from: DateComponents(year: y, month: m, day: d)) else {
                return nil
            }
            return DateValue(date: date, allDay: true, timeZone: tz)
        }

        // Timed format: YYYYMMDDTHHMMSS[Z] or YYYYMMDDTHHMM[Z]
        let clean = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "Zz"))
        guard let tIdx = clean.firstIndex(of: "T") ?? clean.firstIndex(of: "t") else { return nil }
        let datePart = String(clean[..<tIdx])
        let timePart = String(clean[clean.index(after: tIdx)...])
        guard datePart.count == 8, timePart.count >= 4,
              let y = Int(datePart.prefix(4)),
              let m = Int(datePart.dropFirst(4).prefix(2)),
              let d = Int(datePart.dropFirst(6).prefix(2)),
              let hh = Int(timePart.prefix(2)),
              let mm = Int(timePart.dropFirst(2).prefix(2)) else {
            return nil
        }
        let ss = timePart.count >= 6 ? (Int(timePart.dropFirst(4).prefix(2)) ?? 0) : 0
        guard let date = cal.date(from: DateComponents(year: y, month: m, day: d, hour: hh, minute: mm, second: ss)) else {
            return nil
        }
        return DateValue(date: date, allDay: false, timeZone: tz)
    }

    private static func parseDuration(_ raw: String) -> (days: Int, seconds: TimeInterval)? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        var sign = 1
        if s.hasPrefix("-") { sign = -1; s.removeFirst() }
        else if s.hasPrefix("+") { s.removeFirst() }
        guard s.hasPrefix("P") else { return nil }
        s.removeFirst()

        var days = 0
        var seconds: TimeInterval = 0
        var inTime = false
        var num = ""
        for ch in s {
            if ch == "T" {
                inTime = true
                num = ""
            } else if ch.isNumber {
                num.append(ch)
            } else if let val = Int(num) {
                switch ch {
                case "W": days += val * 7
                case "D": days += val
                case "H": if inTime { seconds += Double(val * 3600) }
                case "M": if inTime { seconds += Double(val * 60) }
                case "S": if inTime { seconds += Double(val) }
                default: break
                }
                num = ""
            }
        }
        if days == 0 && seconds == 0 { return nil }
        return (sign * days, Double(sign) * seconds)
    }

    private static func computeEndDate(
        start: DateValue,
        dtEnd: DateValue?,
        durationDays: Int?,
        durationSeconds: TimeInterval?,
        calendar: Calendar
    ) -> Date {
        if let dtEnd {
            if start.allDay {
                let sDay = calendar.startOfDay(for: start.date)
                let eDay = calendar.startOfDay(for: dtEnd.date)
                return eDay > sDay ? eDay : (calendar.date(byAdding: .day, value: 1, to: sDay) ?? sDay.addingTimeInterval(86400))
            }
            return dtEnd.date > start.date ? dtEnd.date : start.date.addingTimeInterval(3600)
        }
        if durationDays != nil || durationSeconds != nil {
            let d = durationDays ?? 0
            let sec = durationSeconds ?? 0
            if start.allDay {
                let sDay = calendar.startOfDay(for: start.date)
                let addedDays = max(1, d + Int((sec / 86400).rounded(.up)))
                return calendar.date(byAdding: .day, value: addedDays, to: sDay) ?? sDay.addingTimeInterval(86400)
            }
            let base = calendar.date(byAdding: .day, value: d, to: start.date) ?? start.date
            let result = base.addingTimeInterval(sec)
            return result > start.date ? result : start.date.addingTimeInterval(3600)
        }
        if start.allDay {
            let sDay = calendar.startOfDay(for: start.date)
            return calendar.date(byAdding: .day, value: 1, to: sDay) ?? sDay.addingTimeInterval(86400)
        }
        return start.date.addingTimeInterval(3600)
    }

    private static func resolveTimeZone(_ identifier: String) -> TimeZone? {
        let trimmed = identifier.trimmingCharacters(in: CharacterSet(charactersIn: " \""))
        if let tz = TimeZone(identifier: trimmed) { return tz }
        if let mapped = windowsTimeZones[trimmed] ?? windowsTimeZones[trimmed.lowercased()],
           let tz = TimeZone(identifier: mapped) {
            return tz
        }
        // Some feeds prefix TZID with a path like "/freeassociation.sourceforge.net/Tzfile/America/Chicago"
        let parts = trimmed.split(separator: "/")
        if parts.count >= 2 {
            let tail = parts.suffix(2).joined(separator: "/")
            if let tz = TimeZone(identifier: tail) { return tz }
        }
        return nil
    }

    private static let windowsTimeZones: [String: String] = [
        "UTC": "UTC",
        "GMT": "GMT",
        "GMT Standard Time": "Europe/London",
        "Greenwich Standard Time": "Atlantic/Reykjavik",
        "Eastern Standard Time": "America/New_York",
        "US Eastern Standard Time": "America/Indiana/Indianapolis",
        "Central Standard Time": "America/Chicago",
        "Mountain Standard Time": "America/Denver",
        "US Mountain Standard Time": "America/Phoenix",
        "Pacific Standard Time": "America/Los_Angeles",
        "Alaskan Standard Time": "America/Anchorage",
        "Hawaiian Standard Time": "Pacific/Honolulu",
        "Atlantic Standard Time": "America/Halifax",
        "W. Europe Standard Time": "Europe/Berlin",
        "Central Europe Standard Time": "Europe/Budapest",
        "Central European Standard Time": "Europe/Warsaw",
        "Romance Standard Time": "Europe/Paris",
        "E. Europe Standard Time": "Europe/Chisinau",
        "Tokyo Standard Time": "Asia/Tokyo",
        "China Standard Time": "Asia/Shanghai",
        "India Standard Time": "Asia/Kolkata",
        "AUS Eastern Standard Time": "Australia/Sydney",
        "utc": "UTC",
        "gmt": "GMT",
    ]

    // MARK: - RRULE parsing & expansion

    private static func parseRRule(_ raw: String, fallbackTZ: TimeZone) -> RecurrenceRule? {
        var freq: String?
        var interval = 1
        var count: Int?
        var until: Date?
        var byDay: [ByDayRule] = []
        var byMonth: [Int] = []
        var byMonthDay: [Int] = []
        var weekStart = 2

        for part in raw.split(separator: ";") {
            guard let eq = part.firstIndex(of: "=") else { continue }
            let key = part[..<eq].trimmingCharacters(in: .whitespaces).uppercased()
            let val = String(part[part.index(after: eq)...]).trimmingCharacters(in: .whitespaces).uppercased()
            switch key {
            case "FREQ": freq = val
            case "INTERVAL": interval = max(1, Int(val) ?? 1)
            case "COUNT": count = max(0, Int(val) ?? 0)
            case "UNTIL":
                if let dv = parseDateValue(val, params: [:], fallbackTZ: fallbackTZ) {
                    if dv.allDay {
                        until = gregorian(dv.timeZone).date(byAdding: .day, value: 1, to: dv.date)?.addingTimeInterval(-1) ?? dv.date
                    } else {
                        until = dv.date
                    }
                }
            case "BYDAY":
                byDay = val.split(separator: ",").compactMap { parseByDay(String($0)) }
            case "BYMONTH":
                byMonth = val.split(separator: ",").compactMap { Int($0) }.filter { (1...12).contains($0) }
            case "BYMONTHDAY":
                byMonthDay = val.split(separator: ",").compactMap { Int($0) }.filter { $0 != 0 && (-31...31).contains($0) }
            case "WKST":
                weekStart = weekdayNumber(val) ?? 2
            default:
                break
            }
        }
        guard let freq, ["DAILY", "WEEKLY", "MONTHLY", "YEARLY"].contains(freq) else { return nil }
        return RecurrenceRule(
            freq: freq,
            interval: interval,
            count: count,
            until: until,
            byDay: byDay,
            byMonth: byMonth,
            byMonthDay: byMonthDay,
            weekStart: weekStart
        )
    }

    private static func parseByDay(_ token: String) -> ByDayRule? {
        let trimmed = token.trimmingCharacters(in: .whitespaces).uppercased()
        guard trimmed.count >= 2 else { return nil }
        let suffix = String(trimmed.suffix(2))
        guard let weekday = weekdayNumber(suffix) else { return nil }
        let prefix = String(trimmed.dropLast(2))
        let ordinal: Int? = prefix.isEmpty ? nil : Int(prefix)
        return ByDayRule(ordinal: ordinal, weekday: weekday)
    }

    private static func weekdayNumber(_ code: String) -> Int? {
        switch code {
        case "SU": 1
        case "MO": 2
        case "TU": 3
        case "WE": 4
        case "TH": 5
        case "FR": 6
        case "SA": 7
        default: nil
        }
    }

    private static func expandRRule(
        _ rule: RecurrenceRule,
        start: DateValue,
        duration: TimeInterval,
        daySpan: Int,
        windowStart: Date,
        windowEnd: Date
    ) -> [Date] {
        var cal = gregorian(start.timeZone)
        cal.firstWeekday = rule.weekStart
        let timeComps = cal.dateComponents([.hour, .minute, .second], from: start.date)
        let startDay = cal.startOfDay(for: start.date)
        let maxIterations = 5000

        func atEventTime(on day: Date) -> Date? {
            if start.allDay { return cal.startOfDay(for: day) }
            let d = cal.dateComponents([.year, .month, .day], from: day)
            return cal.date(from: DateComponents(
                year: d.year, month: d.month, day: d.day,
                hour: timeComps.hour, minute: timeComps.minute, second: timeComps.second
            ))
        }

        func endOf(_ occStart: Date) -> Date {
            if start.allDay {
                return cal.date(byAdding: .day, value: daySpan, to: cal.startOfDay(for: occStart)) ?? occStart.addingTimeInterval(86400)
            }
            return occStart.addingTimeInterval(duration)
        }

        var results: [Date] = []
        var generatedCount = 0
        let hardLimit = min(windowEnd, rule.until ?? windowEnd)

        func processCandidate(_ candidate: Date) -> Bool {
            if candidate < start.date { return true }
            if let until = rule.until, candidate > until { return false }
            if candidate >= windowEnd { return false }
            if let count = rule.count, generatedCount >= count { return false }
            generatedCount += 1
            if endOf(candidate) > windowStart && candidate < windowEnd {
                results.append(candidate)
            }
            if let count = rule.count, generatedCount >= count { return false }
            return true
        }

        switch rule.freq {
        case "DAILY":
            var day = startDay
            if rule.count == nil && startDay < windowStart {
                // Fast-forward to near windowStart preserving interval phase.
                let daysDiff = max(0, cal.dateComponents([.day], from: startDay, to: cal.startOfDay(for: windowStart)).day ?? 0)
                let skip = max(0, (daysDiff / rule.interval) - 2) * rule.interval
                if skip > 0, let jumped = cal.date(byAdding: .day, value: skip, to: startDay) {
                    day = jumped
                }
            }
            for _ in 0..<maxIterations {
                if let candidate = atEventTime(on: day) {
                    if !rule.byMonth.isEmpty && !rule.byMonth.contains(cal.component(.month, from: day)) {
                        // skip
                    } else if !rule.byDay.isEmpty && !rule.byDay.contains(where: { $0.weekday == cal.component(.weekday, from: day) }) {
                        // skip
                    } else if !processCandidate(candidate) {
                        break
                    }
                }
                guard let next = cal.date(byAdding: .day, value: rule.interval, to: day), next <= hardLimit.addingTimeInterval(86400) else { break }
                day = next
            }

        case "WEEKLY":
            let targetDays = rule.byDay.isEmpty ? [cal.component(.weekday, from: startDay)] : rule.byDay.map(\.weekday)
            let startWeekStart = startOfWeek(startDay, firstWeekday: rule.weekStart, calendar: cal)
            var weekStart = startWeekStart
            if rule.count == nil && weekStart < windowStart {
                let daysDiff = max(0, cal.dateComponents([.day], from: startWeekStart, to: cal.startOfDay(for: windowStart)).day ?? 0)
                let weeksDiff = daysDiff / 7
                let skip = max(0, (weeksDiff / rule.interval) - 2) * rule.interval
                if skip > 0, let jumped = cal.date(byAdding: .weekOfYear, value: skip, to: startWeekStart) {
                    weekStart = jumped
                }
            }
            var keepGoing = true
            for _ in 0..<maxIterations where keepGoing {
                if weekStart >= windowEnd { break }
                if let until = rule.until, weekStart > until { break }
                var candidates: [Date] = []
                for offset in 0..<7 {
                    guard let d = cal.date(byAdding: .day, value: offset, to: weekStart) else { continue }
                    if targetDays.contains(cal.component(.weekday, from: d)),
                       let c = atEventTime(on: d) {
                        candidates.append(c)
                    }
                }
                for candidate in candidates.sorted() {
                    if !processCandidate(candidate) {
                        keepGoing = false
                        break
                    }
                }
                guard let next = cal.date(byAdding: .weekOfYear, value: rule.interval, to: weekStart) else { break }
                weekStart = next
            }

        case "MONTHLY":
            let sComps = cal.dateComponents([.year, .month, .day], from: startDay)
            guard let startMonth = cal.date(from: DateComponents(year: sComps.year, month: sComps.month, day: 1)) else { break }
            var monthStart = startMonth
            var keepGoing = true
            for _ in 0..<maxIterations where keepGoing {
                if monthStart >= windowEnd { break }
                if let until = rule.until, monthStart > until { break }
                let mComps = cal.dateComponents([.year, .month], from: monthStart)
                let year = mComps.year ?? 2000
                let month = mComps.month ?? 1
                if rule.byMonth.isEmpty || rule.byMonth.contains(month) {
                    let days = matchingMonthDays(year: year, month: month, defaultDay: sComps.day ?? 1, byDay: rule.byDay, byMonthDay: rule.byMonthDay, calendar: cal)
                    for day in days {
                        if let c = atEventTime(on: day), !processCandidate(c) {
                            keepGoing = false
                            break
                        }
                    }
                }
                guard let next = cal.date(byAdding: .month, value: rule.interval, to: monthStart) else { break }
                monthStart = next
            }

        case "YEARLY":
            let sComps = cal.dateComponents([.year, .month, .day], from: startDay)
            var year = sComps.year ?? 2000
            let defaultMonth = sComps.month ?? 1
            let defaultDay = sComps.day ?? 1
            var keepGoing = true
            for _ in 0..<maxIterations where keepGoing {
                guard let yearStart = cal.date(from: DateComponents(year: year, month: 1, day: 1)) else { break }
                if yearStart >= windowEnd { break }
                if let until = rule.until, yearStart > until { break }
                let months = rule.byMonth.isEmpty ? [defaultMonth] : rule.byMonth.sorted()
                for month in months {
                    let days = matchingMonthDays(year: year, month: month, defaultDay: defaultDay, byDay: rule.byDay, byMonthDay: rule.byMonthDay, calendar: cal)
                    for day in days {
                        if let c = atEventTime(on: day), !processCandidate(c) {
                            keepGoing = false
                            break
                        }
                    }
                    if !keepGoing { break }
                }
                year += rule.interval
            }

        default:
            break
        }

        return results
    }

    private static func startOfWeek(_ date: Date, firstWeekday: Int, calendar: Calendar) -> Date {
        let wd = calendar.component(.weekday, from: date)
        let delta = (wd - firstWeekday + 7) % 7
        return calendar.date(byAdding: .day, value: -delta, to: calendar.startOfDay(for: date)) ?? date
    }

    private static func matchingMonthDays(
        year: Int,
        month: Int,
        defaultDay: Int,
        byDay: [ByDayRule],
        byMonthDay: [Int],
        calendar: Calendar
    ) -> [Date] {
        guard let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let range = calendar.range(of: .day, in: .month, for: first) else { return [] }
        let lastDay = range.count

        if !byDay.isEmpty {
            var matched = Set<Date>()
            for rule in byDay {
                let matchingWeekdays: [Date] = range.compactMap { day -> Date? in
                    guard let d = calendar.date(from: DateComponents(year: year, month: month, day: day)),
                          calendar.component(.weekday, from: d) == rule.weekday else { return nil }
                    return d
                }
                if let ordinal = rule.ordinal {
                    let idx = ordinal > 0 ? (ordinal - 1) : (matchingWeekdays.count + ordinal)
                    if idx >= 0 && idx < matchingWeekdays.count {
                        matched.insert(matchingWeekdays[idx])
                    }
                } else {
                    for d in matchingWeekdays { matched.insert(d) }
                }
            }
            if !byMonthDay.isEmpty {
                let allowedDays = Set(byMonthDay.compactMap { md -> Int? in
                    let resolved = md > 0 ? md : (lastDay + 1 + md)
                    return (1...lastDay).contains(resolved) ? resolved : nil
                })
                return matched.filter { allowedDays.contains(calendar.component(.day, from: $0)) }.sorted()
            }
            return matched.sorted()
        }

        if !byMonthDay.isEmpty {
            let days = Set(byMonthDay.compactMap { md -> Int? in
                let resolved = md > 0 ? md : (lastDay + 1 + md)
                return (1...lastDay).contains(resolved) ? resolved : nil
            }).sorted()
            return days.compactMap { calendar.date(from: DateComponents(year: year, month: month, day: $0)) }
        }

        guard (1...lastDay).contains(defaultDay),
              let d = calendar.date(from: DateComponents(year: year, month: month, day: defaultDay)) else {
            return []
        }
        return [d]
    }

    // MARK: - Standalone .ics File Import

    public static func isICSURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ["ics", "ical", "ifb", "icalendar"].contains(ext)
    }

    public static func parseImport(
        from url: URL,
        defaultTimeZone: TimeZone = .current
    ) throws -> ICSImportResult {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let fileName = url.lastPathComponent.isEmpty ? "invite.ics" : url.lastPathComponent
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ICSImportError.unreadableFile(fileName)
        }
        guard let text = decodeICSText(data) else {
            throw ICSImportError.unreadableFile(fileName)
        }
        return parseImport(text, fileName: fileName, defaultTimeZone: defaultTimeZone)
    }

    public static func decodeICSText(_ data: Data) -> String? {
        String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
            ?? String(data: data, encoding: .isoLatin1)
    }

    public static func parseImport(
        _ icsText: String,
        fileName: String = "invite.ics",
        defaultTimeZone: TimeZone = .current
    ) -> ICSImportResult {
        let lines = unfoldedLines(from: icsText)
        var calName: String?
        var altName: String?
        var feedTZ: TimeZone?
        var rawEvents: [RawEvent] = []
        var current: RawEvent?
        var stack: [String] = []

        for line in lines {
            guard let (propName, params, value) = parseProperty(line) else { continue }
            if propName == "BEGIN" {
                let comp = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                stack.append(comp)
                if comp == "VEVENT" { current = RawEvent() }
                continue
            }
            if propName == "END" {
                let ended = stack.popLast()
                if ended == "VEVENT", let ev = current {
                    rawEvents.append(ev)
                    current = nil
                }
                continue
            }

            let active = stack.last
            if active == "VCALENDAR" {
                let unescaped = unescape(value).trimmingCharacters(in: .whitespacesAndNewlines)
                switch propName {
                case "X-WR-CALNAME":
                    if !unescaped.isEmpty { calName = unescaped }
                case "NAME":
                    if !unescaped.isEmpty { altName = unescaped }
                case "X-WR-TIMEZONE":
                    if !unescaped.isEmpty { feedTZ = resolveTimeZone(unescaped) }
                default:
                    break
                }
                continue
            }

            // Strictly ignore VALARM/VTIMEZONE or any nested component inside VEVENT.
            guard active == "VEVENT", current != nil else { continue }
            let fallbackTZ = feedTZ ?? defaultTimeZone

            switch propName {
            case "UID":
                current?.uid = unescape(value).trimmingCharacters(in: .whitespacesAndNewlines)
            case "SUMMARY":
                current?.summary = unescape(value)
            case "DESCRIPTION":
                current?.description = unescape(value)
            case "LOCATION":
                current?.location = unescape(value)
            case "URL":
                current?.url = value.trimmingCharacters(in: .whitespacesAndNewlines)
            case "X-GOOGLE-CONFERENCE":
                current?.conferenceUrl = value.trimmingCharacters(in: .whitespacesAndNewlines)
            case "STATUS":
                current?.status = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            case "DTSTART":
                current?.dtStart = parseDateValue(value, params: params, fallbackTZ: fallbackTZ)
            case "DTEND":
                current?.dtEnd = parseDateValue(value, params: params, fallbackTZ: fallbackTZ)
            case "DURATION":
                if let parsed = parseDuration(value) {
                    current?.durationDays = parsed.days
                    current?.durationSeconds = parsed.seconds
                }
            case "RRULE":
                current?.rrule = parseRRule(value, fallbackTZ: fallbackTZ)
            default:
                break
            }
        }

        var imported: [ICSImportEvent] = []
        for (index, raw) in rawEvents.enumerated() {
            guard raw.status != "CANCELLED", let dtStart = raw.dtStart else { continue }
            let endDate = computeEndDate(
                start: dtStart,
                dtEnd: raw.dtEnd,
                durationDays: raw.durationDays,
                durationSeconds: raw.durationSeconds,
                calendar: gregorian(dtStart.timeZone)
            )
            var notes = raw.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            for extra in [raw.url, raw.conferenceUrl] {
                guard let trimmed = extra?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { continue }
                if notes.isEmpty {
                    notes = trimmed
                } else if !notes.localizedCaseInsensitiveContains(trimmed) {
                    notes += "\n\n\(trimmed)"
                }
            }
            let title = raw.summary?.trimmingCharacters(in: .whitespacesAndNewlines)
            let location = raw.location?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let uid = raw.uid.isEmpty ? "\(fileName)-\(index)" : "\(raw.uid)-\(index)"
            imported.append(ICSImportEvent(
                id: uid,
                title: (title?.isEmpty == false ? title! : "Untitled event"),
                start: dtStart.date,
                end: endDate,
                allDay: dtStart.allDay,
                location: location,
                notes: notes,
                isRecurring: raw.rrule != nil
            ))
        }

        imported.sort { ($0.start, $0.title) < ($1.start, $1.title) }
        return ICSImportResult(fileName: fileName, calendarName: calName ?? altName, events: imported)
    }
}

// MARK: - Subscription Service

public final class ICalSubscriptionService: @unchecked Sendable {
    public static let shared = ICalSubscriptionService()
    public static let defaultColors = [
        "#6ba07d", "#6f9fcf", "#d49a3a", "#c76565", "#9b7ec8", "#5ca8a8", "#d47d5a"
    ]

    public typealias Fetcher = @Sendable (URL) async throws -> (Data, Int)

    public enum Failure: LocalizedError, Sendable, Equatable {
        case invalidURL
        case httpError(Int)
        case invalidFeed
        case duplicateURL
        case notFound
        case network(String)

        public var errorDescription: String? {
            switch self {
            case .invalidURL: "Enter a valid https://, http://, or webcal:// calendar URL."
            case .httpError(let code): "The calendar server returned HTTP \(code)."
            case .invalidFeed: "That URL did not return a valid iCal (.ics) calendar feed."
            case .duplicateURL: "You're already subscribed to this calendar URL."
            case .notFound: "That subscribed calendar could not be found."
            case .network(let message): message
            }
        }
    }

    private struct CachedParse {
        let syncedAt: Date?
        let name: String
        let start: TimeInterval
        let end: TimeInterval
        let tz: String
        let events: [Event]
    }

    private let lock = NSLock()
    private var parsedCache: [String: CachedParse] = [:]
    private let defaults: UserDefaults
    private let defaultsKey = "lumetto.ical.subscriptions"
    private let cacheDirectory: URL
    private let refreshInterval: TimeInterval
    private let fetcher: Fetcher

    public init(
        defaults: UserDefaults = .standard,
        cacheDirectory: URL? = nil,
        refreshInterval: TimeInterval = 15 * 60,
        fetcher: Fetcher? = nil
    ) {
        self.defaults = defaults
        self.refreshInterval = refreshInterval
        if let cacheDirectory {
            self.cacheDirectory = cacheDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.cacheDirectory = appSupport
                .appendingPathComponent("Lumetto", isDirectory: true)
                .appendingPathComponent("ICalCache", isDirectory: true)
        }
        self.fetcher = fetcher ?? { url in try await Self.defaultFetch(url) }
    }

    public static func normalizeURL(_ raw: String) -> URL? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("webcals://") {
            trimmed = "https://" + trimmed.dropFirst("webcals://".count)
        } else if lower.hasPrefix("webcal://") {
            trimmed = "https://" + trimmed.dropFirst("webcal://".count)
        }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    public func nextSuggestedColor() -> String {
        let used = Set(list().map { $0.color.lowercased() })
        return Self.defaultColors.first { !used.contains($0.lowercased()) } ?? Self.defaultColors[0]
    }

    public func list() -> [SubscribedCalendar] {
        lock.withLock { loadLocked() }
    }

    public func calendars() -> [CalendarInfo] {
        list().map { $0.toCalendarInfo() }
    }

    @discardableResult
    public func subscribe(
        urlString: String,
        name: String? = nil,
        colorHex: String? = nil
    ) async throws -> (subscription: SubscribedCalendar, eventCount: Int) {
        guard let url = Self.normalizeURL(urlString) else { throw Failure.invalidURL }
        let normalized = url.absoluteString
        let existing = list()
        if existing.contains(where: { $0.url.caseInsensitiveCompare(normalized) == .orderedSame }) {
            throw Failure.duplicateURL
        }

        let (data, text) = try await fetchAndValidate(url: url)
        let meta = ICalParser.extractMetadata(text)
        let chosenName = [name, meta.name, url.host]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "Subscribed Calendar"
        let chosenColor = (colorHex?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.hasPrefix("#") && $0.count == 7 ? $0.lowercased() : nil
        } ?? nextSuggestedColor()

        let sub = SubscribedCalendar(
            name: chosenName,
            url: normalized,
            color: chosenColor,
            lastSyncedAt: .now,
            lastError: nil
        )
        try writeCache(data, for: sub.id)
        lock.withLock {
            parsedCache.removeValue(forKey: sub.id)
            var all = loadLocked()
            all.append(sub)
            saveLocked(all)
        }
        return (sub, meta.veventCount)
    }

    @discardableResult
    public func update(id: String, name: String, urlString: String, colorHex: String) async throws -> SubscribedCalendar {
        guard let url = Self.normalizeURL(urlString) else { throw Failure.invalidURL }
        let normalized = url.absoluteString
        let all = list()
        guard let current = all.first(where: { $0.id == id }) else { throw Failure.notFound }
        if all.contains(where: { $0.id != id && $0.url.caseInsensitiveCompare(normalized) == .orderedSame }) {
            throw Failure.duplicateURL
        }

        var updated = current
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty { updated.name = trimmedName }
        if colorHex.hasPrefix("#") && colorHex.count == 7 {
            updated.color = colorHex.lowercased()
        }

        let urlChanged = current.url.caseInsensitiveCompare(normalized) != .orderedSame
        if urlChanged {
            let (data, _) = try await fetchAndValidate(url: url)
            try writeCache(data, for: id)
            updated.url = normalized
            updated.lastSyncedAt = .now
            updated.lastError = nil
        }

        lock.withLock {
            parsedCache.removeValue(forKey: id)
            var items = loadLocked()
            if let idx = items.firstIndex(where: { $0.id == id }) {
                items[idx] = updated
                saveLocked(items)
            }
        }
        return updated
    }

    public func delete(id: String) {
        lock.withLock {
            parsedCache.removeValue(forKey: id)
            let items = loadLocked().filter { $0.id != id }
            saveLocked(items)
            try? FileManager.default.removeItem(at: cacheURL(for: id))
        }
    }

    public func fetchEvents(
        from start: Date,
        to end: Date,
        force: Bool = false
    ) async -> (calendars: [CalendarInfo], events: [Event]) {
        let subscriptions = list()
        guard !subscriptions.isEmpty else { return ([], []) }

        let now = Date.now
        let stale = subscriptions.filter { sub in
            if force { return true }
            guard let synced = sub.lastSyncedAt else { return true }
            return now.timeIntervalSince(synced) >= refreshInterval
        }

        if !stale.isEmpty {
            let updates = await withTaskGroup(of: (String, Date?, String?).self) { group in
                for sub in stale {
                    group.addTask {
                        guard let url = Self.normalizeURL(sub.url) else {
                            return (sub.id, nil, Failure.invalidURL.errorDescription)
                        }
                        do {
                            let (data, _) = try await self.fetchAndValidate(url: url)
                            try self.writeCache(data, for: sub.id)
                            return (sub.id, Date.now, nil)
                        } catch {
                            return (sub.id, nil, error.localizedDescription)
                        }
                    }
                }
                var collected: [(String, Date?, String?)] = []
                for await result in group { collected.append(result) }
                return collected
            }

            lock.withLock {
                var items = loadLocked()
                for (id, syncedAt, err) in updates {
                    if syncedAt != nil { parsedCache.removeValue(forKey: id) }
                    guard let idx = items.firstIndex(where: { $0.id == id }) else { continue }
                    if let syncedAt { items[idx].lastSyncedAt = syncedAt }
                    items[idx].lastError = err
                }
                saveLocked(items)
            }
        }

        let current = list()
        let startTs = start.timeIntervalSince1970
        let endTs = end.timeIntervalSince1970
        let tzID = TimeZone.current.identifier
        var events: [Event] = []
        for sub in current {
            if let hit = lock.withLock({ parsedCache[sub.id] }),
               hit.syncedAt == sub.lastSyncedAt,
               hit.name == sub.name,
               hit.start == startTs,
               hit.end == endTs,
               hit.tz == tzID {
                events.append(contentsOf: hit.events)
                continue
            }
            guard let text = readCacheText(for: sub.id) else { continue }
            let parsed = ICalParser.parse(text, subscription: sub, windowStart: start, windowEnd: end)
            lock.withLock {
                parsedCache[sub.id] = CachedParse(
                    syncedAt: sub.lastSyncedAt,
                    name: sub.name,
                    start: startTs,
                    end: endTs,
                    tz: tzID,
                    events: parsed.events
                )
            }
            events.append(contentsOf: parsed.events)
        }
        return (current.map { $0.toCalendarInfo() }, events)
    }

    // MARK: - Networking & storage

    private func fetchAndValidate(url: URL) async throws -> (Data, String) {
        let (data, status): (Data, Int)
        do {
            (data, status) = try await fetcher(url)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.network(error.localizedDescription)
        }
        guard (200...299).contains(status) else { throw Failure.httpError(status) }
        guard let text = decodeICSText(data),
              text.range(of: "BEGIN:VCALENDAR", options: .caseInsensitive) != nil else {
            throw Failure.invalidFeed
        }
        return (data, text)
    }

    private func decodeICSText(_ data: Data) -> String? {
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    private static func defaultFetch(_ url: URL) async throws -> (Data, Int) {
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("text/calendar, */*", forHTTPHeaderField: "Accept")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 200
        return (data, status)
    }

    private func loadLocked() -> [SubscribedCalendar] {
        guard let data = defaults.data(forKey: defaultsKey),
              let items = try? JSONDecoder().decode([SubscribedCalendar].self, from: data) else {
            return []
        }
        return items
    }

    private func saveLocked(_ items: [SubscribedCalendar]) {
        if let data = try? JSONEncoder().encode(items) {
            defaults.set(data, forKey: defaultsKey)
        }
    }

    private func cacheURL(for id: String) -> URL {
        cacheDirectory.appendingPathComponent("\(id).ics")
    }

    private func writeCache(_ data: Data, for id: String) throws {
        try lock.withLock {
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            try data.write(to: cacheURL(for: id), options: .atomic)
        }
    }

    private func readCacheText(for id: String) -> String? {
        lock.withLock {
            guard let data = try? Data(contentsOf: cacheURL(for: id)) else { return nil }
            return decodeICSText(data)
        }
    }
}
