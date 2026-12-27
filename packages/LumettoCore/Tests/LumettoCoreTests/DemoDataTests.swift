import XCTest
@testable import LumettoCore

final class DemoDataTests: XCTestCase {
    private let reference: Date = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        return cal.date(from: DateComponents(year: 2026, month: 5, day: 12, hour: 9, minute: 30))!
    }()

    func testCalendarsAndDateRelativeEvents() async throws {
        let demo = DemoDataSource(referenceDate: reference)
        let calendars = try await demo.fetchCalendars()
        XCTAssertEqual(calendars.count, 4)
        XCTAssertEqual(Set(calendars.map(\.account)), Set(["work", "personal", "icloud"]))

        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: -2, to: cal.startOfDay(for: reference))!
        let end = cal.date(byAdding: .day, value: 6, to: cal.startOfDay(for: reference))!
        let overview = try await demo.fetchOverview(start: start, end: end, days: 7, force: false)

        let events = overview.calendar?.events ?? []
        XCTAssertFalse(events.isEmpty)

        // Multi-day all-day spanning bar covers 3 days (exclusive end = start + 3)
        let sprint = events.first { $0.id == "demo-sprint-bar" }
        XCTAssertEqual(sprint?.allDay, true)
        XCTAssertEqual(sprint?.start, "2026-05-12")
        XCTAssertEqual(sprint?.end, "2026-05-15")

        // Privacy Shield Busy mirror block
        let mirror = events.first { $0.id == "demo-t-lunch-mirror" }
        XCTAssertEqual(mirror?.summary, "Busy")
        XCTAssertEqual(mirror?.isLumettoMirror, true)

        // Unanswered invite for RSVP controls
        let invite = events.first { $0.id == "demo-t-onboarding" }
        XCTAssertEqual(invite?.myResponse, "needsAction")
        XCTAssertEqual(invite?.isInvite, true)

        // Collapsed multi-calendar duplicate on Day +2
        let allHands = events.filter { $0.summary == "All-hands kickoff" }
        XCTAssertEqual(allHands.count, 2)
        XCTAssertEqual(Event.collapsed(allHands).first?.copies?.count, 2)

        // Linked timeblock for today's Focus: Core sync
        XCTAssertEqual(overview.timeblocks?.count, 1)
        XCTAssertEqual(overview.timeblocks?.first?.cardId, "demo-card-2")
    }

    func testRemindersAndTrelloFixturesAndMutations() async throws {
        let demo = DemoDataSource(referenceDate: reference)
        let reminders = demo.fetchReminders()
        XCTAssertEqual(reminders.lists?.count, 3)
        XCTAssertEqual(reminders.items?.count, 10)
        XCTAssertTrue((reminders.items ?? []).contains { $0.due == nil })
        XCTAssertTrue((reminders.items ?? []).contains { $0.recurrence != nil })

        let created = demo.createReminder(title: "Test errand", listId: "demo-rem-list-errands", due: nil)
        XCTAssertEqual(demo.fetchReminders().items?.count, 11)
        demo.setReminderCompleted(id: created.id, completed: true)
        XCTAssertEqual(demo.fetchReminders().items?.first { $0.id == created.id }?.completed, true)
        demo.deleteReminder(id: created.id)
        XCTAssertEqual(demo.fetchReminders().items?.count, 10)

        let trello = try await demo.fetchTrello()
        XCTAssertEqual(trello.boards?.count, 2)
        XCTAssertEqual(trello.cards?.count, 7)
        let cardWithChecklist = trello.cards?.first { $0.id == "demo-card-1" }
        XCTAssertEqual(cardWithChecklist?.checkDone, 2)
        XCTAssertEqual(cardWithChecklist?.checkTotal, 3)

        try await demo.toggleTrelloCheckItem(cardId: "demo-card-1", checkItemId: "demo-ci-3", complete: true)
        let updatedCard = try await demo.fetchTrello().cards?.first { $0.id == "demo-card-1" }
        XCTAssertEqual(updatedCard?.checkDone, 3)
    }

    func testRSVPMutation() async throws {
        let demo = DemoDataSource(referenceDate: reference)
        let updated = try demo.rsvpEvent(
            account: "work",
            calendarId: "work-primary",
            id: "demo-t-onboarding",
            response: "accepted",
            scope: "this"
        )
        XCTAssertEqual(updated.myResponse, "accepted")
        XCTAssertEqual(updated.attendees?.first { $0.isSelf == true }?.responseStatus, "accepted")
    }

    func testInMemoryVaultOperations() throws {
        let demo = DemoDataSource(referenceDate: reference)
        let root = demo.vaultBrowse("")
        XCTAssertEqual(root.folders.map(\.name), ["Meeting Notes", "People", "Projects"])
        XCTAssertEqual(demo.vaultPinnedNotes(itemKey: "vault:pinned").count, 2)

        let matches = demo.vaultMatch(itemKey: "event:work:demo-design-critique", title: "Design critique", date: "2026-05-12")
        XCTAssertEqual(matches.pinned.count, 1)
        XCTAssertEqual(matches.pinned.first?.title, "Design critique")

        let searchHits = demo.vaultSearch(query: "Launch", scope: "projects")
        XCTAssertEqual(searchHits.count, 1)

        let created = demo.vaultCreatePrepNote(title: "Weekly planning", date: "2026-05-14", itemKey: "event:work:demo-p2-weekly")
        let readBack = try demo.vaultRead(relPath: created.relPath)
        XCTAssertTrue(readBack.content?.contains("Weekly planning") == true)
        XCTAssertEqual(demo.vaultMatch(itemKey: "event:work:demo-p2-weekly", title: "Weekly planning", date: "2026-05-14").pinned.count, 1)
    }

    func testDemoMirrorReconciliationRunsSafely() {
        let demo = DemoDataSource(referenceDate: reference)
        let config = demo.loadMirrorConfig()
        let preview = demo.runMirror(config: config, dryRun: true)
        XCTAssertTrue(preview.errors.isEmpty)
    }

    func testDemoDataContainsOnlySyntheticIdentifiers() async throws {
        let demo = DemoDataSource(referenceDate: reference)
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: -5, to: reference)!
        let end = cal.date(byAdding: .day, value: 10, to: reference)!
        let overview = try await demo.fetchOverview(start: start, end: end, days: 14, force: false)
        let events = overview.calendar?.events ?? []
        let emails = events.flatMap { ev in
            ([ev.organizer?.email] + (ev.attendees ?? []).map(\.email)).compactMap { $0?.lowercased() }
        }
        XCTAssertFalse(emails.isEmpty)
        for email in emails {
            XCTAssertTrue(
                email.hasSuffix("@northstar.studio") || email.hasSuffix("@acme.co"),
                "Unexpected email domain in demo data: \(email)"
            )
        }
        let encoded = String(data: try JSONEncoder().encode(overview), encoding: .utf8) ?? ""
        let vaultText = demo.vaultSearch(query: "").map { "\($0.title) \($0.content ?? "")" }.joined(separator: " ")
        let combined = (encoded + " " + vaultText).lowercased()

        for forbidden in ["daydesk", "skykeep", ".edu"] {
            XCTAssertFalse(combined.contains(forbidden), "Unexpected identifier in demo data: \(forbidden)")
        }
    }
}
