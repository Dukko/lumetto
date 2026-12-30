// Native EventKit calendar service supporting ALL accounts signed into macOS/iOS
// (iCloud, Google, Outlook, Exchange, CalDAV, Local) grouped by EKCalendar.source.title.
import CoreGraphics
@preconcurrency import EventKit
import Foundation

public enum CalendarAccountSlug: Sendable {
    /// Produces a stable, URL-safe account slug from an EKSource title (e.g. "iCloud" -> "icloud",
    /// "Google" -> "google", "Work Exchange" -> "work-exchange").
    public static func make(from sourceTitle: String, sourceIdentifier: String) -> String {
        let trimmed = sourceTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.caseInsensitiveCompare("iCloud") == .orderedSame { return "icloud" }
        let lower = trimmed.lowercased()
        let cleaned = lower
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if !cleaned.isEmpty { return cleaned }
        let fallback = sourceIdentifier.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return fallback.isEmpty ? "local" : fallback
    }
}

public struct CalendarAccountGroup: Identifiable, Hashable, Sendable {
    public var slug: String
    public var title: String
    public var calendars: [CalendarInfo]
    public var id: String { slug }

    public init(slug: String, title: String, calendars: [CalendarInfo]) {
        self.slug = slug
        self.title = title
        self.calendars = calendars
    }
}

public struct CalendarSourceInfo: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var accountSlug: String

    public init(id: String, title: String, accountSlug: String) {
        self.id = id
        self.title = title
        self.accountSlug = accountSlug
    }
}

public final class LocalCalendarService: @unchecked Sendable {
    public enum Failure: LocalizedError, Sendable {
        case noAccess
        case notFound
        case noWritableCalendar
        case readOnly
        case immutableCalendar
        case invalidTitle
        case googleCalDAVUnsupported

        public var errorDescription: String? {
            switch self {
            case .noAccess: "Allow full Calendar access for Lumetto in System Settings."
            case .notFound: "That calendar event could not be found on this device."
            case .noWritableCalendar: "No writable calendar is available on this device."
            case .readOnly: "This calendar is read-only."
            case .immutableCalendar: "This calendar is managed by its account and cannot be modified or deleted here."
            case .invalidTitle: "Enter a calendar name."
            case .googleCalDAVUnsupported: "Google doesn't allow creating or deleting calendars through Apple Calendar (CalDAV). Connect Google Calendar directly in Settings → Connections to manage Google calendars."
            }
        }
    }

    private let store = EKEventStore()
    private let queue = DispatchQueue(label: "app.lumetto.local-calendar", qos: .userInitiated)

    public init() {}

    public var isAuthorized: Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    public func requestAccess() async -> Bool {
        if isAuthorized { return true }
        guard EKEventStore.authorizationStatus(for: .event) == .notDetermined else { return false }
        return (try? await store.requestFullAccessToEvents()) ?? false
    }

    public func observeChanges(_ handler: @escaping @Sendable () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { _ in
            handler()
        }
    }

    public func refreshSources() {
        guard isAuthorized else { return }
        queue.sync { store.refreshSourcesIfNecessary() }
    }

    /// Reads all EventKit calendars (across every account on the device) and events in `[start, end)`.
    public func fetch(from start: Date, to end: Date, refreshSources: Bool = false) async -> (calendars: [CalendarInfo], events: [Event]) {
        guard isAuthorized else { return ([], []) }
        return await withCheckedContinuation { continuation in
            queue.async {
                if refreshSources {
                    self.store.refreshSourcesIfNecessary()
                }
                let rawCalendars = self.store.calendars(for: .event)
                let calendars = rawCalendars
                    .map { Self.calendarInfo(from: $0) }
                    .sorted {
                        let aTitle = ($0.sourceTitle ?? $0.account).lowercased()
                        let bTitle = ($1.sourceTitle ?? $1.account).lowercased()
                        if aTitle != bTitle { return aTitle < bTitle }
                        return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                    }
                guard !rawCalendars.isEmpty else {
                    continuation.resume(returning: (calendars, []))
                    return
                }
                let pred = self.store.predicateForEvents(withStart: start, end: end, calendars: rawCalendars)
                let events = self.store.events(matching: pred).map { Self.event(from: $0) }
                continuation.resume(returning: (calendars, events))
            }
        }
    }

    public func calendars() -> [CalendarInfo] {
        guard isAuthorized else { return [] }
        return queue.sync {
            store.calendars(for: .event)
                .map { Self.calendarInfo(from: $0) }
                .sorted {
                    let aTitle = ($0.sourceTitle ?? $0.account).lowercased()
                    let bTitle = ($1.sourceTitle ?? $1.account).lowercased()
                    if aTitle != bTitle { return aTitle < bTitle }
                    return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
        }
    }

    /// Creates a new event in the chosen calendar (or default calendar for new events) and returns its identifier.
    @discardableResult
    public func createEvent(
        calendarId: String?,
        account: String?,
        summary: String,
        start: Date,
        end: Date,
        allDay: Bool,
        location: String? = nil,
        notes: String? = nil,
        isMirror: Bool = false
    ) throws -> Event {
        guard isAuthorized else { throw Failure.noAccess }
        return try queue.sync {
            let targetCal = resolveWritableCalendar(calendarId: calendarId, account: account)
            guard let targetCal else { throw Failure.noWritableCalendar }
            let ek = EKEvent(eventStore: store)
            ek.calendar = targetCal
            ek.title = summary
            ek.location = location?.isEmpty == true ? nil : location
            var finalNotes = notes ?? ""
            if isMirror && !finalNotes.localizedCaseInsensitiveContains(BusyMirrorEngine.noteMarker) {
                finalNotes = finalNotes.isEmpty ? BusyMirrorEngine.noteMarker : "\(finalNotes)\n\(BusyMirrorEngine.noteMarker)"
            }
            ek.notes = finalNotes.isEmpty ? nil : finalNotes
            ek.isAllDay = allDay
            ek.startDate = start
            ek.endDate = allDay ? max(start, Calendar.current.date(byAdding: .day, value: -1, to: end) ?? start) : end
            if isMirror { ek.availability = .busy }
            do {
                try store.save(ek, span: .thisEvent, commit: true)
                return Self.event(from: ek)
            } catch {
                store.reset()
                throw error
            }
        }
    }

    /// Updates an existing EventKit event using the same dictionary keys as the REST API.
    @discardableResult
    public func updateEvent(id: String, patch: [String: Any]) throws -> Event {
        guard isAuthorized else { throw Failure.noAccess }
        return try queue.sync {
            let ek = try findEvent(id: id)
            guard ek.calendar.allowsContentModifications else { throw Failure.readOnly }
            if let title = patch["summary"] as? String, title != ek.title { ek.title = title }
            if let location = patch["location"] as? String, location != (ek.location ?? "") { ek.location = location }
            if let notes = patch["description"] as? String, notes != (ek.notes ?? "") { ek.notes = notes }
            if let start = DateParser.parse(patch["start"] as? String),
               let end = DateParser.parse(patch["end"] as? String) {
                let allDay = patch["allDay"] as? Bool ?? ek.isAllDay
                let last = allDay ? max(start, Calendar.current.date(byAdding: .day, value: -1, to: end) ?? start) : end
                ek.isAllDay = allDay
                ek.startDate = start
                ek.endDate = last
            }
            do {
                try store.save(ek, span: .thisEvent, commit: true)
                return Self.event(from: ek)
            } catch {
                store.reset()
                throw error
            }
        }
    }

    public func deleteEvent(id: String, scope: EventDeleteScope = .thisEvent) throws {
        guard isAuthorized else { throw Failure.noAccess }
        try queue.sync {
            if scope == .allEvents {
                let baseId = id.firstIndex(of: "|").map { String(id[..<$0]) } ?? id
                let target: EKEvent
                if let master = store.event(withIdentifier: baseId) {
                    target = master
                } else {
                    target = try findEvent(id: id)
                }
                guard target.calendar.allowsContentModifications else { throw Failure.readOnly }
                try store.remove(target, span: .futureEvents, commit: true)
            } else {
                let ek = try findEvent(id: id)
                guard ek.calendar.allowsContentModifications else { throw Failure.readOnly }
                try store.remove(ek, span: .thisEvent, commit: true)
            }
        }
    }

    // MARK: - Calendar CRUD

    public func writableSources() -> [CalendarSourceInfo] {
        guard isAuthorized else { return [] }
        return queue.sync {
            let defaultSourceId = store.defaultCalendarForNewEvents?.source.sourceIdentifier
            let allowed: Set<EKSourceType> = [.calDAV, .local, .exchange]
            return store.sources
                .filter { allowed.contains($0.sourceType) }
                .map { source in
                    let title = source.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    let display = title.isEmpty ? "On My Device" : title
                    let slug = CalendarAccountSlug.make(from: display, sourceIdentifier: source.sourceIdentifier)
                    return CalendarSourceInfo(id: source.sourceIdentifier, title: display, accountSlug: slug)
                }
                .sorted { a, b in
                    let aDef = a.id == defaultSourceId ? 0 : 1
                    let bDef = b.id == defaultSourceId ? 0 : 1
                    if aDef != bDef { return aDef < bDef }
                    let aCloud = a.accountSlug == "icloud" ? 0 : 1
                    let bCloud = b.accountSlug == "icloud" ? 0 : 1
                    if aCloud != bCloud { return aCloud < bCloud }
                    return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
                }
        }
    }

    @discardableResult
    public func createCalendar(title: String, sourceId: String?, colorHex: String?) throws -> CalendarInfo {
        guard isAuthorized else { throw Failure.noAccess }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Failure.invalidTitle }
        return try queue.sync {
            let allowed: Set<EKSourceType> = [.calDAV, .local, .exchange]
            let source: EKSource? = {
                if let sourceId, let match = store.sources.first(where: { $0.sourceIdentifier == sourceId && allowed.contains($0.sourceType) }) {
                    return match
                }
                if let def = store.defaultCalendarForNewEvents?.source, allowed.contains(def.sourceType) {
                    return def
                }
                return store.sources.first(where: { allowed.contains($0.sourceType) })
            }()
            guard let source else { throw Failure.noWritableCalendar }
            let cal = EKCalendar(for: .event, eventStore: store)
            cal.title = trimmed
            cal.source = source
            if let cg = Self.cgColor(from: colorHex) {
                cal.cgColor = cg
            }
            do {
                try store.saveCalendar(cal, commit: true)
                return Self.calendarInfo(from: cal)
            } catch {
                store.reset()
                let sTitle = source.title.lowercased()
                if sTitle.contains("google") || sTitle.contains("gmail") {
                    throw Failure.googleCalDAVUnsupported
                }
                throw error
            }
        }
    }

    @discardableResult
    public func updateCalendar(id: String, title: String?, colorHex: String?) throws -> CalendarInfo {
        guard isAuthorized else { throw Failure.noAccess }
        return try queue.sync {
            guard let cal = store.calendar(withIdentifier: id) else { throw Failure.notFound }
            guard !cal.isImmutable else { throw Failure.immutableCalendar }
            if let title {
                let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { throw Failure.invalidTitle }
                cal.title = trimmed
            }
            if let cg = Self.cgColor(from: colorHex) {
                cal.cgColor = cg
            }
            do {
                try store.saveCalendar(cal, commit: true)
                return Self.calendarInfo(from: cal)
            } catch {
                store.reset()
                let sTitle = cal.source.title.lowercased()
                if sTitle.contains("google") || sTitle.contains("gmail") {
                    throw Failure.googleCalDAVUnsupported
                }
                throw error
            }
        }
    }

    public func deleteCalendar(id: String) throws {
        guard isAuthorized else { throw Failure.noAccess }
        try queue.sync {
            guard let cal = store.calendar(withIdentifier: id) else { throw Failure.notFound }
            guard !cal.isImmutable else { throw Failure.immutableCalendar }
            do {
                try store.removeCalendar(cal, commit: true)
            } catch {
                store.reset()
                let sTitle = cal.source.title.lowercased()
                if sTitle.contains("google") || sTitle.contains("gmail") {
                    throw Failure.googleCalDAVUnsupported
                }
                throw error
            }
        }
    }

    // MARK: - Helpers

    private func resolveWritableCalendar(calendarId: String?, account: String?) -> EKCalendar? {
        let all = store.calendars(for: .event).filter(\.allowsContentModifications)
        if let cid = calendarId, !cid.isEmpty, let match = all.first(where: { $0.calendarIdentifier == cid }) {
            return match
        }
        if let acct = account, !acct.isEmpty,
           let match = all.first(where: {
               CalendarAccountSlug.make(from: $0.source.title, sourceIdentifier: $0.source.sourceIdentifier) == acct
           }) {
            return match
        }
        if let def = store.defaultCalendarForNewEvents, def.allowsContentModifications {
            return def
        }
        return all.first
    }

    private func findEvent(id: String) throws -> EKEvent {
        let parts = id.split(separator: "|").map(String.init)
        if parts.count == 2, let stamp = Double(parts[1]) {
            let date = Date(timeIntervalSince1970: stamp)
            let year: TimeInterval = 366 * 24 * 3600
            let pred = store.predicateForEvents(withStart: date - year, end: date + year, calendars: nil)
            if let match = store.events(matching: pred).first(where: {
                $0.eventIdentifier == parts[0] && $0.occurrenceDate.timeIntervalSince1970.rounded(.down) == stamp
            }) {
                return match
            }
        }
        if let direct = store.event(withIdentifier: id) {
            return direct
        }
        throw Failure.notFound
    }

    private static func calendarInfo(from cal: EKCalendar) -> CalendarInfo {
        let sourceTitle = cal.source.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let slug = CalendarAccountSlug.make(from: sourceTitle, sourceIdentifier: cal.source.sourceIdentifier)
        return CalendarInfo(
            id: cal.calendarIdentifier,
            account: slug,
            name: cal.title,
            sourceTitle: sourceTitle.isEmpty ? "Local" : sourceTitle,
            color: cal.cgColor.flatMap(hexColor),
            writable: cal.allowsContentModifications,
            readOnly: !cal.allowsContentModifications,
            isSubscribed: cal.type == .subscription,
            isImmutable: cal.isImmutable,
            provider: "eventkit"
        )
    }

    private static func event(from e: EKEvent) -> Event {
        let baseId = e.eventIdentifier ?? e.calendarItemIdentifier
        let isRecurring = e.hasRecurrenceRules || e.isDetached
        var id = baseId
        if isRecurring, let date = e.occurrenceDate {
            id += "|\(Int(date.timeIntervalSince1970))"
        }
        let cal = Calendar.current
        let start: String
        let end: String
        if e.isAllDay {
            start = dayString(e.startDate)
            end = dayString(cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: e.endDate))!)
        } else {
            start = e.startDate.ISO8601Format()
            end = e.endDate.ISO8601Format()
        }
        let guests = e.attendees ?? []
        let me = guests.first(where: \.isCurrentUser)
        let sourceTitle = e.calendar.source.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let slug = CalendarAccountSlug.make(from: sourceTitle, sourceIdentifier: e.calendar.source.sourceIdentifier)
        let isMirror = (e.notes ?? "").localizedCaseInsensitiveContains(BusyMirrorEngine.noteMarker)
        let transparency = e.availability == .free ? "transparent" : "opaque"
        let conferenceUrl = e.url.flatMap { Event.meetingLink(in: $0.absoluteString) != nil ? $0.absoluteString : nil }
        return Event(
            id: id,
            account: slug,
            sourceTitle: sourceTitle.isEmpty ? "Local" : sourceTitle,
            calendarId: e.calendar.calendarIdentifier,
            calendarName: e.calendar.title,
            summary: e.title,
            location: e.location,
            description: e.notes,
            conferenceUrl: conferenceUrl,
            start: start,
            end: end,
            allDay: e.isAllDay,
            transparency: transparency,
            readOnly: !e.calendar.allowsContentModifications,
            myResponse: me.map { response($0.participantStatus) },
            organizer: e.organizer.map { person($0) },
            attendees: guests.isEmpty ? nil : guests.map { person($0) },
            recurringEventId: isRecurring ? baseId : nil,
            isLumettoMirror: isMirror,
            externalID: e.calendarItemExternalIdentifier
        )
    }

    private static func person(_ p: EKParticipant) -> EventPerson {
        EventPerson(
            name: p.name,
            email: p.url.scheme == "mailto" ? String(p.url.absoluteString.dropFirst(7)) : nil,
            responseStatus: response(p.participantStatus),
            isSelf: p.isCurrentUser
        )
    }

    private static func response(_ status: EKParticipantStatus) -> String {
        switch status {
        case .accepted: "accepted"
        case .declined: "declined"
        case .tentative: "tentative"
        default: "needsAction"
        }
    }

    private static func dayString(_ date: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func hexColor(_ cgColor: CGColor) -> String? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let parts = cgColor.converted(to: space, intent: .defaultIntent, options: nil)?.components,
              parts.count >= 3 else { return nil }
        let byte = { (part: CGFloat) in Int((min(max(part, 0), 1) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", byte(parts[0]), byte(parts[1]), byte(parts[2]))
    }

    private static func cgColor(from hex: String?) -> CGColor? {
        guard let text = hex?.trimmingCharacters(in: .whitespacesAndNewlines),
              text.count == 7, text.hasPrefix("#"),
              let value = UInt32(text.dropFirst(), radix: 16) else { return nil }
        let r = CGFloat((value >> 16) & 0xff) / 255
        let g = CGFloat((value >> 8) & 0xff) / 255
        let b = CGFloat(value & 0xff) / 255
        return CGColor(srgbRed: r, green: g, blue: b, alpha: 1)
    }
}
