import Foundation
import XCTest
@testable import LumettoCore

final class ICalSubscriptionTests: XCTestCase {
    private let utc = TimeZone(secondsFromGMT: 0)!

    private func date(_ y: Int, _ m: Int, _ d: Int, _ hh: Int = 0, _ mm: Int = 0, tz: TimeZone? = nil) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz ?? utc
        return cal.date(from: DateComponents(year: y, month: m, day: d, hour: hh, minute: mm))!
    }

    private func sampleSub(id: String = "sub-1", name: String = "Test Feed") -> SubscribedCalendar {
        SubscribedCalendar(id: id, name: name, url: "https://example.com/cal.ics", color: "#6ba07d")
    }

    func testBasicParsingFoldedLinesUnescapingAndVALARMIsolation() {
        let ics = """
        BEGIN:VCALENDAR\r
        VERSION:2.0\r
        X-WR-CALNAME:Team\\, Engineering\r
        BEGIN:VEVENT\r
        UID:evt-1\r
        SUMMARY:Quarterly Planning\\, Q1\r
        DESCRIPTION:Line one\\nLine two with a long folded\r
         continuation sentence.\r
        LOCATION:Room 4B\\; Building A\r
        URL:https://meet.example.com/q1\r
        DTSTART:20260401T140000Z\r
        DTEND:20260401T153000Z\r
        BEGIN:VALARM\r
        ACTION:DISPLAY\r
        SUMMARY:ALARM TITLE SHOULD BE IGNORED\r
        DESCRIPTION:ALARM DESC SHOULD BE IGNORED\r
        TRIGGER:-PT15M\r
        END:VALARM\r
        END:VEVENT\r
        END:VCALENDAR
        """

        let parsed = ICalParser.parse(
            ics,
            subscription: sampleSub(),
            windowStart: date(2026, 4, 1),
            windowEnd: date(2026, 4, 2),
            defaultTimeZone: utc
        )

        XCTAssertEqual(parsed.calendarName, "Team, Engineering")
        XCTAssertEqual(parsed.events.count, 1)
        let ev = parsed.events[0]
        XCTAssertEqual(ev.summary, "Quarterly Planning, Q1")
        XCTAssertEqual(ev.location, "Room 4B; Building A")
        XCTAssertEqual(ev.description, "Line one\nLine two with a long foldedcontinuation sentence.\n\nhttps://meet.example.com/q1")
        XCTAssertEqual(ev.account, SubscribedCalendar.accountSlug)
        XCTAssertEqual(ev.readOnly, true)
        XCTAssertEqual(ev.startDate, date(2026, 4, 1, 14, 0))
        XCTAssertEqual(ev.endDate, date(2026, 4, 1, 15, 30))
    }

    func testAllDayTimeZonesDurationAndCancelledSkipped() {
        let ics = """
        BEGIN:VCALENDAR
        VERSION:2.0
        BEGIN:VEVENT
        UID:all-day-single
        SUMMARY:Company Holiday
        DTSTART;VALUE=DATE:20260410
        END:VEVENT
        BEGIN:VEVENT
        UID:win-tz
        SUMMARY:New York Standup
        DTSTART;TZID="Eastern Standard Time":20260410T090000
        DURATION:PT45M
        END:VEVENT
        BEGIN:VEVENT
        UID:cancelled-evt
        SUMMARY:Cancelled Meeting
        STATUS:CANCELLED
        DTSTART:20260410T120000Z
        DTEND:20260410T130000Z
        END:VEVENT
        END:VCALENDAR
        """

        let parsed = ICalParser.parse(
            ics,
            subscription: sampleSub(),
            windowStart: date(2026, 4, 9),
            windowEnd: date(2026, 4, 12),
            defaultTimeZone: utc
        )

        XCTAssertEqual(parsed.events.count, 2)
        let allDay = parsed.events.first { $0.id == "all-day-single" }
        XCTAssertEqual(allDay?.allDay, true)
        XCTAssertEqual(allDay?.start, "2026-04-10")
        XCTAssertEqual(allDay?.end, "2026-04-11")

        let ny = parsed.events.first { $0.id == "win-tz" }
        let nyTZ = TimeZone(identifier: "America/New_York")!
        XCTAssertEqual(ny?.startDate, date(2026, 4, 10, 9, 0, tz: nyTZ))
        XCTAssertEqual(ny?.endDate, date(2026, 4, 10, 9, 45, tz: nyTZ))
    }

    func testRecurrenceExpansionExdateAndOverride() {
        let ics = """
        BEGIN:VCALENDAR
        VERSION:2.0
        BEGIN:VEVENT
        UID:weekly-sync
        SUMMARY:Weekly Sync
        DTSTART:20260302T100000Z
        DTEND:20260302T110000Z
        RRULE:FREQ=WEEKLY;BYDAY=MO,WE;COUNT=4
        EXDATE:20260304T100000Z
        END:VEVENT
        BEGIN:VEVENT
        UID:weekly-sync
        RECURRENCE-ID:20260309T100000Z
        SUMMARY:Weekly Sync (Moved)
        DTSTART:20260309T140000Z
        DTEND:20260309T150000Z
        END:VEVENT
        BEGIN:VEVENT
        UID:monthly-ord
        SUMMARY:Second Monday Review
        DTSTART:20260112T160000Z
        DTEND:20260112T170000Z
        RRULE:FREQ=MONTHLY;BYDAY=2MO
        END:VEVENT
        BEGIN:VEVENT
        UID:monthly-last-fri
        SUMMARY:Last Friday Retro
        DTSTART:20260130T150000Z
        DTEND:20260130T160000Z
        RRULE:FREQ=MONTHLY;BYDAY=-1FR
        END:VEVENT
        BEGIN:VEVENT
        UID:us-thanksgiving
        SUMMARY:Thanksgiving
        DTSTART;VALUE=DATE:20251127
        RRULE:FREQ=YEARLY;BYMONTH=11;BYDAY=4TH
        END:VEVENT
        END:VCALENDAR
        """

        let marchParsed = ICalParser.parse(
            ics,
            subscription: sampleSub(),
            windowStart: date(2026, 3, 1),
            windowEnd: date(2026, 4, 1),
            defaultTimeZone: utc
        )

        let weekly = marchParsed.events.filter { $0.externalID == "weekly-sync" }
        // COUNT=4 generates: Mar 2 (MO), Mar 4 (WE - EXDATE), Mar 9 (MO - overridden to 14:00), Mar 11 (WE).
        XCTAssertEqual(weekly.count, 3)
        XCTAssertEqual(weekly[0].startDate, date(2026, 3, 2, 10, 0))
        XCTAssertEqual(weekly[1].summary, "Weekly Sync (Moved)")
        XCTAssertEqual(weekly[1].startDate, date(2026, 3, 9, 14, 0))
        XCTAssertEqual(weekly[2].startDate, date(2026, 3, 11, 10, 0))

        // 2nd Monday of March 2026 = March 9
        let ord = marchParsed.events.filter { $0.externalID == "monthly-ord" }
        XCTAssertEqual(ord.count, 1)
        XCTAssertEqual(ord[0].startDate, date(2026, 3, 9, 16, 0))

        // Last Friday of March 2026 = March 27
        let lastFri = marchParsed.events.filter { $0.externalID == "monthly-last-fri" }
        XCTAssertEqual(lastFri.count, 1)
        XCTAssertEqual(lastFri[0].startDate, date(2026, 3, 27, 15, 0))

        // 4th Thursday of November 2026 = November 26
        let novParsed = ICalParser.parse(
            ics,
            subscription: sampleSub(),
            windowStart: date(2026, 11, 1),
            windowEnd: date(2026, 12, 1),
            defaultTimeZone: utc
        )
        let tg = novParsed.events.filter { $0.externalID == "us-thanksgiving" }
        XCTAssertEqual(tg.count, 1)
        XCTAssertEqual(tg[0].start, "2026-11-26")
    }

    func testSubscriptionServiceLifecycleAndOfflineCache() async throws {
        XCTAssertEqual(
            ICalSubscriptionService.normalizeURL("  webcal://example.com/team.ics  ")?.absoluteString,
            "https://example.com/team.ics"
        )
        XCTAssertEqual(
            ICalSubscriptionService.normalizeURL("webcals://example.com/a.ics")?.absoluteString,
            "https://example.com/a.ics"
        )
        XCTAssertNil(ICalSubscriptionService.normalizeURL("ftp://example.com/cal.ics"))

        let suiteName = "lumetto.ical.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let validICS = """
        BEGIN:VCALENDAR
        VERSION:2.0
        X-WR-CALNAME:Holidays
        BEGIN:VEVENT
        UID:h1
        SUMMARY:Launch Day
        DTSTART;VALUE=DATE:20260501
        END:VEVENT
        END:VCALENDAR
        """

        final class ModeBox: @unchecked Sendable {
            var response: (Data, Int) = (Data(), 200)
            var shouldThrow = false
        }
        let box = ModeBox()
        box.response = (Data(validICS.utf8), 200)

        let service = ICalSubscriptionService(
            defaults: defaults,
            cacheDirectory: tempDir,
            refreshInterval: 60,
            fetcher: { _ in
                if box.shouldThrow { throw URLError(.notConnectedToInternet) }
                return box.response
            }
        )

        // Reject invalid non-iCal response
        box.response = (Data("<html>not a calendar</html>".utf8), 200)
        do {
            _ = try await service.subscribe(urlString: "https://example.com/bad")
            XCTFail("Expected invalidFeed error")
        } catch let err as ICalSubscriptionService.Failure {
            XCTAssertEqual(err, .invalidFeed)
        }

        // Subscribe cleanly via webcal://
        box.response = (Data(validICS.utf8), 200)
        let (sub, count) = try await service.subscribe(urlString: "webcal://example.com/holidays.ics", name: nil, colorHex: "#d49a3a")
        XCTAssertEqual(sub.name, "Holidays")
        XCTAssertEqual(sub.url, "https://example.com/holidays.ics")
        XCTAssertEqual(count, 1)

        // Duplicate rejected
        do {
            _ = try await service.subscribe(urlString: "https://example.com/holidays.ics")
            XCTFail("Expected duplicateURL error")
        } catch let err as ICalSubscriptionService.Failure {
            XCTAssertEqual(err, .duplicateURL)
        }

        // Force refresh when offline preserves cached events and records error
        box.shouldThrow = true
        let offline = await service.fetchEvents(from: date(2026, 4, 30), to: date(2026, 5, 5), force: true)
        XCTAssertEqual(offline.events.count, 1)
        XCTAssertEqual(offline.events[0].summary, "Launch Day")
        XCTAssertNotNil(offline.calendars.first?.lastError)

        // Update name & color without hitting network when URL unchanged
        let updated = try await service.update(id: sub.id, name: "Work Holidays", urlString: sub.url, colorHex: "#6f9fcf")
        XCTAssertEqual(updated.name, "Work Holidays")
        XCTAssertEqual(updated.color, "#6f9fcf")

        // Delete removes subscription and cache
        service.delete(id: sub.id)
        XCTAssertTrue(service.list().isEmpty)
        let afterDelete = await service.fetchEvents(from: date(2026, 4, 30), to: date(2026, 5, 5), force: false)
        XCTAssertTrue(afterDelete.events.isEmpty)
    }

    func testFetchEventsForceRefreshBypassesRefreshInterval() async throws {
        let suiteName = "lumetto-ical-force-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        final class CounterBox: @unchecked Sendable {
            var count = 0
            var summary = "Initial Event"
        }
        let box = CounterBox()

        let service = ICalSubscriptionService(
            defaults: defaults,
            cacheDirectory: tempDir,
            refreshInterval: 60 * 60,
            fetcher: { _ in
                box.count += 1
                let ics = """
                BEGIN:VCALENDAR
                VERSION:2.0
                X-WR-CALNAME:Force Feed
                BEGIN:VEVENT
                UID:force-1
                SUMMARY:\(box.summary)
                DTSTART:20260501T100000Z
                DTEND:20260501T110000Z
                END:VEVENT
                END:VCALENDAR
                """
                return (Data(ics.utf8), 200)
            }
        )

        _ = try await service.subscribe(urlString: "https://example.com/force.ics", name: "Force Feed", colorHex: "#6ba07d")
        XCTAssertEqual(box.count, 1)

        // Cached fetch within refreshInterval should NOT re-fetch
        box.summary = "Updated Event"
        let cached = await service.fetchEvents(from: date(2026, 4, 30), to: date(2026, 5, 5), force: false)
        XCTAssertEqual(box.count, 1)
        XCTAssertTrue(cached.events.contains(where: { $0.summary == "Initial Event" }))

        // Force fetch MUST bypass refreshInterval and return updated event
        let forced = await service.fetchEvents(from: date(2026, 4, 30), to: date(2026, 5, 5), force: true)
        XCTAssertEqual(box.count, 2)
        XCTAssertTrue(forced.events.contains(where: { $0.summary == "Updated Event" }))

        // Second non-forced fetch hits parsedCache without needing to re-read disk; delete invalidates it.
        let cachedAgain = await service.fetchEvents(from: date(2026, 4, 30), to: date(2026, 5, 5), force: false)
        XCTAssertEqual(box.count, 2)
        XCTAssertTrue(cachedAgain.events.contains(where: { $0.summary == "Updated Event" }))
        if let id = service.list().first?.id {
            service.delete(id: id)
        }
        let afterDelete = await service.fetchEvents(from: date(2026, 4, 30), to: date(2026, 5, 5), force: false)
        XCTAssertTrue(afterDelete.events.isEmpty)
    }

    func testParseImportSingleTimedEventIgnoresAlarmAndMergesLinks() {
        let ics = """
        BEGIN:VCALENDAR
        VERSION:2.0
        X-WR-CALNAME:Invites
        BEGIN:VEVENT
        UID:invite-1
        SUMMARY:Product Kickoff
        DTSTART;TZID=America/New_York:20260504T100000
        DTEND;TZID=America/New_York:20260504T110000
        LOCATION:Studio 2
        DESCRIPTION:Bring roadmap notes.
        URL:https://example.com/kickoff
        X-GOOGLE-CONFERENCE:https://meet.google.com/abc-defg-hij
        BEGIN:VALARM
        ACTION:DISPLAY
        SUMMARY:Ignored Alarm Summary
        DESCRIPTION:Ignored Alarm Description
        END:VALARM
        END:VEVENT
        END:VCALENDAR
        """
        let nyTZ = TimeZone(identifier: "America/New_York")!
        let result = ICalParser.parseImport(ics, fileName: "kickoff.ics", defaultTimeZone: utc)
        XCTAssertEqual(result.fileName, "kickoff.ics")
        XCTAssertEqual(result.calendarName, "Invites")
        XCTAssertEqual(result.events.count, 1)
        let ev = result.events[0]
        XCTAssertEqual(ev.title, "Product Kickoff")
        XCTAssertEqual(ev.location, "Studio 2")
        XCTAssertFalse(ev.allDay)
        XCTAssertEqual(ev.start, date(2026, 5, 4, 10, 0, tz: nyTZ))
        XCTAssertEqual(ev.end, date(2026, 5, 4, 11, 0, tz: nyTZ))
        XCTAssertTrue(ev.notes.contains("Bring roadmap notes."))
        XCTAssertTrue(ev.notes.contains("https://example.com/kickoff"))
        XCTAssertTrue(ev.notes.contains("https://meet.google.com/abc-defg-hij"))
        XCTAssertFalse(ev.notes.contains("Ignored Alarm"))
    }

    func testParseImportAllDayInclusiveEndDayAvoidsOffByOne() {
        let ics = """
        BEGIN:VCALENDAR
        VERSION:2.0
        BEGIN:VEVENT
        UID:single-allday
        SUMMARY:Offsite Day
        DTSTART;VALUE=DATE:20260610
        DTEND;VALUE=DATE:20260611
        END:VEVENT
        BEGIN:VEVENT
        UID:multi-allday
        SUMMARY:Conference
        DTSTART;VALUE=DATE:20260615
        DTEND;VALUE=DATE:20260618
        END:VEVENT
        END:VCALENDAR
        """
        let result = ICalParser.parseImport(ics, fileName: "dates.ics", defaultTimeZone: utc)
        XCTAssertEqual(result.events.count, 2)
        let cal = Calendar.current
        let single = result.events[0]
        XCTAssertTrue(single.allDay)
        XCTAssertEqual(cal.startOfDay(for: single.start), cal.startOfDay(for: single.inclusiveEndDay))

        let multi = result.events[1]
        XCTAssertTrue(multi.allDay)
        let dayDiff = cal.dateComponents([.day], from: cal.startOfDay(for: multi.start), to: multi.inclusiveEndDay).day
        XCTAssertEqual(dayDiff, 2, "June 15..18 exclusive should be June 15..17 inclusive (2 days apart)")
    }

    func testParseImportMultiEventSkipsCancelledAndLoadsFromURL() throws {
        let ics = """
        BEGIN:VCALENDAR
        VERSION:2.0
        BEGIN:VEVENT
        UID:later
        SUMMARY:Second Event
        DTSTART:20260702T150000Z
        DTEND:20260702T160000Z
        RRULE:FREQ=WEEKLY;COUNT=3
        END:VEVENT
        BEGIN:VEVENT
        UID:cancelled
        SUMMARY:Skip Me
        STATUS:CANCELLED
        DTSTART:20260701T090000Z
        DTEND:20260701T100000Z
        END:VEVENT
        BEGIN:VEVENT
        UID:earlier
        DTSTART:20260701T120000Z
        DTEND:20260701T123000Z
        END:VEVENT
        END:VCALENDAR
        """
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("lumetto-test-\(UUID().uuidString).ics")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try ics.write(to: tempURL, atomically: true, encoding: .utf8)

        XCTAssertTrue(ICalParser.isICSURL(tempURL))
        let result = try ICalParser.parseImport(from: tempURL, defaultTimeZone: utc)
        XCTAssertEqual(result.events.count, 2)
        XCTAssertEqual(result.events[0].title, "Untitled event")
        XCTAssertEqual(result.events[1].title, "Second Event")
        XCTAssertTrue(result.events[1].isRecurring)
    }
}
