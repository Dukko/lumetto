import XCTest
@testable import LumettoCore

final class SchedulingAndMirrorTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = utc
        return c
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    private func iso(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = utc
        return f.string(from: date(y, m, d, h, min))
    }

    // MARK: - Free slots

    func testFindFreeSlotsRespectsBuffersDeclinedAndOOO() {
        // Monday 2026-03-09 08:00 UTC
        let now = date(2026, 3, 9, 8, 0)
        let events: [Event] = [
            // 10:00–11:00 busy -> with 15m buffer blocks 09:45–11:15
            Event(id: "e1", account: "work", summary: "Standup", start: iso(2026, 3, 9, 10, 0), end: iso(2026, 3, 9, 11, 0)),
            // Declined event should be ignored
            Event(id: "e2", account: "work", summary: "Skipped", start: iso(2026, 3, 9, 12, 0), end: iso(2026, 3, 9, 15, 0), myResponse: "declined"),
            // Tuesday 2026-03-10 all-day Out of Office should block the whole day
            Event(id: "ooo", account: "work", summary: "OOO", start: "2026-03-10", end: "2026-03-11", allDay: true, eventType: "outOfOffice"),
        ]
        let res = SchedulingEngine.findFreeSlots(
            events: events,
            timeZone: utc,
            startDate: now,
            days: 2,
            durationMinutes: 60,
            workStartHour: 9,
            workEndHour: 16,
            includeWeekends: false,
            bufferMinutes: 15,
            now: now
        )
        // Monday: 09:00–09:45 is only 45m (< 60m), so first slot is 11:15–12:15 (gap 11:15–16:00 = 285m).
        // Tuesday: completely blocked by OOO.
        XCTAssertEqual(res.slots.count, 1)
        XCTAssertEqual(res.slots[0].dayKey, "2026-03-09")
        XCTAssertEqual(res.slots[0].start, date(2026, 3, 9, 11, 15))
        XCTAssertEqual(res.slots[0].end, date(2026, 3, 9, 12, 15))
        XCTAssertEqual(res.totalFreeMinutes, 285)
    }

    // MARK: - Chunking

    func testPlanChunksSplitsAndBalancesRemainderAcrossDays() {
        // Monday 2026-03-09 08:00 UTC, busy 10:30–14:30 -> gaps: 09:00–10:15 (75m), 14:45–16:00 (75m)
        let now = date(2026, 3, 9, 8, 0)
        let events = [
            Event(id: "busy", account: "work", summary: "Workshop", start: iso(2026, 3, 9, 10, 30), end: iso(2026, 3, 9, 14, 30))
        ]
        let plan = SchedulingEngine.planChunks(
            events: events,
            totalMinutes: 150,
            minChunkMinutes: 30,
            maxChunkMinutes: 90,
            timeZone: utc,
            startDate: now,
            days: 3,
            workStartHour: 9,
            workEndHour: 16,
            includeWeekends: false,
            bufferMinutes: 15,
            now: now
        )
        XCTAssertTrue(plan.complete)
        XCTAssertEqual(plan.scheduledMinutes, 150)
        XCTAssertEqual(plan.remainingMinutes, 0)
        XCTAssertEqual(plan.chunks.count, 2)
        XCTAssertEqual(plan.chunks.map(\.durationMinutes), [75, 75])
        XCTAssertEqual(plan.chunks[0].index, 1)
        XCTAssertEqual(plan.chunks[0].totalChunks, 2)
    }

    func testPlanChunksHonorsDeadline() {
        // Friday 2026-03-13 13:00 UTC, deadline Friday -> only 3 hours left (13:00–16:00)
        let now = date(2026, 3, 13, 13, 0)
        let plan = SchedulingEngine.planChunks(
            events: [],
            totalMinutes: 300,
            minChunkMinutes: 30,
            maxChunkMinutes: 120,
            timeZone: utc,
            startDate: now,
            deadline: now,
            days: 10,
            workStartHour: 9,
            workEndHour: 16,
            includeWeekends: false,
            bufferMinutes: 0,
            now: now
        )
        XCTAssertFalse(plan.complete)
        XCTAssertEqual(plan.scheduledMinutes, 180)
        XCTAssertEqual(plan.remainingMinutes, 120)
    }

    // MARK: - Organize my day deduplication & prioritization

    func testOrganizeDayDeduplicatesLinkedItemsAndPrioritizesOverdueFirst() {
        let now = date(2026, 3, 9, 8, 0)
        let tasks: [OrganizeDayTask] = [
            OrganizeDayTask(id: "c1", source: "trello", title: "Already linked card", due: date(2026, 3, 9, 12, 0)),
            OrganizeDayTask(id: "r1", source: "reminder", title: "Submit report (1/2)", due: date(2026, 3, 9, 12, 0)),
            OrganizeDayTask(id: "c2", source: "trello", title: "Overdue draft 30m", due: date(2026, 3, 7, 12, 0)),
            OrganizeDayTask(id: "r2", source: "reminder", title: "Today review 1h", due: date(2026, 3, 9, 15, 0)),
            OrganizeDayTask(id: "c3", source: "trello", title: "Pulled forward spec", due: date(2026, 3, 12, 12, 0)),
        ]
        let res = SchedulingEngine.organizeDay(
            events: [],
            tasks: tasks,
            targetDate: now,
            timeZone: utc,
            workStartHour: 9,
            workEndHour: 12,
            bufferMinutes: 15,
            linkedCardIdsOnDay: ["c1"],
            linkedReminderIdsOnDay: [],
            linkedReminderTitlesOnDay: [SchedulingEngine.normalizeTaskTitle("Submit report")],
            now: now
        )
        // c1 skipped by cardId, r1 skipped by normalized title ("submit report")
        XCTAssertEqual(res.blocks.map(\.taskId), ["c2", "r2", "c3"])
        XCTAssertEqual(res.blocks[0].bucket, "overdue")
        XCTAssertEqual(res.blocks[0].durationMinutes, 30)
        XCTAssertEqual(res.blocks[1].bucket, "today")
        XCTAssertEqual(res.blocks[1].durationMinutes, 60)
        XCTAssertEqual(res.pulledForwardCount, 1)
    }

    func testOrganizeDaySkipsExcludedUnplannableTitlesCaseInsensitively() {
        let now = date(2026, 3, 9, 8, 0)
        let tasks = [
            OrganizeDayTask(id: "r1", source: "reminder", title: "  daily   reset (10 min) ", listLabel: "Personal", due: now),
            OrganizeDayTask(id: "c1", source: "trello", title: "DAILY RESET (10 MIN)", listLabel: "Routines", due: now),
            OrganizeDayTask(id: "c2", source: "trello", title: "Write project memo (30m)", listLabel: "Work", due: now),
        ]
        let res = SchedulingEngine.organizeDay(
            events: [],
            tasks: tasks,
            targetDate: now,
            timeZone: utc,
            workStartHour: 9,
            workEndHour: 12,
            excludedTaskTitles: ["Daily Reset (10 min)"],
            now: now
        )
        XCTAssertEqual(res.blocks.map(\.taskId), ["c2"])
    }

    // MARK: - Busy Mirroring loop prevention & reconciliation

    func testMirrorReconciliationPreventsLoopsAndClipsToWorkHours() {
        let now = date(2026, 3, 9, 8, 0) // Monday
        let pair = MirrorPair(
            sourceAccount: "personal",
            sourceCalendarId: "cal-personal",
            destinationAccount: "work",
            destinationCalendarId: "cal-work",
            clipToWorkHours: true,
            workStartHour: 9,
            workEndHour: 16
        )
        let reversePair = MirrorPair(
            sourceAccount: "work",
            sourceCalendarId: "cal-work",
            destinationAccount: "personal",
            destinationCalendarId: "cal-personal",
            clipToWorkHours: false
        )
        let events: [Event] = [
            // Genuine personal appointment spanning 08:00–10:30 -> clips to 09:00–10:30 on work
            Event(id: "p1", account: "personal", calendarId: "cal-personal", summary: "Dentist",
                  start: iso(2026, 3, 9, 8, 0), end: iso(2026, 3, 9, 10, 30)),
            // Already a Lumetto mirror (flag) -> MUST NOT re-mirror back!
            Event(id: "m1", account: "work", calendarId: "cal-work", summary: "Busy",
                  start: iso(2026, 3, 9, 9, 0), end: iso(2026, 3, 9, 10, 30), isLumettoMirror: true),
            // Already a Lumetto mirror via note marker -> MUST NOT re-mirror back!
            Event(id: "m2", account: "work", calendarId: "cal-work", summary: "Busy",
                  description: "Private block \(BusyMirrorEngine.noteMarker)",
                  start: iso(2026, 3, 9, 11, 0), end: iso(2026, 3, 9, 12, 0)),
            // Known destination event ID from existing mapping -> MUST NOT re-mirror back!
            Event(id: "dst-tracked", account: "work", calendarId: "cal-work", summary: "Busy",
                  start: iso(2026, 3, 9, 13, 0), end: iso(2026, 3, 9, 14, 0)),
            // Evening personal dinner (19:00–21:00) outside work hours -> clipped away
            Event(id: "p-evening", account: "personal", calendarId: "cal-personal", summary: "Dinner",
                  start: iso(2026, 3, 9, 19, 0), end: iso(2026, 3, 9, 21, 0)),
            // Genuine work meeting -> should mirror to personal in reversePair
            Event(id: "w1", account: "work", calendarId: "cal-work", summary: "1:1",
                  start: iso(2026, 3, 9, 14, 0), end: iso(2026, 3, 9, 15, 0)),
        ]
        let existing: [String: MirrorMapping] = [
            // Stale mapping whose source was deleted in window -> should be deleted
            "personal:deleted-src=>work/cal-work": MirrorMapping(
                dstAccount: "work", dstCalendarId: "cal-work", dstEventId: "dst-tracked",
                start: iso(2026, 3, 9, 13, 0), end: iso(2026, 3, 9, 14, 0)
            ),
            // Past mapping outside window -> should be pruned, NOT deleted from calendar
            "personal:old-src=>work/cal-work": MirrorMapping(
                dstAccount: "work", dstCalendarId: "cal-work", dstEventId: "dst-old",
                start: iso(2026, 3, 1, 10, 0), end: iso(2026, 3, 1, 11, 0)
            ),
        ]

        let plan = BusyMirrorEngine.reconcileMirrors(
            events: events,
            existingMappings: existing,
            pairs: [pair, reversePair],
            label: "Busy",
            daysAhead: 14,
            timeZone: utc,
            now: now
        )

        // Exactly 2 creates: p1 clipped 09:00–10:30 -> work, and w1 14:00–15:00 -> personal.
        // Zero mirror loops from m1, m2, or dst-tracked!
        XCTAssertEqual(plan.toCreate.count, 2)
        let p1Create = plan.toCreate.first { $0.srcEventId == "p1" }
        XCTAssertEqual(p1Create?.start, date(2026, 3, 9, 9, 0))
        XCTAssertEqual(p1Create?.end, date(2026, 3, 9, 10, 30))
        XCTAssertEqual(p1Create?.dstCalendarId, "cal-work")

        let w1Create = plan.toCreate.first { $0.srcEventId == "w1" }
        XCTAssertEqual(w1Create?.dstCalendarId, "cal-personal")

        // Stale in-window mirror deleted, past mirror pruned only
        XCTAssertEqual(plan.toDelete.map(\.dstEventId), ["dst-tracked"])
        XCTAssertEqual(plan.prunedPastKeys, ["personal:old-src=>work/cal-work"])
    }

    func testMirrorDaysAheadDefaultAndWindow() {
        XCTAssertEqual(LocalMirrorConfig().daysAhead, 30)

        let now = date(2026, 3, 9, 8, 0) // Monday
        let pair = MirrorPair(
            sourceAccount: "personal",
            sourceCalendarId: "cal-personal",
            destinationAccount: "work",
            destinationCalendarId: "cal-work",
            clipToWorkHours: true,
            workStartHour: 9,
            workEndHour: 16
        )
        // 18 days ahead (Friday 2026-03-27, 10:00–11:00 UTC)
        let events: [Event] = [
            Event(id: "p-far", account: "personal", calendarId: "cal-personal", summary: "Appointment",
                  start: iso(2026, 3, 27, 10, 0), end: iso(2026, 3, 27, 11, 0)),
        ]

        let plan14 = BusyMirrorEngine.reconcileMirrors(
            events: events,
            existingMappings: [:],
            pairs: [pair],
            label: "Busy",
            daysAhead: 14,
            timeZone: utc,
            now: now
        )
        XCTAssertTrue(plan14.toCreate.isEmpty)

        let plan30 = BusyMirrorEngine.reconcileMirrors(
            events: events,
            existingMappings: [:],
            pairs: [pair],
            label: "Busy",
            daysAhead: 30,
            timeZone: utc,
            now: now
        )
        XCTAssertEqual(plan30.toCreate.count, 1)

        let planDefault = BusyMirrorEngine.reconcileMirrors(
            events: events,
            existingMappings: [:],
            pairs: [pair],
            label: "Busy",
            timeZone: utc,
            now: now
        )
        XCTAssertEqual(planDefault.toCreate.count, 1)
    }

    func testCalendarAccountSlugGeneration() {
        XCTAssertEqual(CalendarAccountSlug.make(from: "iCloud", sourceIdentifier: "1"), "icloud")
        XCTAssertEqual(CalendarAccountSlug.make(from: "Google", sourceIdentifier: "2"), "google")
        XCTAssertEqual(CalendarAccountSlug.make(from: "Work Exchange", sourceIdentifier: "3"), "work-exchange")
    }
}
