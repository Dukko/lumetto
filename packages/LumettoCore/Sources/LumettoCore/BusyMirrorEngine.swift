// Pure on-device Busy Mirroring reconciliation engine (port of server/mirror.py).
// Prevents mirror-of-mirror infinite loops across arbitrary calendars or accounts.
import Foundation

public struct MirrorPair: Codable, Hashable, Sendable {
    public var sourceAccount: String
    public var sourceCalendarId: String?
    public var destinationAccount: String
    public var destinationCalendarId: String?
    /// When set, source events are clipped to weekdays within [startHour, endHour).
    public var clipToWorkHours: Bool
    public var workStartHour: Int
    public var workEndHour: Int

    public init(
        sourceAccount: String,
        sourceCalendarId: String? = nil,
        destinationAccount: String,
        destinationCalendarId: String? = nil,
        clipToWorkHours: Bool = false,
        workStartHour: Int = 9,
        workEndHour: Int = 16
    ) {
        self.sourceAccount = sourceAccount
        self.sourceCalendarId = sourceCalendarId
        self.destinationAccount = destinationAccount
        self.destinationCalendarId = destinationCalendarId
        self.clipToWorkHours = clipToWorkHours
        self.workStartHour = workStartHour
        self.workEndHour = workEndHour
    }

    public var destinationKey: String {
        if let cid = destinationCalendarId, !cid.isEmpty {
            return "\(destinationAccount)/\(cid)"
        }
        return destinationAccount
    }
}

public struct MirrorMapping: Codable, Equatable, Sendable {
    public var dstAccount: String
    public var dstCalendarId: String?
    public var dstEventId: String
    public var start: String
    public var end: String

    public init(dstAccount: String, dstCalendarId: String? = nil, dstEventId: String, start: String, end: String) {
        self.dstAccount = dstAccount
        self.dstCalendarId = dstCalendarId
        self.dstEventId = dstEventId
        self.start = start
        self.end = end
    }
}

public struct MirrorCreateItem: Equatable, Sendable {
    public var srcKey: String
    public var srcAccount: String
    public var srcEventId: String
    public var dstAccount: String
    public var dstCalendarId: String?
    public var start: Date
    public var end: Date
    public var startISO: String
    public var endISO: String
    public var label: String
}

public struct MirrorUpdateItem: Equatable, Sendable {
    public var srcKey: String
    public var dstAccount: String
    public var dstCalendarId: String?
    public var dstEventId: String
    public var start: Date
    public var end: Date
    public var startISO: String
    public var endISO: String
    public var label: String
}

public struct MirrorDeleteItem: Equatable, Sendable {
    public var srcKey: String
    public var dstAccount: String
    public var dstCalendarId: String?
    public var dstEventId: String
}

public struct MirrorReconcilePlan: Equatable, Sendable {
    public var toCreate: [MirrorCreateItem]
    public var toUpdate: [MirrorUpdateItem]
    public var toDelete: [MirrorDeleteItem]
    public var prunedPastKeys: [String]
    public var unchanged: Int
}

public enum BusyMirrorEngine: Sendable {
    /// Embedded in local EventKit mirror event notes so mirrors are never re-mirrored.
    public static let noteMarker = "[lumetto-mirror]"

    public static func isMirrorEvent(_ event: Event, knownDestinationIds: Set<String> = []) -> Bool {
        if event.isLumettoMirror == true { return true }
        if let notes = event.description, notes.localizedCaseInsensitiveContains(noteMarker) { return true }
        if !knownDestinationIds.isEmpty {
            let baseId = event.id.split(separator: "|", maxSplits: 1).first.map(String.init) ?? event.id
            if knownDestinationIds.contains(event.id) || knownDestinationIds.contains(baseId) { return true }
        }
        return false
    }

    public static func shouldMirror(_ event: Event, knownDestinationIds: Set<String> = []) -> Bool {
        if isMirrorEvent(event, knownDestinationIds: knownDestinationIds) { return false }
        if event.isReadOnly { return false }
        if event.transparency == "transparent" { return false }
        if event.myResponse == "declined" { return false }
        if event.allDay == true && event.eventType != "outOfOffice" { return false }
        guard !event.id.isEmpty, event.start != nil, event.end != nil else { return false }
        return true
    }

    public static func clipToWorkHours(
        start: Date,
        end: Date,
        timeZone: TimeZone,
        startHour: Int = 9,
        endHour: Int = 16
    ) -> [(Date, Date)] {
        guard end > start else { return [] }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        var segments: [(Date, Date)] = []
        var cur = cal.startOfDay(for: start)
        let last = cal.startOfDay(for: end.addingTimeInterval(-0.001))
        while cur <= last {
            let wd = cal.component(.weekday, from: cur)
            if wd >= 2 && wd <= 6 {
                let winS = cal.date(bySettingHour: startHour, minute: 0, second: 0, of: cur) ?? cur
                let winE = endHour >= 24
                    ? (cal.date(byAdding: .day, value: 1, to: cur) ?? cur.addingTimeInterval(86400))
                    : (cal.date(bySettingHour: endHour, minute: 0, second: 0, of: cur) ?? winS.addingTimeInterval(3600))
                let segS = max(start, winS)
                let segE = min(end, winE)
                if segS < segE { segments.append((segS, segE)) }
            }
            cur = cal.date(byAdding: .day, value: 1, to: cur)!
        }
        return segments
    }

    public static func reconcileMirrors(
        events: [Event],
        existingMappings: [String: MirrorMapping],
        pairs: [MirrorPair],
        label: String = "Busy",
        daysAhead: Int = 14,
        timeZone: TimeZone = .current,
        now: Date = .now
    ) -> MirrorReconcilePlan {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let clampedDays = max(1, min(60, daysAhead))
        let startDT = cal.startOfDay(for: now)
        let endDT = cal.date(byAdding: .day, value: clampedDays, to: startDT)!
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Busy" : label.trimmingCharacters(in: .whitespacesAndNewlines)

        let iso = ISO8601DateFormatter()
        iso.timeZone = timeZone
        iso.formatOptions = [.withInternetDateTime]

        let knownDstIds = Set(existingMappings.values.map(\.dstEventId))

        // Filter events overlapping [startDT, endDT)
        let windowedEvents = events.filter { ev in
            guard let es = parseDate(ev.start, allDay: ev.allDay == true, calendar: cal) else { return false }
            let ee = parseEndDate(ev.end, start: es, allDay: ev.allDay == true, calendar: cal)
            return es < endDT && ee > startDT
        }

        var activeSrcKeys = Set<String>()
        var toCreate: [MirrorCreateItem] = []
        var toUpdate: [MirrorUpdateItem] = []
        var toDelete: [MirrorDeleteItem] = []
        var prunedPastKeys: [String] = []
        var unchanged = 0

        for pair in pairs {
            // Never mirror a calendar onto itself!
            if pair.sourceAccount == pair.destinationAccount && pair.sourceCalendarId == pair.destinationCalendarId {
                continue
            }
            let dstOOO = oooIntervals(events: windowedEvents, pair: pair, calendar: cal)

            for ev in windowedEvents {
                guard matchesSource(ev, pair: pair) else { continue }
                guard shouldMirror(ev, knownDestinationIds: knownDstIds) else { continue }
                guard let evS = parseDate(ev.start, allDay: ev.allDay == true, calendar: cal) else { continue }
                let evE = parseEndDate(ev.end, start: evS, allDay: ev.allDay == true, calendar: cal)
                guard evE > evS else { continue }

                let segments: [(Date, Date)]
                if pair.clipToWorkHours {
                    let clipped = clipToWorkHours(start: evS, end: evE, timeZone: timeZone, startHour: pair.workStartHour, endHour: pair.workEndHour)
                    if clipped.isEmpty { continue }
                    segments = clipped
                } else {
                    segments = [(evS, evE)]
                }

                let multi = segments.count > 1
                for (segS, segE) in segments {
                    if isCovered(start: segS, end: segE, by: dstOOO) { continue }
                    let segSISO = iso.string(from: segS)
                    let segEISO = iso.string(from: segE)
                    let daySuffix = multi ? "@\(dayString(segS, calendar: cal))" : ""
                    let segKey = "\(pair.sourceAccount):\(ev.id)\(daySuffix)=>\(pair.destinationKey)"
                    activeSrcKeys.insert(segKey)

                    if let existing = existingMappings[segKey] {
                        if existing.start != segSISO || existing.end != segEISO {
                            toUpdate.append(MirrorUpdateItem(
                                srcKey: segKey,
                                dstAccount: pair.destinationAccount,
                                dstCalendarId: pair.destinationCalendarId,
                                dstEventId: existing.dstEventId,
                                start: segS,
                                end: segE,
                                startISO: segSISO,
                                endISO: segEISO,
                                label: cleanLabel
                            ))
                        } else {
                            unchanged += 1
                        }
                    } else {
                        toCreate.append(MirrorCreateItem(
                            srcKey: segKey,
                            srcAccount: pair.sourceAccount,
                            srcEventId: ev.id,
                            dstAccount: pair.destinationAccount,
                            dstCalendarId: pair.destinationCalendarId,
                            start: segS,
                            end: segE,
                            startISO: segSISO,
                            endISO: segEISO,
                            label: cleanLabel
                        ))
                    }
                }
            }
        }

        let activeSuffixes = Set(pairs.map { "=>\($0.destinationKey)" })
        for (srcKey, existing) in existingMappings {
            guard activeSuffixes.contains(where: { srcKey.hasSuffix($0) }) else { continue }
            guard !activeSrcKeys.contains(srcKey) else { continue }
            let mStart = DateParser.parse(existing.start)
            let mEnd = DateParser.parse(existing.end)
            if let mEnd, mEnd <= startDT {
                // Past mirror outside today's window: prune tracking state without erasing history
                prunedPastKeys.append(srcKey)
                continue
            }
            if let mStart, mStart >= endDT {
                // Future mirror beyond synced window: leave intact
                continue
            }
            toDelete.append(MirrorDeleteItem(
                srcKey: srcKey,
                dstAccount: existing.dstAccount,
                dstCalendarId: existing.dstCalendarId,
                dstEventId: existing.dstEventId
            ))
        }

        return MirrorReconcilePlan(
            toCreate: toCreate,
            toUpdate: toUpdate,
            toDelete: toDelete,
            prunedPastKeys: prunedPastKeys,
            unchanged: unchanged
        )
    }

    /// Builds standard pairs from legacy direction keys ("personal_to_work", "work_to_personal", "both").
    public static func legacyPairs(for direction: String) -> [MirrorPair] {
        switch direction {
        case "work_to_personal":
            return [MirrorPair(sourceAccount: "work", destinationAccount: "personal", clipToWorkHours: false)]
        case "both":
            return [
                MirrorPair(sourceAccount: "personal", destinationAccount: "work", clipToWorkHours: true),
                MirrorPair(sourceAccount: "work", destinationAccount: "personal", clipToWorkHours: false),
            ]
        default:
            return [MirrorPair(sourceAccount: "personal", destinationAccount: "work", clipToWorkHours: true)]
        }
    }

    private static func matchesSource(_ ev: Event, pair: MirrorPair) -> Bool {
        if let srcCal = pair.sourceCalendarId, !srcCal.isEmpty {
            return ev.calendarId == srcCal
        }
        return ev.account == pair.sourceAccount
    }

    private static func oooIntervals(events: [Event], pair: MirrorPair, calendar: Calendar) -> [(Date, Date)] {
        var raw: [(Date, Date)] = []
        for ev in events {
            guard ev.eventType == "outOfOffice" else { continue }
            let matchesDst: Bool
            if let dstCal = pair.destinationCalendarId, !dstCal.isEmpty {
                matchesDst = ev.calendarId == dstCal
            } else {
                matchesDst = ev.account == pair.destinationAccount
            }
            guard matchesDst else { continue }
            guard let s = parseDate(ev.start, allDay: ev.allDay == true, calendar: calendar) else { continue }
            let e = parseEndDate(ev.end, start: s, allDay: ev.allDay == true, calendar: calendar)
            if e > s { raw.append((s, e)) }
        }
        return SchedulingEngine.mergeIntervals(raw)
    }

    private static func isCovered(start: Date, end: Date, by intervals: [(Date, Date)]) -> Bool {
        intervals.contains { $0.0 <= start && $0.1 >= end }
    }

    private static func parseDate(_ raw: String?, allDay: Bool, calendar: Calendar) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        if allDay && raw.count >= 10 {
            let parts = String(raw.prefix(10)).split(separator: "-").compactMap { Int($0) }
            if parts.count == 3 {
                return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
            }
        }
        return DateParser.parse(raw)
    }

    private static func parseEndDate(_ raw: String?, start: Date, allDay: Bool, calendar: Calendar) -> Date {
        if let parsed = parseDate(raw, allDay: allDay, calendar: calendar), parsed > start {
            return parsed
        }
        return allDay
            ? (calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400))
            : start.addingTimeInterval(3600)
    }

    private static func dayString(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
