// iCloud calendars, read and written on the device with EventKit. Only the iCloud account: the
// Google calendars may be set up on the device too, and already come from the server. Shared with
// the iOS app, so no AppKit or UIKit here.
import EventKit
import Foundation

@MainActor
final class ICloudCalendars {
    nonisolated static let account = "icloud"
    private let store = EKEventStore()
    private let queue = DispatchQueue(label: "lumetto.icloud", qos: .userInitiated)

    enum Failure: LocalizedError {
        case noAccess, notFound, noCalendar, readOnly

        var errorDescription: String? {
            switch self {
            case .noAccess: "Allow full Calendar access for Lumetto in the system settings."
            case .notFound: "That event could not be found in iCloud."
            case .noCalendar: "Turn on an iCloud calendar you can edit first."
            case .readOnly: "This calendar is read-only."
            }
        }
    }

    var isAuthorized: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    func requestAccess() async -> Bool {
        if isAuthorized { return true }
        guard EKEventStore.authorizationStatus(for: .event) == .notDetermined else { return false }
        return (try? await store.requestFullAccessToEvents()) ?? false
    }

    func observeChanges(_ handler: @escaping @MainActor () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { _ in
            Task { @MainActor in handler() }
        }
    }

    private var mine: [EKCalendar] {
        guard isAuthorized else { return [] }
        return store.calendars(for: .event).filter {
            $0.source.sourceType == .calDAV && $0.source.title.caseInsensitiveCompare("iCloud") == .orderedSame
        }
    }

    func calendars() -> [CalendarInfo] {
        mine.map {
            CalendarInfo(id: $0.calendarIdentifier, account: Self.account, name: $0.title,
                         color: $0.cgColor?.hex, writable: $0.allowsContentModifications)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func events(from start: Date, to end: Date) -> [Event] {
        let calendars = mine
        // An empty list would mean every calendar on the device.
        guard !calendars.isEmpty else { return [] }
        let found = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: calendars))
        return found.map { Self.event($0) }
    }

    /// Reads iCloud calendars and events off the main thread so scrolling stays responsive.
    func fetch(from start: Date, to end: Date, refreshSources: Bool = false) async -> (calendars: [CalendarInfo], events: [Event]) {
        guard isAuthorized else { return ([], []) }
        nonisolated(unsafe) let ekStore = store
        return await withCheckedContinuation { continuation in
            queue.async {
                if refreshSources {
                    ekStore.refreshSourcesIfNecessary()
                }
                let mine = ekStore.calendars(for: .event).filter {
                    $0.source.sourceType == .calDAV && $0.source.title.caseInsensitiveCompare("iCloud") == .orderedSame
                }
                let calendars = mine.map {
                    CalendarInfo(id: $0.calendarIdentifier, account: Self.account, name: $0.title,
                                 color: $0.cgColor?.hex, writable: $0.allowsContentModifications)
                }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                guard !mine.isEmpty else {
                    continuation.resume(returning: (calendars, []))
                    return
                }
                let found = ekStore.events(matching: ekStore.predicateForEvents(withStart: start, end: end, calendars: mine))
                let events = found.map { Self.event($0) }
                continuation.resume(returning: (calendars, events))
            }
        }
    }

    /// Saves a new event, or changes the one with this id. Takes the same body as the server, and
    /// only touches the fields that are in it. Of a repeating event, only that one date changes.
    @discardableResult
    func save(_ body: [String: Any], id: String?, newIn calendarID: String?) throws -> String {
        guard isAuthorized else { throw Failure.noAccess }
        let event: EKEvent
        if let id {
            event = try find(id)
        } else {
            guard let calendar = mine.first(where: { $0.calendarIdentifier == calendarID }) else { throw Failure.noCalendar }
            event = EKEvent(eventStore: store)
            event.calendar = calendar
        }
        guard event.calendar.allowsContentModifications else { throw Failure.readOnly }
        // Only what differs is written: setting a location again, even to the same words, drops
        // the event's map place.
        if let title = body["summary"] as? String, title != event.title { event.title = title }
        if let location = body["location"] as? String, location != event.location ?? "" { event.location = location }
        if let notes = body["description"] as? String, notes != event.notes ?? "" { event.notes = notes }
        if let start = DateParser.parse(body["start"] as? String), let end = DateParser.parse(body["end"] as? String) {
            let allDay = body["allDay"] as? Bool == true
            // The body's end is the day after the last one; EventKit wants the last day.
            let last = allDay ? max(start, Calendar.current.date(byAdding: .day, value: -1, to: end)!) : end
            let same = id != nil && allDay == event.isAllDay && (allDay
                ? Calendar.current.isDate(start, inSameDayAs: event.startDate) && Calendar.current.isDate(last, inSameDayAs: event.endDate)
                : start == event.startDate && last == event.endDate)
            if !same {
                event.isAllDay = allDay
                event.startDate = start
                event.endDate = last
            }
        }
        do {
            try store.save(event, span: .thisEvent, commit: true)
            return event.eventIdentifier ?? event.calendarItemIdentifier
        } catch {
            store.reset()
            throw error
        }
    }

    func delete(_ id: String, scope: EventDeleteScope = .thisEvent) throws {
        guard isAuthorized else { throw Failure.noAccess }
        if scope == .allEvents {
            let baseId = id.firstIndex(of: "|").map { String(id[..<$0]) } ?? id
            let target: EKEvent
            if let master = store.event(withIdentifier: baseId) {
                target = master
            } else {
                target = try find(id)
            }
            guard target.calendar.allowsContentModifications else { throw Failure.readOnly }
            try store.remove(target, span: .futureEvents, commit: true)
        } else {
            let event = try find(id)
            guard event.calendar.allowsContentModifications else { throw Failure.readOnly }
            try store.remove(event, span: .thisEvent, commit: true)
        }
    }

    /// Thread-safe YYYY-MM-DD formatting (avoiding shared DateFormatter across queues).
    nonisolated private static func dayString(_ date: Date) -> String {
        // Always Gregorian, whatever calendar the device is set to.
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    /// Repeats share an identifier, so theirs also carries the date the repeat was due.
    nonisolated private static func event(_ e: EKEvent) -> Event {
        let baseId = e.eventIdentifier ?? e.calendarItemIdentifier
        let isRecurring = e.hasRecurrenceRules || e.isDetached
        var id = baseId
        if isRecurring, let date = e.occurrenceDate {
            id += "|\(Int(date.timeIntervalSince1970))"
        }
        let cal = Calendar.current
        let start: String, end: String
        if e.isAllDay {
            start = dayString(e.startDate)
            end = dayString(cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: e.endDate))!)
        } else {
            start = e.startDate.ISO8601Format()
            end = e.endDate.ISO8601Format()
        }
        let guests = e.attendees ?? []
        let me = guests.first(where: \.isCurrentUser)
        return Event(id: id, account: account, calendarId: e.calendar.calendarIdentifier,
                     calendarName: e.calendar.title, summary: e.title, location: e.location,
                     description: e.notes, start: start, end: end, allDay: e.isAllDay,
                     readOnly: !e.calendar.allowsContentModifications,
                     myResponse: me.map { response($0.participantStatus) },
                     organizer: e.organizer.map { person($0) },
                     attendees: guests.isEmpty ? nil : guests.map { person($0) },
                     recurringEventId: isRecurring ? baseId : nil,
                     externalID: e.calendarItemExternalIdentifier)
    }

    nonisolated private static func person(_ p: EKParticipant) -> EventPerson {
        EventPerson(name: p.name, email: p.url.scheme == "mailto" ? String(p.url.absoluteString.dropFirst(7)) : nil,
                    responseStatus: response(p.participantStatus), isSelf: p.isCurrentUser)
    }

    nonisolated private static func response(_ status: EKParticipantStatus) -> String {
        switch status {
        case .accepted: "accepted"
        case .declined: "declined"
        case .tentative: "tentative"
        default: "needsAction"
        }
    }

    private func find(_ id: String) throws -> EKEvent {
        let parts = id.split(separator: "|").map(String.init)
        if parts.count == 2, let stamp = Double(parts[1]) {
            // A repeat that was moved can be a long way from its date.
            let date = Date(timeIntervalSince1970: stamp), year: TimeInterval = 366 * 24 * 3600
            let around = store.predicateForEvents(withStart: date - year, end: date + year, calendars: mine)
            if let match = store.events(matching: around).first(where: {
                $0.eventIdentifier == parts[0] && $0.occurrenceDate.timeIntervalSince1970.rounded(.down) == stamp
            }) { return match }
        } else if let event = store.event(withIdentifier: id) {
            return event
        }
        throw Failure.notFound
    }
}

#if !WIDGET
extension Store {
    /// Asks for Calendar access, so only call this when iCloud is switched on.
    func setUseICloud(_ on: Bool) async {
        if on {
            guard await iCloud.requestAccess() else {
                return show(ICloudCalendars.Failure.noAccess.localizedDescription, isError: true)
            }
        }
        useICloud = on
        watchICloud()
        reloadICloud()
    }

    func watchICloud() {
        guard useICloud, iCloudObserver == nil else { return }
        iCloudObserver = iCloud.observeChanges { [weak self] in self?.reloadICloud() }
    }

    func reloadICloud(force: Bool = false) {
        Task { [weak self] in
            await self?.reloadICloudAndWait(force: force)
        }
    }

    func reloadICloudAndWait(force: Bool = false) async {
        iCloudGeneration += 1
        let mine = iCloudGeneration
        guard useICloud else {
            if !iCloudEvents.isEmpty { iCloudEvents = [] }
            if !iCloudCalendars.isEmpty {
                iCloudCalendars = []
                applyColors()
            }
            return
        }
        // The same span of days as the events from the server.
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: -Store.loadedMargin, to: anchor)!
        let end = cal.date(byAdding: .day, value: dayCount + Store.loadedMargin, to: anchor)!
        let result = await self.iCloud.fetch(from: start, to: end, refreshSources: force)
        guard mine == self.iCloudGeneration, self.useICloud else { return }
        if result.events != self.iCloudEvents {
            self.iCloudEvents = result.events
            WidgetBridge.reload()
        }
        guard result.calendars != self.iCloudCalendars else { return }
        self.iCloudCalendars = result.calendars
        self.applyColors()
        SettingsSync.shared.dataLoaded()
    }

    /// The iCloud calendars a new event can go in: ones that are showing, so it doesn't vanish.
    var iCloudTargets: [CalendarInfo] {
        useICloud ? iCloudCalendars.filter { $0.writable == true && isShown(Store.calendarKey($0.account, $0.id)) } : []
    }

    /// Does an event change on this device if it is for iCloud. Nil means it is for the server.
    func writeICloud(_ method: String, _ path: String, _ body: [String: Any]?) -> Bool? {
        let prefix = "/calendar/events/\(ICloudCalendars.account)/"
        let new = method == "POST" && path == "/calendar/events" && body?["account"] as? String == ICloudCalendars.account
        guard new || path.hasPrefix(prefix) else { return nil }
        do {
            let id = new ? nil : path.split(separator: "/").last.flatMap { String($0).removingPercentEncoding }
            if method == "DELETE", let id {
                try iCloud.delete(id)
            } else {
                try iCloud.save(body ?? [:], id: id,
                                newIn: body?["calendarId"] as? String ?? iCloudTargets.first?.id)
            }
            reloadICloud()
            return true
        } catch {
            show(error.localizedDescription, isError: true)
            reloadICloud()
            return false
        }
    }
}
#endif
