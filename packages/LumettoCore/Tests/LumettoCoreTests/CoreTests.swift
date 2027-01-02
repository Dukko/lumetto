import XCTest
@testable import LumettoCore

/// Nothing here may touch the real outbox, App Group or Keychain: only the pure rules.
final class OutboxTests: XCTestCase {
    private func change(_ method: String, _ path: String, _ body: [String: Any]? = nil) -> PendingChange {
        PendingChange(method: method, path: path, body: body.flatMap { try? JSONSerialization.data(withJSONObject: $0) })
    }

    func testOldestSendableGoesFirst() {
        var refused = change("PATCH", "/trello/cards/a", ["name": "x"])
        refused.problem = "No"
        let waiting = change("PATCH", "/trello/cards/\(PendingChange.tempPrefix)1", ["name": "y"])
        let first = change("PATCH", "/trello/cards/b", ["name": "z"])
        let second = change("DELETE", "/calendar/events/personal/primary/e")
        XCTAssertEqual(PendingChange.nextSendable(in: [refused, waiting, first, second]), first)
        XCTAssertNil(PendingChange.nextSendable(in: [refused, waiting]))
    }

    func testDeletingSomethingNeverSentForgetsIt() {
        var created = change("POST", "/calendar/events", ["summary": "Lunch"])
        created.tempID = PendingChange.tempPrefix + "1"
        var pending: [PendingChange] = []
        PendingChange.queue(created, into: &pending, sending: nil)
        PendingChange.queue(change("DELETE", "/calendar/events/personal/primary/\(created.tempID!)"), into: &pending, sending: nil)
        XCTAssertEqual(pending, [])
    }

    func testDeleteIsKeptWhileItsCreateIsBeingSent() {
        var created = change("POST", "/calendar/events", ["summary": "Lunch"])
        created.tempID = PendingChange.tempPrefix + "1"
        var pending = [created]
        PendingChange.queue(change("DELETE", "/calendar/events/personal/primary/\(created.tempID!)"), into: &pending, sending: created.id)
        XCTAssertEqual(pending.count, 2)
    }

    func testNeedsSignInIsRetriedAndSaysSo() {
        for method in ["POST", "PATCH", "DELETE"] {
            XCTAssertEqual(change(method, "/trello/cards").failure(NeedsSignIn()), .retry(needsSignIn: true))
        }
    }

    func testCreateIsNotRepeatedWhenItMayHaveArrived() {
        let lost = URLError(.networkConnectionLost)
        XCTAssertEqual(change("PATCH", "/trello/cards/a").failure(lost), .retry(needsSignIn: false))
        guard case .refused(let why) = change("POST", "/trello/cards").failure(lost) else { return XCTFail("retried a create") }
        XCTAssertTrue(why.contains("may already be saved"))
        XCTAssertEqual(change("POST", "/trello/cards").failure(URLError(.notConnectedToInternet)), .retry(needsSignIn: false))
    }

    func testServerStatuses() {
        let gone = ServerError(errorDescription: "Gone", status: 410)
        XCTAssertEqual(change("DELETE", "/calendar/events/a/b/c").failure(gone), .done)
        XCTAssertEqual(change("PATCH", "/calendar/events/a/b/c").failure(gone), .refused("Gone"))
        XCTAssertEqual(change("POST", "/trello/cards").failure(ServerError(errorDescription: nil, status: 521)), .retry(needsSignIn: false))
    }

    func testOptimisticEventKeepsItsCalendar() {
        var created = change("POST", "/calendar/events", ["summary": "Lunch", "account": "work", "calendarId": "work"])
        created.tempID = PendingChange.tempPrefix + "1"
        var data = Overview(calendar: CalendarData(events: []))
        created.apply(to: &data)
        created.apply(to: &data)
        XCTAssertEqual(data.calendar?.events?.map(\.calendarId), ["work"])

        var patched = data
        change("PATCH", "/calendar/events/work/other/\(created.tempID!)", ["summary": "No"]).apply(to: &patched)
        XCTAssertEqual(patched.calendar?.events?.first?.summary, "Lunch", "another calendar's event must not change")
        change("PATCH", "/calendar/events/work/work/\(created.tempID!)", ["summary": "Dinner"]).apply(to: &patched)
        XCTAssertEqual(patched.calendar?.events?.first?.summary, "Dinner")
    }

    func testTitles() {
        XCTAssertEqual(change("POST", "/reminders", ["title": "Milk"]).title(card: nil, event: nil), "New reminder “Milk”")
        XCTAssertEqual(change("POST", "/calendar/events/a/b/c/rsvp", ["response": "accepted"]).title(card: nil, event: "Review"), "Reply to “Review”")
    }

    func testServerNameReplacesStandIn() {
        var next = change("PATCH", "/trello/cards/\(PendingChange.tempPrefix)1", ["name": "y"])
        XCTAssertTrue(next.isWaiting)
        next.rename(PendingChange.tempPrefix + "1", to: "real")
        XCTAssertEqual(next.path, "/trello/cards/real")
        XCTAssertFalse(next.isWaiting)
    }
}

final class SettingsMergeTests: XCTestCase {
    private let early = "2026-12-25T10:00:00.000+00:00", late = "2026-12-25T11:00:00.000+00:00"

    func testLastWriterWins() {
        XCTAssertTrue(SettingsMerge.keepsLocal(dirty: true, mine: late, theirs: early))
        XCTAssertFalse(SettingsMerge.keepsLocal(dirty: true, mine: early, theirs: late))
        XCTAssertFalse(SettingsMerge.keepsLocal(dirty: false, mine: late, theirs: early), "already sent")
        // Compared as instants, not as text.
        XCTAssertFalse(SettingsMerge.keepsLocal(dirty: true, mine: "2026-12-25T12:00:00.000+02:00", theirs: late))
    }

    func testCalendarsNotLoadedYetWait() {
        XCTAssertFalse(SettingsMerge.visibilitySettled(key: "icloud/Home", matched: false))
        XCTAssertFalse(SettingsMerge.visibilitySettled(key: "reminders/Errands", matched: false))
        XCTAssertTrue(SettingsMerge.visibilitySettled(key: "icloud/Home", matched: true))
        XCTAssertTrue(SettingsMerge.visibilitySettled(key: "personal/primary", matched: false))
        XCTAssertTrue(SettingsMerge.isEarly(rejectedKey: "icloud/Home"))
    }

    func testKeysOfOtherClientsAreNotOurs() {
        XCTAssertFalse(SettingsMerge.newItemKeys.contains("contextMode"))
        XCTAssertEqual(SettingsMerge.newItemKeys.count, 7)
        XCTAssertTrue(SettingsMerge.newItemKeys.contains("defaultWorkCalendar"))
        XCTAssertTrue(SettingsMerge.newItemKeys.contains("defaultPersonalCalendar"))
        XCTAssertTrue(SettingsMerge.newItemKeys.contains("defaultTrelloList"))
        XCTAssertTrue(SettingsMerge.newItemKeys.contains("autoFocusTime"))
    }

    func testValuesKeepTheirType() throws {
        let values: [PrefValue] = [.bool(true), .number(3), .string("Paper")]
        let back = try JSONDecoder().decode([PrefValue].self, from: JSONEncoder().encode(values))
        XCTAssertEqual(back, values)
        XCTAssertEqual(PrefValue.number(3).int, 3)
        XCTAssertNil(PrefValue.number(3.5).int)
    }
}

final class DateTests: XCTestCase {
    private var calendar: Calendar { .current }
    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date { calendar.date(from: DateComponents(year: y, month: m, day: d))! }

    func testOffsetsNameTheSameInstant() {
        let utc = DateParser.parse("2026-12-25T18:00:00Z")
        XCTAssertNotNil(utc)
        XCTAssertEqual(DateParser.parse("2026-12-25T12:00:00-06:00"), utc)
        // The server writes microseconds.
        XCTAssertEqual(DateParser.parse("2026-12-25T18:00:00.123456+00:00")!.timeIntervalSince(utc!), 0, accuracy: 1)
    }

    func testTimesWithoutAnOffsetAreLocal() {
        XCTAssertEqual(DateParser.parse("2026-12-25T09:30:00"),
                       calendar.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 9, minute: 30)))
        XCTAssertEqual(DateParser.parse("2026-12-25"), day(2026, 12, 25))
    }

    func testAllDayIgnoresTheOffset() {
        let event = Event(id: "a", start: "2026-12-25T00:00:00+14:00", end: "2026-12-26T00:00:00+14:00", allDay: true)
        XCTAssertEqual(event.startDate, day(2026, 12, 25))
        XCTAssertEqual(event.lastDay, day(2026, 12, 25))
    }

    func testOutOfOfficeRangeIsInclusiveAndOthersExclusive() {
        let ooo = Event.allDayRange(from: day(2026, 12, 25), through: day(2026, 12, 27), ooo: true)
        XCTAssertEqual([ooo.start, ooo.end], ["2026-12-25", "2026-12-27"])
        let plain = Event.allDayRange(from: day(2026, 12, 25), through: day(2026, 12, 27), ooo: false)
        XCTAssertEqual([plain.start, plain.end], ["2026-12-25", "2026-12-28"])
        // A last day before the first means one day.
        XCTAssertEqual(Event.allDayRange(from: day(2026, 12, 25), through: day(2026, 12, 1), ooo: true).end, "2026-12-25")
    }
}

final class CollapseTests: XCTestCase {
    private func event(_ id: String, _ account: String, _ title: String = "Stand up", readOnly: Bool? = nil) -> Event {
        Event(id: id, account: account, summary: title, start: "2026-12-25T15:00:00Z", end: "2026-12-25T15:30:00Z", readOnly: readOnly)
    }

    func testSameMeetingOnTwoCalendarsShowsOnce() {
        let out = Event.collapsed([event("p", "personal", "stand  UP", readOnly: true), event("u", "work")])
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].id, "u", "the copy you can edit stands for both")
        XCTAssertEqual(out[0].copies?.count, 2)
    }

    func testTwoOnOneCalendarStayApart() {
        XCTAssertEqual(Event.collapsed([event("a", "personal"), event("b", "personal")]).count, 2)
    }
}

final class CaptureTests: XCTestCase {
    // A Friday.
    private let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 8))!

    func testDayAndTimeWords() {
        let items = CaptureDates.items(from: [.init(kind: "event", title: "Dentist", day: "tomorrow", time: "3pm")],
                                       sentence: "Dentist tomorrow at 3pm @work", now: now)
        XCTAssertEqual(items.map(\.title), ["Dentist"])
        XCTAssertEqual(items.first?.account, "work")
        XCTAssertEqual(items.first?.start, Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 15)))
        XCTAssertEqual(items.first?.allDay, false)
    }

    func testUndatedReminder() {
        let items = CaptureDates.items(from: [.init(kind: "reminder", title: "Call the bank")], sentence: "Call the bank", now: now)
        XCTAssertEqual(items.first?.hasDate, false)
        XCTAssertNil(items.first?.request.body["due"])
        XCTAssertEqual(items.first?.request.path, "/reminders")
    }
}

final class GotTimeTests: XCTestCase {
    override func setUp() {
        GotTime.defaults = UserDefaults(suiteName: "LumettoCoreTests")!
        GotTime.defaults.removePersistentDomain(forName: "LumettoCoreTests")
    }
    override func tearDown() { GotTime.defaults.removePersistentDomain(forName: "LumettoCoreTests") }

    func testLengthWrittenInTheTask() {
        XCTAssertEqual(GotTime.written("Sort mail (15 min)"), 15)
        XCTAssertEqual(GotTime.written("Grade 2 hours"), 120)
        XCTAssertNil(GotTime.written("Call in 2 hours"), "says when, not how long")
        XCTAssertEqual(GotTime.written("Form", notes: "(~5 min)"), 5)
    }

    func testOwnChoiceWinsAndBudgetFilters() {
        GotTime.choose(30, for: "Sort mail (15 min)")
        XCTAssertEqual(GotTime.estimate("sort  mail (15 min)", notes: nil)?.minutes, 30)
        let titles = ["Sort mail (15 min)", "Email Sam (5 min)", "Report (2 hours)", "Mystery"]
        XCTAssertEqual(titles.filter { GotTime.fits($0, notes: nil, in: 15) }, ["Email Sam (5 min)"])
    }

    func testCallsNeedOfficeHours() {
        let saturday = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 10))!
        XCTAssertFalse(GotTime.possible("Call the district", at: saturday))
        XCTAssertTrue(GotTime.possible("Water plants", at: saturday))
    }
}

final class LayoutTests: XCTestCase {
    func testOverlapsGoSideBySide() {
        let out = sideBySide([(540, 600), (570, 630), (600, 660), (700, 730)])
        XCTAssertEqual(out.map(\.column), [0, 1, 0, 0])
        XCTAssertEqual(out.map(\.columns), [2, 2, 2, 1])
        XCTAssertTrue(sideBySide([]).isEmpty)
    }

    func testStableHashIsFNV1a() {
        XCTAssertEqual(stableHash(""), 0xcbf29ce484222325)
        XCTAssertEqual(stableHash("a"), 0xaf63dc4c8601ec8c)
    }
}

/// A temporary file and a pretend Keychain: the real sign-in is never read or written.
final class SessionStoreTests: XCTestCase {
    private final class Fake: SecretStore {
        var data: Data?
        var works = true
        func read() -> Data? { data }
        func write(_ new: Data) -> Bool { if works { data = new }; return works }
        func delete() { data = nil }
    }
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent("session-\(UUID()).json")
    private var exists: Bool { FileManager.default.fileExists(atPath: file.path) }
    override func tearDown() { try? FileManager.default.removeItem(at: file) }

    func testAnOldSignInMovesToTheKeychain() throws {
        try Data(#"{"cookie":"a=1"}"#.utf8).write(to: file)
        let keychain = Fake(), store = SessionStore(keychain: keychain, file: file)
        XCTAssertEqual(store.load().cookie, "a=1")
        store.migrate()
        XCTAssertFalse(exists)
        XCTAssertEqual(store.load().cookie, "a=1")
    }

    func testTheFileStaysWhenTheKeychainRefuses() throws {
        try Data(#"{"cookie":"a=1"}"#.utf8).write(to: file)
        let keychain = Fake()
        keychain.works = false
        let store = SessionStore(keychain: keychain, file: file)
        store.migrate()
        XCTAssertTrue(exists)
        XCTAssertEqual(store.load().cookie, "a=1")
    }

    func testAFailedWriteDoesNotLeaveTheOldOneBehind() {
        let keychain = Fake(), store = SessionStore(keychain: keychain, file: file)
        store.save(Credentials(cookie: "old"))
        XCTAssertFalse(exists)
        keychain.works = false
        store.save(Credentials(cookie: "new"))
        XCTAssertNil(keychain.data)
        XCTAssertEqual(store.load().cookie, "new")
    }

    func testWithoutAKeychainTheFileIsPrivateAndForgettable() throws {
        let store = SessionStore(keychain: nil, file: file)
        store.save(Credentials(token: "lm_x"))
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        store.save(Credentials())
        XCTAssertFalse(exists)
    }

    func testServerAddresses() {
        XCTAssertEqual(ServerAddress.url("desk.example.com/path?q=1")?.absoluteString, "https://desk.example.com")
        XCTAssertEqual(ServerAddress.url("http://100.101.1.2:8000")?.absoluteString, "http://100.101.1.2:8000")
        XCTAssertNotNil(ServerAddress.url("http://arduino.local:8000"))
        XCTAssertNil(ServerAddress.url("http://desk.example.com"), "no plain http over the internet")
        XCTAssertNil(ServerAddress.url("http://10.evil.example.com"))
        XCTAssertNil(ServerAddress.url("https://user:pw@desk.example.com"))
        XCTAssertNil(ServerAddress.url(""))
        XCTAssertEqual(Credentials(server: "http://desk.example.com").serverURL, ServerAddress.usual)
    }

    func testSigningARequest() {
        var request = URLRequest(url: ServerAddress.usual)
        Credentials(cookie: "a=1", token: "lm_x").sign(&request)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "a=1")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer lm_x")

        // Service Token requires both Client ID and Client Secret, and omits Cookie when active.
        XCTAssertFalse(Credentials(cfAccessClientId: "id.access").hasCFAccessServiceToken)
        XCTAssertFalse(Credentials(cfAccessClientSecret: "secret").hasCFAccessServiceToken)
        let cfCreds = Credentials(cookie: "stale=1", token: "lm_y", cfAccessClientId: "id.access", cfAccessClientSecret: "sec123")
        XCTAssertTrue(cfCreds.hasCFAccessServiceToken)
        var cfRequest = URLRequest(url: URL(string: "https://desk.example.com/api/v1/overview")!)
        cfCreds.sign(&cfRequest)
        XCTAssertEqual(cfRequest.value(forHTTPHeaderField: "CF-Access-Client-Id"), "id.access")
        XCTAssertEqual(cfRequest.value(forHTTPHeaderField: "CF-Access-Client-Secret"), "sec123")
        XCTAssertEqual(cfRequest.value(forHTTPHeaderField: "Authorization"), "Bearer lm_y")
        XCTAssertNil(cfRequest.value(forHTTPHeaderField: "Cookie"))

        // Backward-compatible decoding of legacy JSON and round-trip encoding with CF fields.
        let legacy = try? JSONDecoder().decode(Credentials.self, from: Data(#"{"cookie":"a=1","token":"lm_x"}"#.utf8))
        XCTAssertEqual(legacy?.cookie, "a=1")
        XCTAssertNil(legacy?.cfAccessClientId)
        XCTAssertNil(legacy?.cfAccessClientSecret)
        let roundTrip = (try? JSONEncoder().encode(cfCreds)).flatMap { try? JSONDecoder().decode(Credentials.self, from: $0) }
        XCTAssertEqual(roundTrip, cfCreds)

        // Cross-origin redirects strip sensitive headers; same-host redirects keep them.
        var sameHost = cfRequest
        sameHost.url = URL(string: "https://desk.example.com/api/v1/other")!
        let kept = Credentials.strippedCrossOriginRedirect(sameHost, originalHost: "desk.example.com")
        XCTAssertEqual(kept.value(forHTTPHeaderField: "CF-Access-Client-Id"), "id.access")
        XCTAssertEqual(kept.value(forHTTPHeaderField: "CF-Access-Client-Secret"), "sec123")
        XCTAssertEqual(kept.value(forHTTPHeaderField: "Authorization"), "Bearer lm_y")

        var crossHost = cfRequest
        crossHost.url = URL(string: "https://login.cloudflareaccess.com/cdn-cgi/access/login")!
        let stripped = Credentials.strippedCrossOriginRedirect(crossHost, originalHost: "desk.example.com")
        XCTAssertNil(stripped.value(forHTTPHeaderField: "CF-Access-Client-Id"))
        XCTAssertNil(stripped.value(forHTTPHeaderField: "CF-Access-Client-Secret"))
        XCTAssertNil(stripped.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(stripped.value(forHTTPHeaderField: "Cookie"))
    }
}

final class MeetingTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    private let now = ISO8601DateFormatter().date(from: "2026-03-10T12:00:00Z")!

    private func event(_ id: String, _ start: String, _ end: String, type: String? = nil) -> Event {
        Event(id: id, account: "work", start: start, end: end, eventType: type)
    }

    func testNextMeetingSkipsOverAndOutOfOfficeAndOtherDays() {
        let events = [
            event("over", "2026-03-10T10:00:00Z", "2026-03-10T11:00:00Z"),
            event("ooo", "2026-03-10T11:00:00Z", "2026-03-10T18:00:00Z", type: "outOfOffice"),
            event("later", "2026-03-10T15:00:00Z", "2026-03-10T16:00:00Z"),
            event("soon", "2026-03-10T12:20:00Z", "2026-03-10T13:00:00Z"),
            event("tomorrow", "2026-03-11T08:00:00Z", "2026-03-11T09:00:00Z"),
        ]
        XCTAssertEqual(events.nextMeeting(after: now, calendar: calendar)?.id, "soon")
        XCTAssertEqual(events.imminentMeeting(at: now, calendar: calendar)?.id, "soon")
        XCTAssertNil([events[2]].imminentMeeting(at: now, calendar: calendar))
        XCTAssertNil([events[4]].nextMeeting(after: now, calendar: calendar))
    }

    func testDueByTodayKeepsOpenOverdueAndTodayOldestFirst() {
        func task(_ id: String, _ due: String?, done: Bool = false) -> TaskItem {
            .reminder(Reminder(id: id, listId: "l", listTitle: "L", title: id, notes: nil, due: due,
                               allDay: false, flagged: false, completed: done, recurrence: nil))
        }
        let tasks = [task("today", "2026-03-10T17:00:00Z"), task("old", "2026-03-01T09:00:00Z"),
                     task("done", "2026-03-09T09:00:00Z", done: true), task("next", "2026-03-11T09:00:00Z"),
                     task("undated", nil)]
        XCTAssertEqual(tasks.dueByToday(now, calendar: calendar).map(\.title), ["old", "today"])
    }
}

final class CarPlayCoreTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    private let now = ISO8601DateFormatter().date(from: "2026-03-10T12:00:00Z")!

    func testPrefsShowTitlesWhenLockedDefaultsFalseAndRoundTrips() throws {
        let legacy = Data(#"{"hidden":[],"hiddenLists":[],"calendarColors":{},"originalColors":{},"useICloud":false}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(Shared.Prefs.self, from: legacy)
        XCTAssertNil(decodedLegacy.showTitlesWhenLocked)
        XCTAssertFalse(decodedLegacy.showsTitlesWhenLocked)

        let enabled = Shared.Prefs(showTitlesWhenLocked: true)
        let roundTripped = try JSONDecoder().decode(Shared.Prefs.self, from: JSONEncoder().encode(enabled))
        XCTAssertTrue(roundTripped.showsTitlesWhenLocked)
    }

    #if os(iOS)
    func testMeetingActivityContentStateBackwardCompatibleDecoding() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let legacy = Data(#"{"title":"Sync","start":"2026-03-10T12:00:00Z","end":"2026-03-10T12:30:00Z"}"#.utf8)
        let decodedLegacy = try decoder.decode(MeetingActivityAttributes.ContentState.self, from: legacy)
        XCTAssertNil(decodedLegacy.location)
        XCTAssertNil(decodedLegacy.showTitleWhenLocked)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let state = MeetingActivityAttributes.ContentState(
            title: "Client Review",
            start: now,
            end: now.addingTimeInterval(1800),
            join: nil,
            location: "120 Market St",
            showTitleWhenLocked: true
        )
        let roundTripped = try decoder.decode(MeetingActivityAttributes.ContentState.self, from: encoder.encode(state))
        XCTAssertEqual(roundTripped.location, "120 Market St")
        XCTAssertEqual(roundTripped.showTitleWhenLocked, true)
    }
    #endif

    func testPhysicalAndShortLocationStripURLsAndVirtualLabels() {
        XCTAssertEqual(Event(id: "1", location: "120 Market St, San Francisco, CA").physicalLocation, "120 Market St, San Francisco, CA")
        XCTAssertEqual(Event(id: "1", location: "120 Market St, San Francisco, CA").shortLocation, "120 Market St")
        XCTAssertEqual(Event(id: "2", location: "Studio B (https://zoom.us/j/12345)").physicalLocation, "Studio B")
        XCTAssertEqual(Event(id: "8", location: "120 Market St (Suite 400)").physicalLocation, "120 Market St (Suite 400)")
        XCTAssertEqual(Event(id: "9", location: "Building A [Floor 2]").physicalLocation, "Building A [Floor 2]")
        XCTAssertEqual(Event(id: "10", location: "Room 4B (https://acme.webex.com/meet/jdoe)").physicalLocation, "Room 4B")
        XCTAssertEqual(Event(id: "11", location: "https://zoom.us/j/12345, 120 Market St").physicalLocation, "120 Market St")
        XCTAssertNil(Event(id: "3", location: "https://meet.google.com/abc-defg-hij").physicalLocation)
        XCTAssertNil(Event(id: "4", location: "Zoom").physicalLocation)
        XCTAssertNil(Event(id: "5", location: "Google Meet").physicalLocation)
        XCTAssertNil(Event(id: "6", location: "Microsoft Teams").physicalLocation)
        XCTAssertNil(Event(id: "12", location: "Microsoft Teams Meeting").physicalLocation)
        XCTAssertNil(Event(id: "13", location: "Webex").physicalLocation)
        XCTAssertNil(Event(id: "14", location: "FaceTime").physicalLocation)
        XCTAssertNil(Event(id: "15", location: "meet.google.com/abc-defg-hij").physicalLocation)
        XCTAssertNil(Event(id: "7", location: "   ").physicalLocation)
    }

    func testUpcomingMeetingsNextNavigableAndCommuteBrief() {
        let events = [
            Event(id: "online", account: "work", summary: "Standup", location: "https://meet.google.com/aaa-bbbb-ccc", start: "2026-03-10T11:45:00Z", end: "2026-03-10T12:15:00Z"),
            Event(id: "office", account: "work", summary: "Design Review", location: "120 Market St, Suite 400", start: "2026-03-10T13:00:00Z", end: "2026-03-10T14:00:00Z"),
            Event(id: "coffee", account: "personal", summary: "Coffee", start: "2026-03-10T15:00:00Z", end: "2026-03-10T15:30:00Z"),
            Event(id: "fourth", account: "work", summary: "Retro", start: "2026-03-10T16:00:00Z", end: "2026-03-10T17:00:00Z"),
        ]
        XCTAssertEqual(events.upcomingMeetings(after: now, limit: 3, calendar: calendar).map(\.id), ["online", "office", "coffee"])
        XCTAssertEqual(events.nextNavigableMeeting(after: now, calendar: calendar)?.id, "office")

        XCTAssertEqual(CommuteBrief.deterministic(events: [], now: now, calendar: calendar), "Your calendar is clear for the rest of today.")
        let brief = CommuteBrief.deterministic(events: events, now: now, calendar: calendar)
        XCTAssertTrue(brief.contains("Now: Standup"))
        XCTAssertTrue(brief.contains("online"))
        XCTAssertTrue(brief.contains("Design Review at 120 Market St"))
        XCTAssertFalse(brief.contains("Retro"))
    }

    func testOpenHourScrollHour() {
        let afternoon = ISO8601DateFormatter().date(from: "2026-03-10T14:30:00Z")!
        let justAfterMidnight = ISO8601DateFormatter().date(from: "2026-03-10T00:15:00Z")!
        let earlyMorning = ISO8601DateFormatter().date(from: "2026-03-10T06:10:00Z")!
        let lateNight = ISO8601DateFormatter().date(from: "2026-03-10T23:45:00Z")!

        XCTAssertEqual(OpenHour.scrollHour(7, first: 6, last: 23, now: afternoon, calendar: calendar), 7)
        XCTAssertEqual(OpenHour.scrollHour(2, first: 6, last: 23, now: afternoon, calendar: calendar), 6)
        XCTAssertEqual(OpenHour.scrollHour(23, first: 6, last: 23, now: afternoon, calendar: calendar), 22)

        XCTAssertEqual(OpenHour.scrollHour(OpenHour.currentTime, first: 6, last: 23, now: afternoon, calendar: calendar), 13)
        XCTAssertEqual(OpenHour.scrollHour(OpenHour.currentTime, first: 0, last: 24, now: justAfterMidnight, calendar: calendar), 0)
        XCTAssertEqual(OpenHour.scrollHour(OpenHour.currentTime, first: 6, last: 23, now: earlyMorning, calendar: calendar), 6)
        XCTAssertEqual(OpenHour.scrollHour(OpenHour.currentTime, first: 6, last: 23, now: lateNight, calendar: calendar), 22)
    }

    func testEventAlertAllowedRespectsMutedCalendarsAndCollapsedCopies() {
        let primary = Event(id: "1", account: "work", calendarId: "primary", summary: "1:1")
        let team = Event(id: "2", account: "work", calendarId: "team", summary: "All Hands")
        let fallback = Event(id: "3", summary: "Default Calendar Event")
        var collapsed = primary
        collapsed.copies = [primary, team]

        XCTAssertTrue(primary.isAlertAllowed(mutedCalendarKeys: []))
        XCTAssertTrue(team.isAlertAllowed(mutedCalendarKeys: []))
        XCTAssertTrue(fallback.isAlertAllowed(mutedCalendarKeys: []))

        let mutedTeam: Set<String> = [Event.calendarKey("work", "team")]
        XCTAssertFalse(team.isAlertAllowed(mutedCalendarKeys: mutedTeam))
        XCTAssertTrue(primary.isAlertAllowed(mutedCalendarKeys: mutedTeam))
        XCTAssertTrue(collapsed.isAlertAllowed(mutedCalendarKeys: mutedTeam))

        let mutedBoth: Set<String> = [Event.calendarKey("work", "team"), Event.calendarKey("work", "primary")]
        XCTAssertFalse(collapsed.isAlertAllowed(mutedCalendarKeys: mutedBoth))

        let mutedFallback: Set<String> = ["cal:personal:primary"]
        XCTAssertFalse(fallback.isAlertAllowed(mutedCalendarKeys: mutedFallback))
    }

    func testEventAlertAllowedRespectsHiddenCalendarsAndCollapsedCopies() {
        let primary = Event(id: "1", account: "work", calendarId: "primary", summary: "1:1")
        let hidden = Event(id: "2", account: "work", calendarId: "hidden", summary: "Hidden Event")
        let visibleMuted = Event(id: "3", account: "work", calendarId: "muted", summary: "Muted Event")

        let isVisible: (String?, String?) -> Bool = { account, calendarId in
            !(account == "work" && calendarId == "hidden")
        }

        // Hidden calendar returns false even when mutedCalendarKeys is empty.
        XCTAssertFalse(hidden.isAlertAllowed(mutedCalendarKeys: [], isCalendarVisible: isVisible))
        // Visible unmuted calendar returns true.
        XCTAssertTrue(primary.isAlertAllowed(mutedCalendarKeys: [], isCalendarVisible: isVisible))

        var hiddenAndVisibleUnmuted = hidden
        hiddenAndVisibleUnmuted.copies = [hidden, primary]
        XCTAssertTrue(hiddenAndVisibleUnmuted.isAlertAllowed(mutedCalendarKeys: [], isCalendarVisible: isVisible))

        var hiddenAndVisibleMuted = hidden
        hiddenAndVisibleMuted.copies = [hidden, visibleMuted]
        let mutedSet: Set<String> = [Event.calendarKey("work", "muted")]
        XCTAssertFalse(hiddenAndVisibleMuted.isAlertAllowed(mutedCalendarKeys: mutedSet, isCalendarVisible: isVisible))

        var allHidden = hidden
        allHidden.copies = [hidden, Event(id: "4", account: "work", calendarId: "hidden", summary: "Hidden Copy")]
        XCTAssertFalse(allHidden.isAlertAllowed(mutedCalendarKeys: [], isCalendarVisible: isVisible))
    }

    func testLampFocusWindowContainsEventsTasksAndClampsMinutes() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let baseNow = ISO8601DateFormatter().date(from: "2026-03-10T14:00:00Z")!

        let pastEvent = Event(id: "p", summary: "Past", start: "2026-03-10T12:00:00Z", end: "2026-03-10T14:00:00Z")
        let activeEvent = Event(id: "a", summary: "Now", start: "2026-03-10T13:30:00Z", end: "2026-03-10T14:30:00Z")
        let soonEvent = Event(id: "s", summary: "Soon", start: "2026-03-10T16:30:00Z", end: "2026-03-10T17:30:00Z")
        let farEvent = Event(id: "f", summary: "Later", start: "2026-03-10T17:00:00Z", end: "2026-03-10T18:00:00Z")
        let allDayToday = Event(id: "d", summary: "All Day", start: "2026-03-10", end: "2026-03-11", allDay: true)
        let allDayTomorrow = Event(id: "dt", summary: "All Day Tomorrow", start: "2026-03-11", end: "2026-03-12", allDay: true)

        XCTAssertFalse(LampFocusWindow.contains(event: pastEvent, now: baseNow, calendar: calendar))
        XCTAssertTrue(LampFocusWindow.contains(event: activeEvent, now: baseNow, calendar: calendar))
        XCTAssertTrue(LampFocusWindow.contains(event: soonEvent, now: baseNow, calendar: calendar))
        XCTAssertFalse(LampFocusWindow.contains(event: farEvent, now: baseNow, calendar: calendar))
        XCTAssertFalse(LampFocusWindow.contains(event: allDayToday, now: baseNow, calendar: calendar))
        XCTAssertFalse(LampFocusWindow.contains(event: allDayTomorrow, now: baseNow, calendar: calendar))

        let overdue = baseNow.addingTimeInterval(-3600)
        let inTwoHours = baseNow.addingTimeInterval(2 * 3600)
        let tomorrow = baseNow.addingTimeInterval(24 * 3600)
        XCTAssertTrue(LampFocusWindow.contains(taskDue: overdue, allDay: false, done: false, now: baseNow, calendar: calendar))
        XCTAssertTrue(LampFocusWindow.contains(taskDue: inTwoHours, allDay: false, done: false, now: baseNow, calendar: calendar))
        XCTAssertFalse(LampFocusWindow.contains(taskDue: inTwoHours, allDay: false, done: true, now: baseNow, calendar: calendar))
        XCTAssertFalse(LampFocusWindow.contains(taskDue: tomorrow, allDay: false, done: false, now: baseNow, calendar: calendar))
        XCTAssertFalse(LampFocusWindow.contains(taskDue: nil, allDay: false, done: false, now: baseNow, calendar: calendar))

        let otherDay = calendar.date(byAdding: .day, value: 1, to: baseNow)!
        XCTAssertNil(LampFocusWindow.minuteRange(on: otherDay, now: baseNow, firstHour: 6, lastHour: 23, calendar: calendar))
        XCTAssertEqual(
            LampFocusWindow.minuteRange(on: baseNow, now: baseNow, firstHour: 6, lastHour: 23, calendar: calendar),
            (13 * 60 + 45)...(17 * 60)
        )
        let earlyNow = ISO8601DateFormatter().date(from: "2026-03-10T06:05:00Z")!
        XCTAssertEqual(
            LampFocusWindow.minuteRange(on: earlyNow, now: earlyNow, firstHour: 6, lastHour: 23, calendar: calendar),
            (6 * 60)...(9 * 60 + 5)
        )
        let lateNow = ISO8601DateFormatter().date(from: "2026-03-10T22:00:00Z")!
        XCTAssertEqual(
            LampFocusWindow.minuteRange(on: lateNow, now: lateNow, firstHour: 6, lastHour: 23, calendar: calendar),
            (21 * 60 + 45)...(23 * 60)
        )
    }

    func testWhatsNewGatingAndReleaseNotesEntries() {
        XCTAssertFalse(ReleaseNotes.entries.isEmpty)
        let sample = [
            ReleaseEntry(id: "b16", displayVersion: "1.0 (16)", build: 16, tag: "v1.0-b16", date: "2026-12-29", fixed: ["Bugfix"]),
            ReleaseEntry(
                id: "b15",
                displayVersion: "1.0 (15)",
                build: 15,
                tag: "v1.0-b15",
                date: "2026-12-28",
                headline: "Highlights",
                highlights: [ReleaseHighlight(id: "15-0", icon: "sparkles", title: "New", summary: "Summary")]
            ),
        ]
        // Fresh install never shows splash
        XCTAssertNil(ReleaseNotes.shouldPresentWhatsNew(currentBuild: 16, lastSeenBuild: 0, isFreshInstall: true, entries: sample))
        // Upgrade from build 14 shows build 15 (skips highlight-less 16)
        XCTAssertEqual(ReleaseNotes.shouldPresentWhatsNew(currentBuild: 16, lastSeenBuild: 14, isFreshInstall: false, entries: sample)?.build, 15)
        // Already seen build 15 stays quiet
        XCTAssertNil(ReleaseNotes.shouldPresentWhatsNew(currentBuild: 16, lastSeenBuild: 15, isFreshInstall: false, entries: sample))
    }

    func testCaptureItemRequestIncludesCalendarIDWhenSet() {
        var item = CaptureItem(kind: .event, title: "Planning", start: now, account: "icloud")
        XCTAssertNil(item.request.body["calendarId"])
        item.calendarID = "cal-123"
        XCTAssertEqual(item.request.body["calendarId"] as? String, "cal-123")
        item.calendarID = ""
        XCTAssertNil(item.request.body["calendarId"])
    }

    func testEventAccessibilitySummary() {
        let timed = Event(
            id: "a1",
            calendarName: "Work",
            summary: "Design Sync",
            location: "https://meet.google.com/abc-defg-hij",
            start: "2026-03-10T14:00:00Z",
            end: "2026-03-10T14:30:00Z",
            readOnly: true,
            myResponse: "tentative"
        )
        let spoken = timed.accessibilitySummary { _ in "2:00 PM" }
        XCTAssertTrue(spoken.contains("Design Sync"))
        XCTAssertTrue(spoken.contains("2:00 PM to 2:00 PM"))
        XCTAssertTrue(spoken.contains("Work"))
        XCTAssertTrue(spoken.contains("maybe"))
        XCTAssertTrue(spoken.contains("video call"))
        XCTAssertTrue(spoken.contains("read only"))

        let allDay = Event(id: "a2", summary: nil, allDay: true, eventType: "outOfOffice")
        let allDaySpoken = allDay.accessibilitySummary()
        XCTAssertTrue(allDaySpoken.contains("Untitled event"))
        XCTAssertTrue(allDaySpoken.contains("All day"))
        XCTAssertTrue(allDaySpoken.contains("out of office"))
    }

    func testTrelloCalendarFilterNormalizationAndDeduplication() {
        XCTAssertEqual(TrelloCalendarFilter.normalizedTitle("  Write   Report (1/2)  "), "write report")
        XCTAssertEqual(TrelloCalendarFilter.normalizedTitle("Ship v1.0"), "ship v1.0")
        XCTAssertEqual(TrelloCalendarFilter.normalizedTitle(nil), "")

        let cal = Calendar(identifier: .gregorian)
        let due = ISO8601DateFormatter().date(from: "2026-12-29T15:00:00Z")!
        let card = Card(id: "cardABC", name: "Draft Newsletter", due: "2026-12-29T15:00:00Z")

        // Matches via Timeblock link (including inside collapsed event copies)
        let copy = Event(id: "ev-work", account: "work", summary: "Focus Block", start: "2026-12-29T14:00:00Z", end: "2026-12-29T15:00:00Z")
        var collapsed = Event(id: "ev-personal", account: "personal", summary: "Focus Block", start: "2026-12-29T14:00:00Z", end: "2026-12-29T15:00:00Z")
        collapsed.copies = [collapsed, copy]
        let tb = Timeblock(eventKey: "event:work:ev-work", cardId: "cardABC")
        XCTAssertTrue(TrelloCalendarFilter.isRepresentedByEvent(card: card, due: due, visibleEvents: [collapsed], timeblocks: [tb], calendar: cal))

        // Matches via description marker
        let markerEv = Event(
            id: "ev-desc",
            account: "personal",
            summary: "Afternoon Block",
            description: "Lumetto time-block linked to Trello card cardabc",
            start: "2026-12-29T16:00:00Z",
            end: "2026-12-29T17:00:00Z"
        )
        XCTAssertTrue(TrelloCalendarFilter.isRepresentedByEvent(card: card, due: due, visibleEvents: [markerEv], timeblocks: [], calendar: cal))

        // Matches via normalized event summary including chunk suffix
        let chunkEv = Event(
            id: "ev-title",
            account: "work",
            summary: "  draft  newsletter (2/3) ",
            start: "2026-12-29T13:00:00Z",
            end: "2026-12-29T14:00:00Z"
        )
        XCTAssertTrue(TrelloCalendarFilter.isRepresentedByEvent(card: card, due: due, visibleEvents: [chunkEv], timeblocks: [], calendar: cal))

        // Does NOT match on a different day
        let otherDayEv = Event(
            id: "ev-other-day",
            account: "work",
            summary: "Draft Newsletter",
            start: "2026-12-30T15:00:00Z",
            end: "2026-12-30T16:00:00Z"
        )
        XCTAssertFalse(TrelloCalendarFilter.isRepresentedByEvent(card: card, due: due, visibleEvents: [otherDayEv], timeblocks: [], calendar: cal))

        // Does NOT match declined or hidden preview events
        let declinedEv = Event(
            id: "ev-declined",
            account: "work",
            summary: "Draft Newsletter",
            start: "2026-12-29T15:00:00Z",
            end: "2026-12-29T16:00:00Z",
            myResponse: "declined"
        )
        var hiddenEv = Event(
            id: "ev-hidden",
            account: "work",
            summary: "Draft Newsletter",
            start: "2026-12-29T15:00:00Z",
            end: "2026-12-29T16:00:00Z"
        )
        hiddenEv.isHiddenPreview = true
        XCTAssertFalse(TrelloCalendarFilter.isRepresentedByEvent(card: card, due: due, visibleEvents: [declinedEv, hiddenEv], timeblocks: [], calendar: cal))

        // Does NOT match unrelated events
        let unrelatedEv = Event(
            id: "ev-unrelated",
            account: "work",
            summary: "1:1 with Manager",
            start: "2026-12-29T15:00:00Z",
            end: "2026-12-29T15:30:00Z"
        )
        XCTAssertFalse(TrelloCalendarFilter.isRepresentedByEvent(card: card, due: due, visibleEvents: [unrelatedEv], timeblocks: [], calendar: cal))
    }

    func testOrganizeApplyPartitionAndWorkHours() {
        let fmt = ISO8601DateFormatter()
        let t1 = fmt.date(from: "2026-12-29T14:00:00Z")!
        let t2 = fmt.date(from: "2026-12-29T16:00:00Z")!
        let t3 = fmt.date(from: "2026-12-29T17:00:00Z")!
        let items = [
            OrganizeApplyItem(source: "trello", taskId: "card-1", title: "Spec (2/2)", start: t2, end: t3, startRaw: "2026-12-29T16:00:00Z", endRaw: "2026-12-29T17:00:00Z"),
            OrganizeApplyItem(source: "trello", taskId: "card-1", title: "Spec (1/2)", start: t1, end: t2, startRaw: "2026-12-29T14:00:00Z", endRaw: "2026-12-29T16:00:00Z"),
            OrganizeApplyItem(source: "trello", taskId: "   ", title: "Orphan Trello Card", start: t1, end: t2, startRaw: "2026-12-29T14:00:00Z", endRaw: "2026-12-29T16:00:00Z"),
            OrganizeApplyItem(source: nil, taskId: nil, title: "Default Source Card", start: t1, end: t2, startRaw: "2026-12-29T14:00:00Z", endRaw: "2026-12-29T16:00:00Z"),
            OrganizeApplyItem(source: "reminder", taskId: "rem-1", title: "Call Dentist", start: t2, end: t3, startRaw: "2026-12-29T16:00:00Z", endRaw: "2026-12-29T17:00:00Z"),
        ]
        let partition = OrganizeApplyPartition.split(items)
        XCTAssertEqual(partition.trelloUpdates, [TrelloDueTarget(cardId: "card-1", start: t1, startRaw: "2026-12-29T14:00:00Z")])
        XCTAssertEqual(partition.missingTrelloCardTitles, ["Orphan Trello Card", "Default Source Card"])
        XCTAssertEqual(partition.eventBlocks.map(\.title), ["Call Dentist"])

        XCTAssertEqual(OrganizeWorkHours.defaultStart, 9)
        XCTAssertEqual(OrganizeWorkHours.defaultEnd, 16)
        XCTAssertEqual(OrganizeWorkHours.clamped(start: 9, end: 16).start, 9)
        XCTAssertEqual(OrganizeWorkHours.clamped(start: 9, end: 16).end, 16)
        XCTAssertEqual(OrganizeWorkHours.clamped(start: 2, end: 25).start, 5)
        XCTAssertEqual(OrganizeWorkHours.clamped(start: 2, end: 25).end, 22)
        XCTAssertEqual(OrganizeWorkHours.clamped(start: 16, end: 12).start, 16)
        XCTAssertEqual(OrganizeWorkHours.clamped(start: 16, end: 12).end, 17)
    }

    func testFocusTimePlannerWorkdayClustersAndThreshold() {
        let tz = TimeZone(identifier: "America/Chicago")!
        let fmt = ISO8601DateFormatter()
        // Wed 2026-12-30
        let wed = fmt.date(from: "2026-12-30T15:00:00Z")!
        // Sat 2027-01-02
        let sat = fmt.date(from: "2027-01-02T15:00:00Z")!

        let aStart = fmt.date(from: "2026-12-30T15:00:00Z")! // 9:00 AM CT
        let aEnd = fmt.date(from: "2026-12-30T15:45:00Z")!   // 9:45 AM CT
        let bStart = fmt.date(from: "2026-12-30T15:55:00Z")! // 9:55 AM CT (10m gap)
        let bEnd = fmt.date(from: "2026-12-30T16:40:00Z")!   // 10:40 AM CT
        let cStart = fmt.date(from: "2026-12-30T18:00:00Z")! // 12:00 PM CT (80m gap)
        let cEnd = fmt.date(from: "2026-12-30T18:45:00Z")!   // 12:45 PM CT
        let dStart = fmt.date(from: "2026-12-30T19:00:00Z")! // 1:00 PM CT (15m gap)
        let dEnd = fmt.date(from: "2026-12-30T19:45:00Z")!   // 1:45 PM CT

        let twoTasks = [
            OrganizeApplyItem(source: "trello", taskId: "1", title: "Spec", start: aStart, end: aEnd, startRaw: "2026-12-30T15:00:00Z", endRaw: "2026-12-30T15:45:00Z"),
            OrganizeApplyItem(source: "reminder", taskId: "2", title: "Slides", start: bStart, end: bEnd, startRaw: "2026-12-30T15:55:00Z", endRaw: "2026-12-30T16:40:00Z"),
        ]
        // Single cluster of 2 tasks totaling 90m task time -> 1 Focus Time block 9:00–10:40.
        let oneFocus = FocusTimePlanner.plan(items: twoTasks, targetDate: wed, timeZone: tz)
        XCTAssertEqual(oneFocus.count, 1)
        XCTAssertEqual(oneFocus[0].title, "Focus Time")
        XCTAssertEqual(oneFocus[0].start, aStart)
        XCTAssertEqual(oneFocus[0].end, bEnd)
        XCTAssertEqual(oneFocus[0].taskCount, 2)

        // Two separated qualifying clusters -> 2 Focus Time blocks.
        let fourTasks = twoTasks + [
            OrganizeApplyItem(source: "trello", taskId: "3", title: "Review", start: cStart, end: cEnd, startRaw: "2026-12-30T18:00:00Z", endRaw: "2026-12-30T18:45:00Z"),
            OrganizeApplyItem(source: "trello", taskId: "4", title: "Memo", start: dStart, end: dEnd, startRaw: "2026-12-30T19:00:00Z", endRaw: "2026-12-30T19:45:00Z"),
        ]
        let twoFocus = FocusTimePlanner.plan(items: fourTasks, targetDate: wed, timeZone: tz)
        XCTAssertEqual(twoFocus.count, 2)
        XCTAssertEqual(twoFocus[0].start, aStart)
        XCTAssertEqual(twoFocus[1].start, cStart)

        // Single task -> 0 Focus Time blocks.
        XCTAssertTrue(FocusTimePlanner.plan(items: [twoTasks[0]], targetDate: wed, timeZone: tz).isEmpty)

        // Weekend -> 0 Focus Time blocks.
        XCTAssertTrue(FocusTimePlanner.plan(items: twoTasks, targetDate: sat, timeZone: tz).isEmpty)

        // All-day Out of Office -> 0 Focus Time blocks.
        let ooo = Event(id: "ooo-1", account: "work", calendarId: "primary", summary: "Out of Office",
                        start: "2026-12-30", end: "2026-12-31", allDay: true, eventType: "outOfOffice")
        XCTAssertTrue(FocusTimePlanner.plan(items: twoTasks, targetDate: wed, existingEvents: [ooo], timeZone: tz).isEmpty)

        // Existing overlapping Focus Time event -> skipped to avoid duplicates.
        let existingFocus = Event(id: "f-1", account: "work", calendarId: "primary", summary: "Focus Time",
                                  start: "2026-12-30T15:30:00Z", end: "2026-12-30T16:30:00Z", allDay: false)
        XCTAssertTrue(FocusTimePlanner.plan(
            items: twoTasks, targetDate: wed, existingEvents: [existingFocus],
            targetCalendarAccount: "work", targetCalendarId: "primary", timeZone: tz
        ).isEmpty)
    }

    func testLumettoSearchMatchingSortingAndDeduplication() {
        let now = ISO8601DateFormatter().date(from: "2026-12-30T12:00:00Z")!
        let pastRecent = ISO8601DateFormatter().date(from: "2026-12-28T12:00:00Z")!
        let pastOld = ISO8601DateFormatter().date(from: "2026-11-01T12:00:00Z")!
        let upcomingSoon = ISO8601DateFormatter().date(from: "2027-01-02T12:00:00Z")!
        let upcomingLater = ISO8601DateFormatter().date(from: "2027-01-15T12:00:00Z")!

        let ev = Event(
            id: "ev-1",
            account: "work",
            calendarId: "primary",
            summary: "Kaltura Workflow",
            location: "Room 204",
            description: "Field experience video setup",
            start: ISO8601DateFormatter().string(from: upcomingSoon),
            end: ISO8601DateFormatter().string(from: upcomingSoon.addingTimeInterval(3600)),
            attendees: [EventPerson(name: "Melissa Falldin", email: "melissa@umn.edu")]
        )
        XCTAssertTrue(LumettoSearch.matches(query: "kaltura melissa", fields: LumettoSearch.eventFields(ev)))
        XCTAssertTrue(LumettoSearch.matches(query: "204 experience", fields: LumettoSearch.eventFields(ev)))
        XCTAssertFalse(LumettoSearch.matches(query: "kaltura nonexistent", fields: LumettoSearch.eventFields(ev)))
        XCTAssertFalse(LumettoSearch.matches(query: "   ", fields: LumettoSearch.eventFields(ev)))

        let rem = Reminder(id: "r1", listId: "l1", listTitle: "Personal", title: "Buy gifts", notes: "Check bookstore")
        XCTAssertTrue(LumettoSearch.matches(query: "bookstore gifts", fields: LumettoSearch.reminderFields(rem)))

        let card = Card(
            id: "c1", name: "Spring launch", desc: "Prepare slides", boardName: "Work", listName: "Doing",
            checklists: [Checklist(id: "cl1", name: "QA", items: [CheckItem(id: "ci1", name: "Verify captions", complete: false)])]
        )
        XCTAssertTrue(LumettoSearch.matches(query: "launch captions", fields: LumettoSearch.cardFields(card)))

        let eOld = Event(id: "old", account: "work", calendarId: "p", start: ISO8601DateFormatter().string(from: pastOld))
        let eRec = Event(id: "rec", account: "work", calendarId: "p", start: ISO8601DateFormatter().string(from: pastRecent))
        let eSoon = Event(id: "soon", account: "work", calendarId: "p", start: ISO8601DateFormatter().string(from: upcomingSoon))
        let eLat = Event(id: "lat", account: "work", calendarId: "p", start: ISO8601DateFormatter().string(from: upcomingLater))
        let eDup = Event(id: "soon", account: "work", calendarId: "p", start: ISO8601DateFormatter().string(from: upcomingSoon))

        let deduped = LumettoSearch.deduplicateEvents([eOld, eSoon, eDup, eRec, eLat])
        XCTAssertEqual(deduped.count, 4)

        let sorted = LumettoSearch.sortEvents(deduped, relativeTo: now)
        XCTAssertEqual(sorted.map(\.id), ["soon", "lat", "rec", "old"])
    }

    func testGranolaMarkdownFormat() {
        let raw = """
        ---
        title: "Weekly Sync"
        date: 2026-12-29
        tags:
          - meeting-prep
        ---

        # Weekly Sync

        <!-- lumetto:granola-start -->
        ### Deep Heading
        | Owner | Task |
        | --- | --- |
        | Alex | Send deck |
        <!-- lumetto:granola-end -->

        > [!note]- Pre-meeting prep
        > - Ask about timeline


        > - Follow up next week
        """
        let formatted = GranolaMarkdown.format(raw)
        XCTAssertFalse(formatted.contains("meeting-prep"))
        XCTAssertFalse(formatted.contains("lumetto:granola-start"))
        XCTAssertFalse(formatted.contains("lumetto:granola-end"))
        XCTAssertTrue(formatted.contains("## Deep Heading"))
        XCTAssertTrue(formatted.contains("- Owner — Task"))
        XCTAssertTrue(formatted.contains("- Alex — Send deck"))
        XCTAssertTrue(formatted.contains("## Pre-meeting prep"))
        XCTAssertTrue(formatted.contains("- Ask about timeline"))
        XCTAssertTrue(formatted.contains("- Follow up next week"))
        XCTAssertFalse(formatted.contains("\n\n\n"))
    }

    func testMeetingLinksProvidersCopiesAndImminentJoin() {
        // conferenceUrl takes precedence over location/description links
        let pref = Event(
            id: "1",
            summary: "Planning",
            location: "https://meet.google.com/abc-defg-hij",
            description: "Backup https://zoom.us/j/123456",
            conferenceUrl: "https://company.webex.com/meet/alex"
        )
        XCTAssertEqual(pref.meetingURL?.absoluteString, "https://company.webex.com/meet/alex")
        XCTAssertEqual(pref.meetingProvider, "Webex")
        XCTAssertEqual(pref.meetingJoinLabel, "Join Webex")
        XCTAssertEqual(pref.meetingShortJoinLabel, "Join Webex")

        // Falls back to link inside secondary merged copy
        let primaryCopy = Event(id: "2", account: "personal", summary: "1:1")
        let secondaryCopy = Event(id: "2", account: "work", summary: "1:1", conferenceUrl: "https://zoom.us/j/987654321")
        var merged = primaryCopy
        merged.copies = [primaryCopy, secondaryCopy]
        XCTAssertEqual(merged.meetingURL?.absoluteString, "https://zoom.us/j/987654321")
        XCTAssertEqual(merged.meetingProvider, "Zoom")

        // Expanded provider extraction, HTML &amp; unescaping, and trailing punctuation trimming
        let cases: [(String, String, String)] = [
            ("Join https://meet.google.com/xyz-abcd-efg.", "https://meet.google.com/xyz-abcd-efg", "Meet"),
            ("Call: (https://zoomgov.com/j/111?pwd=a&amp;tk=b)", "https://zoomgov.com/j/111?pwd=a&tk=b", "Zoom"),
            ("https://teams.live.com/meet/99999,", "https://teams.live.com/meet/99999", "Teams"),
            ("https://teams.microsoft.com/l/meetup-join/abc;", "https://teams.microsoft.com/l/meetup-join/abc", "Teams"),
            ("https://facetime.apple.com/join#v=1&amp;p=2", "https://facetime.apple.com/join#v=1&p=2", "FaceTime"),
            ("https://meet.jit.si/lumetto-room!", "https://meet.jit.si/lumetto-room", "Jitsi"),
            ("Huddle: https://app.slack.com/huddle/T123/C456?", "https://app.slack.com/huddle/T123/C456", "Slack"),
        ]
        for (text, expectedURL, expectedProvider) in cases {
            let url = Event.meetingLink(in: text)
            XCTAssertEqual(url?.absoluteString, expectedURL, "Failed URL for \(text)")
            XCTAssertEqual(url.flatMap(Event.meetingProvider(for:)), expectedProvider, "Failed provider for \(text)")
        }

        // joinableImminentMeeting skips declined, OOO, linkless, and far-future meetings
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = DateParser.parse("2026-12-29T15:00:00Z")!
        let events = [
            Event(id: "ooo", summary: "OOO", conferenceUrl: "https://zoom.us/j/1", start: "2026-12-29T14:30:00Z", end: "2026-12-29T16:00:00Z", eventType: "outOfOffice"),
            Event(id: "declined", summary: "No", conferenceUrl: "https://zoom.us/j/2", start: "2026-12-29T15:05:00Z", end: "2026-12-29T15:30:00Z", myResponse: "declined"),
            Event(id: "nolink", summary: "Walk", start: "2026-12-29T15:02:00Z", end: "2026-12-29T15:30:00Z"),
            Event(id: "soon", summary: "Standup", conferenceUrl: "https://meet.google.com/aaa-bbbb-ccc", start: "2026-12-29T15:10:00Z", end: "2026-12-29T15:30:00Z"),
            Event(id: "later", summary: "Retro", conferenceUrl: "https://zoom.us/j/3", start: "2026-12-29T15:45:00Z", end: "2026-12-29T16:15:00Z"),
        ]
        XCTAssertEqual(events.joinableImminentMeeting(at: now, within: 15 * 60, calendar: cal)?.id, "soon")

        let inProgress = [
            Event(id: "live", summary: "Live", conferenceUrl: "https://zoom.us/j/4", start: "2026-12-29T14:45:00Z", end: "2026-12-29T15:15:00Z"),
        ] + events
        XCTAssertEqual(inProgress.joinableImminentMeeting(at: now, within: 15 * 60, calendar: cal)?.id, "live")
        XCTAssertNil([events[4]].joinableImminentMeeting(at: now, within: 15 * 60, calendar: cal))
    }

    func testRecurringEventSeriesDetectionAndDemoDeleteScope() async throws {
        let gcalExplicit = Event(id: "abc_20261229T150000Z", summary: "Standup", recurringEventId: "master-1")
        XCTAssertTrue(gcalExplicit.isInSeries)
        XCTAssertEqual(gcalExplicit.seriesEventID, "master-1")

        let gcalSuffix = Event(id: "xyz_20261229T150000Z", summary: "Sync")
        XCTAssertTrue(gcalSuffix.isInSeries)
        XCTAssertEqual(gcalSuffix.seriesEventID, "xyz")

        let gcalDateSuffix = Event(id: "holiday_20261229", summary: "Check-in")
        XCTAssertTrue(gcalDateSuffix.isInSeries)
        XCTAssertEqual(gcalDateSuffix.seriesEventID, "holiday")

        let eventKitOcc = Event(id: "EK-MASTER-UUID|1798556400", summary: "1:1")
        XCTAssertTrue(eventKitOcc.isInSeries)
        XCTAssertEqual(eventKitOcc.seriesEventID, "EK-MASTER-UUID")

        let single = Event(id: "standalone-event-1", summary: "Dentist")
        XCTAssertFalse(single.isInSeries)
        XCTAssertNil(single.seriesEventID)

        // DemoDataSource single-instance delete vs whole-series delete
        let demo = DemoDataSource()
        let start = Date.now.addingTimeInterval(-7 * 86400)
        let end = Date.now.addingTimeInterval(30 * 86400)
        let window = try await demo.fetchOverview(start: start, end: end, days: 37, force: false)
        let standups = (window.calendar?.events ?? []).filter { $0.recurringEventId == "demo-series-standup" }
        XCTAssertGreaterThanOrEqual(standups.count, 2)

        let first = standups[0]
        try await demo.deleteEvent(account: first.account ?? "work", calendarId: first.calendarId ?? "primary", id: first.id, scope: .thisEvent, seriesEventId: first.seriesEventID)
        let afterSingle = (try await demo.fetchOverview(start: start, end: end, days: 37, force: false).calendar?.events ?? [])
            .filter { $0.recurringEventId == "demo-series-standup" }
        XCTAssertEqual(afterSingle.count, standups.count - 1)

        let second = afterSingle[0]
        try await demo.deleteEvent(account: second.account ?? "work", calendarId: second.calendarId ?? "primary", id: second.id, scope: .allEvents, seriesEventId: second.seriesEventID)
        let afterSeries = (try await demo.fetchOverview(start: start, end: end, days: 37, force: false).calendar?.events ?? [])
            .filter { $0.recurringEventId == "demo-series-standup" }
        XCTAssertTrue(afterSeries.isEmpty)
    }

    func testCredentialsHasServerAuth() {
        XCTAssertFalse(Credentials().hasServerAuth)
        XCTAssertTrue(Credentials(cookie: "CF_Authorization=abc").hasServerAuth)
        XCTAssertTrue(Credentials(token: "lm_123").hasServerAuth)
        XCTAssertTrue(Credentials(cfAccessClientId: "id.access", cfAccessClientSecret: "secret").hasServerAuth)
        XCTAssertFalse(Credentials(cfAccessClientId: "id.access").hasServerAuth)
        XCTAssertFalse(Credentials(cfAccessClientSecret: "secret").hasServerAuth)
    }

    func testEventResizeMath() {
        // Bottom edge extend & shrink snapped to 15 min
        let extended = EventResizeMath.resizedRange(
            edge: .bottom, originalStartMinutes: 18 * 60, originalEndMinutes: 19 * 60,
            deltaY: 32, hourHeight: 60, minMinute: 6 * 60, maxMinute: 23 * 60
        )
        XCTAssertEqual(extended.start, 18 * 60)
        XCTAssertEqual(extended.end, 19 * 60 + 30)

        let shrunk = EventResizeMath.resizedRange(
            edge: .bottom, originalStartMinutes: 18 * 60, originalEndMinutes: 19 * 60,
            deltaY: -120, hourHeight: 60, minMinute: 6 * 60, maxMinute: 23 * 60
        )
        XCTAssertEqual(shrunk.start, 18 * 60)
        XCTAssertEqual(shrunk.end, 18 * 60 + 15)

        // Top edge extend & min-duration clamp
        let earlier = EventResizeMath.resizedRange(
            edge: .top, originalStartMinutes: 10 * 60, originalEndMinutes: 11 * 60,
            deltaY: -45, hourHeight: 60, minMinute: 6 * 60, maxMinute: 23 * 60
        )
        XCTAssertEqual(earlier.start, 9 * 60 + 15)
        XCTAssertEqual(earlier.end, 11 * 60)

        let clampedTop = EventResizeMath.resizedRange(
            edge: .top, originalStartMinutes: 10 * 60, originalEndMinutes: 11 * 60,
            deltaY: 180, hourHeight: 60, minMinute: 6 * 60, maxMinute: 23 * 60
        )
        XCTAssertEqual(clampedTop.start, 10 * 60 + 45)
        XCTAssertEqual(clampedTop.end, 11 * 60)

        // Bounds clamping
        let hitMin = EventResizeMath.resizedRange(
            edge: .top, originalStartMinutes: 6 * 60 + 15, originalEndMinutes: 7 * 60,
            deltaY: -120, hourHeight: 60, minMinute: 6 * 60, maxMinute: 23 * 60
        )
        XCTAssertEqual(hitMin.start, 6 * 60)

        let hitMax = EventResizeMath.resizedRange(
            edge: .bottom, originalStartMinutes: 22 * 60, originalEndMinutes: 22 * 60 + 30,
            deltaY: 120, hourHeight: 60, minMinute: 6 * 60, maxMinute: 23 * 60
        )
        XCTAssertEqual(hitMax.end, 23 * 60)

        // Dates helper handles midnight (24*60) and preserves untouched endpoint for multi-day events
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let day = DateParser.parse("2027-01-01T00:00:00Z")!
        let nextMidnight = DateParser.parse("2027-01-02T00:00:00Z")!
        let multiStart = DateParser.parse("2026-12-31T22:00:00Z")!
        let multiEnd = DateParser.parse("2027-01-01T14:00:00Z")!

        let midnightDates = EventResizeMath.dates(
            edge: .bottom, on: day, startMinutes: 22 * 60, endMinutes: 24 * 60,
            originalStart: DateParser.parse("2027-01-01T22:00:00Z")!,
            originalEnd: DateParser.parse("2027-01-01T23:00:00Z")!,
            calendar: cal
        )
        XCTAssertEqual(midnightDates.end, nextMidnight)

        let preservedStart = EventResizeMath.dates(
            edge: .bottom, on: day, startMinutes: 0, endMinutes: 15 * 60,
            originalStart: multiStart, originalEnd: multiEnd, calendar: cal
        )
        XCTAssertEqual(preservedStart.start, multiStart)
        XCTAssertEqual(preservedStart.end, DateParser.parse("2027-01-01T15:00:00Z")!)

        // Formatting helpers
        XCTAssertEqual(EventResizeMath.durationLabel(minutes: 15), "15m")
        XCTAssertEqual(EventResizeMath.durationLabel(minutes: 60), "1h")
        XCTAssertEqual(EventResizeMath.durationLabel(minutes: 90), "1h 30m")
        XCTAssertEqual(EventResizeMath.deltaLabel(deltaMinutes: 30), "+30m")
        XCTAssertEqual(EventResizeMath.deltaLabel(deltaMinutes: -15), "−15m")
        XCTAssertEqual(EventResizeMath.deltaLabel(deltaMinutes: 75), "+1h 15m")
        XCTAssertNil(EventResizeMath.deltaLabel(deltaMinutes: 0))
    }

    func testTrelloCalendarFilterIndexParityAndMeetingLinkFastPath() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let day1 = DateParser.parse("2027-01-05T12:00:00Z")!
        let day2 = DateParser.parse("2027-01-06T12:00:00Z")!

        let events = [
            Event(id: "e1", account: "work", summary: "Write report (1/2)", start: "2027-01-05T10:00:00Z", end: "2027-01-05T11:00:00Z"),
            Event(id: "e2", account: "personal", summary: "Focus", description: "Linked to trello card card-marker", start: "2027-01-05T13:00:00Z", end: "2027-01-06T14:00:00Z"),
            Event(id: "e3", account: "work", summary: "Linked slot", start: "2027-01-06T09:00:00Z", end: "2027-01-06T10:00:00Z"),
        ]
        let timeblocks = [Timeblock(eventKey: "event:work:e3", cardId: "card-linked")]
        let index = TrelloCalendarFilter.Index(visibleEvents: events, timeblocks: timeblocks, calendar: cal)

        XCTAssertTrue(index.isRepresented(card: Card(id: "c1", name: "Write report"), due: day1))
        XCTAssertFalse(index.isRepresented(card: Card(id: "c1", name: "Write report"), due: day2))
        XCTAssertTrue(index.isRepresented(card: Card(id: "card-marker", name: "Anything"), due: day1))
        XCTAssertTrue(index.isRepresented(card: Card(id: "card-marker", name: "Anything"), due: day2))
        XCTAssertTrue(index.isRepresented(card: Card(id: "card-linked", name: "Other"), due: day2))
        XCTAssertFalse(index.isRepresented(card: Card(id: "other", name: "Unmatched"), due: day1))

        // Fast-path meeting link rejection & HTML entity unescaping
        XCTAssertNil(Event.meetingLink(in: "Coffee at Room 214, bring notes"))
        XCTAssertEqual(
            Event.meetingLink(in: "Join https://zoom.us/j/12345?pwd=a&amp;b=c")?.absoluteString,
            "https://zoom.us/j/12345?pwd=a&b=c"
        )

        // DateParser 10-char fast path and microsecond fractional ISO
        XCTAssertNotNil(DateParser.parse("2027-01-05"))
        let frac = try! XCTUnwrap(DateParser.parse("2027-01-05T10:15:30.123456Z"))
        let whole = try! XCTUnwrap(DateParser.parse("2027-01-05T10:15:30Z"))
        XCTAssertLessThan(abs(frac.timeIntervalSince(whole)), 0.2)
    }
}

final class ColorContrastTests: XCTestCase {
    func testDarkNavyLiftedOnDarkSurface() throws {
        let input = "#0e1526"
        let adjusted = ColorContrast.adjustedHex(input, onDark: true, minContrast: 3.2)
        XCTAssertNotEqual(adjusted, input)
        let ratio = try XCTUnwrap(ColorContrast.contrastRatio(between: adjusted, and: ColorContrast.darkSurfaceHex))
        XCTAssertGreaterThanOrEqual(ratio, 3.2)
    }

    func testBrightYellowDeepenedOnPaperSurface() throws {
        let input = "#f7eb63"
        let adjusted = ColorContrast.adjustedHex(input, onDark: false, minContrast: 3.2)
        XCTAssertNotEqual(adjusted, input)
        let ratio = try XCTUnwrap(ColorContrast.contrastRatio(between: adjusted, and: ColorContrast.lightSurfaceHex))
        XCTAssertGreaterThanOrEqual(ratio, 3.2)
    }

    func testAccessibleColorsRemainUnchanged() {
        XCTAssertEqual(ColorContrast.adjustedHex("#d49a3a", onDark: true, minContrast: 3.2), "#d49a3a")
        XCTAssertEqual(ColorContrast.adjustedHex("#96620f", onDark: false, minContrast: 3.2), "#96620f")
    }

    func testBadgeTextReachesAA() throws {
        let darkInk = ColorContrast.badgeTextHex(from: "#c76565", onDark: true)
        let lightInk = ColorContrast.badgeTextHex(from: "#6ba07d", onDark: false)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(ColorContrast.contrastRatio(between: darkInk, and: ColorContrast.darkSurfaceHex)), 4.5)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(ColorContrast.contrastRatio(between: lightInk, and: ColorContrast.lightSurfaceHex)), 4.5)
    }
}
