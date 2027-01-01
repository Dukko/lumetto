// On-device scheduling engine: pure Swift port of server/timeblocks.py
// (find_free_slots, plan_chunks, organize_day). Zero server required.
import Foundation

public struct ScheduledFreeSlot: Codable, Equatable, Identifiable, Sendable {
    public var start: Date
    public var end: Date
    public var startISO: String
    public var endISO: String
    public var durationMinutes: Int
    public var availableMinutes: Int
    public var dayKey: String
    public var label: String
    public var id: String { startISO }

    public init(start: Date, end: Date, startISO: String, endISO: String, durationMinutes: Int, availableMinutes: Int, dayKey: String, label: String) {
        self.start = start
        self.end = end
        self.startISO = startISO
        self.endISO = endISO
        self.durationMinutes = durationMinutes
        self.availableMinutes = availableMinutes
        self.dayKey = dayKey
        self.label = label
    }
}

public struct FreeSlotsResult: Equatable, Sendable {
    public var slots: [ScheduledFreeSlot]
    public var totalFreeMinutes: Int
    public init(slots: [ScheduledFreeSlot], totalFreeMinutes: Int) {
        self.slots = slots
        self.totalFreeMinutes = totalFreeMinutes
    }
}

public struct PlannedChunk: Codable, Equatable, Identifiable, Sendable {
    public var index: Int
    public var totalChunks: Int
    public var start: Date
    public var end: Date
    public var startISO: String
    public var endISO: String
    public var durationMinutes: Int
    public var dayKey: String
    public var label: String
    public var id: String { "\(index)-\(startISO)" }

    public init(index: Int, totalChunks: Int, start: Date, end: Date, startISO: String, endISO: String, durationMinutes: Int, dayKey: String, label: String) {
        self.index = index
        self.totalChunks = totalChunks
        self.start = start
        self.end = end
        self.startISO = startISO
        self.endISO = endISO
        self.durationMinutes = durationMinutes
        self.dayKey = dayKey
        self.label = label
    }
}

public struct ChunkPlanResult: Equatable, Sendable {
    public var chunks: [PlannedChunk]
    public var scheduledMinutes: Int
    public var requestedMinutes: Int
    public var remainingMinutes: Int
    public var complete: Bool

    public init(chunks: [PlannedChunk], scheduledMinutes: Int, requestedMinutes: Int, remainingMinutes: Int, complete: Bool) {
        self.chunks = chunks
        self.scheduledMinutes = scheduledMinutes
        self.requestedMinutes = requestedMinutes
        self.remainingMinutes = remainingMinutes
        self.complete = complete
    }
}

public struct OrganizeDayTask: Equatable, Sendable {
    public var id: String
    public var source: String // "trello" or "reminder"
    public var title: String
    public var listLabel: String
    public var due: Date?
    public var completed: Bool
    public var flagged: Bool

    public init(id: String, source: String, title: String, listLabel: String = "", due: Date? = nil, completed: Bool = false, flagged: Bool = false) {
        self.id = id
        self.source = source
        self.title = title
        self.listLabel = listLabel
        self.due = due
        self.completed = completed
        self.flagged = flagged
    }
}

public struct OrganizeDayBlock: Equatable, Identifiable, Sendable {
    public var taskId: String
    public var source: String
    public var title: String
    public var listLabel: String
    public var start: Date
    public var end: Date
    public var startISO: String
    public var endISO: String
    public var durationMinutes: Int
    public var estimatedMinutes: Int
    public var isPartial: Bool
    public var bucket: String
    public var reason: String
    public var label: String
    public var id: String { "\(source):\(taskId):\(startISO)" }

    public init(taskId: String, source: String, title: String, listLabel: String, start: Date, end: Date, startISO: String, endISO: String, durationMinutes: Int, estimatedMinutes: Int, isPartial: Bool, bucket: String, reason: String, label: String) {
        self.taskId = taskId
        self.source = source
        self.title = title
        self.listLabel = listLabel
        self.start = start
        self.end = end
        self.startISO = startISO
        self.endISO = endISO
        self.durationMinutes = durationMinutes
        self.estimatedMinutes = estimatedMinutes
        self.isPartial = isPartial
        self.bucket = bucket
        self.reason = reason
        self.label = label
    }
}

public struct UnscheduledTaskInfo: Equatable, Sendable {
    public var taskId: String
    public var source: String
    public var title: String
    public var bucket: String
    public var reason: String
    public var estimatedMinutes: Int

    public init(taskId: String, source: String, title: String, bucket: String, reason: String, estimatedMinutes: Int) {
        self.taskId = taskId
        self.source = source
        self.title = title
        self.bucket = bucket
        self.reason = reason
        self.estimatedMinutes = estimatedMinutes
    }
}

public struct OrganizeDayResult: Equatable, Sendable {
    public var dateKey: String
    public var blocks: [OrganizeDayBlock]
    public var unscheduled: [UnscheduledTaskInfo]
    public var totalFreeMinutes: Int
    public var bookedMinutes: Int
    public var remainingFreeMinutes: Int
    public var pulledForwardCount: Int

    public init(dateKey: String, blocks: [OrganizeDayBlock], unscheduled: [UnscheduledTaskInfo], totalFreeMinutes: Int, bookedMinutes: Int, remainingFreeMinutes: Int, pulledForwardCount: Int) {
        self.dateKey = dateKey
        self.blocks = blocks
        self.unscheduled = unscheduled
        self.totalFreeMinutes = totalFreeMinutes
        self.bookedMinutes = bookedMinutes
        self.remainingFreeMinutes = remainingFreeMinutes
        self.pulledForwardCount = pulledForwardCount
    }
}

public enum SchedulingEngine: Sendable {
    // MARK: - Helpers

    private static let chunkSuffixRegex = try! NSRegularExpression(pattern: #"\s*\(\d+/\d+\)\s*$"#)
    private static let hoursRegex = try! NSRegularExpression(pattern: #"\b(\d+(?:\.\d+)?)\s*(?:h|hr|hrs|hour|hours)\b"#, options: .caseInsensitive)
    private static let minsRegex = try! NSRegularExpression(pattern: #"\b(\d+)\s*(?:m|min|mins|minute|minutes)\b"#, options: .caseInsensitive)

    public static func normalizeTaskTitle(_ title: String?) -> String {
        let raw = title ?? ""
        let stripped = raw.contains(")")
            ? chunkSuffixRegex.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: "")
            : raw
        return stripped.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    public static func estimateTaskMinutes(_ title: String, defaultMinutes: Int = 45) -> Int {
        let range = NSRange(title.startIndex..., in: title)
        let hm = hoursRegex.firstMatch(in: title, range: range)
        let mm = minsRegex.firstMatch(in: title, range: range)

        var mins: Double?
        if let hm, let r = Range(hm.range(at: 1), in: title), let hrs = Double(title[r]) {
            mins = hrs * 60.0
            if let mm, mm.range.location > hm.range.location,
               let mr = Range(mm.range(at: 1), in: title), let mVal = Double(title[mr]) {
                mins! += mVal
            }
        } else if let mm, let mr = Range(mm.range(at: 1), in: title), let mVal = Double(title[mr]) {
            mins = mVal
        }

        let raw = mins.map { Int($0.rounded()) } ?? defaultMinutes
        let clamped = max(15, min(240, raw))
        let snapped = ((clamped + 14) / 15) * 15
        return max(15, min(240, snapped))
    }

    public static func ceil15Minutes(_ date: Date, calendar: Calendar) -> Date {
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: date)
        let extra = ((comps.second ?? 0) > 0 || (comps.nanosecond ?? 0) > 0) ? 1 : 0
        let mins = (comps.minute ?? 0) + extra
        let rounded = Int(ceil(Double(mins) / 15.0)) * 15
        var base = calendar.date(from: DateComponents(
            year: comps.year, month: comps.month, day: comps.day, hour: comps.hour, minute: 0, second: 0
        )) ?? date
        if rounded >= 60 {
            base = calendar.date(byAdding: .hour, value: 1, to: base) ?? base.addingTimeInterval(3600)
        } else {
            base = calendar.date(byAdding: .minute, value: rounded, to: base) ?? base.addingTimeInterval(Double(rounded * 60))
        }
        return base
    }

    public static func mergeIntervals(_ intervals: [(Date, Date)]) -> [(Date, Date)] {
        guard !intervals.isEmpty else { return [] }
        let ordered = intervals.sorted { $0.0 < $1.0 }
        var merged: [(Date, Date)] = [ordered[0]]
        for (s, e) in ordered.dropFirst() {
            if s <= merged[merged.count - 1].1 {
                merged[merged.count - 1].1 = max(merged[merged.count - 1].1, e)
            } else {
                merged.append((s, e))
            }
        }
        return merged
    }

    static func collectBusyIntervals(
        events: [Event],
        calendar: Calendar,
        bufferMinutes: Int
    ) -> [(Date, Date)] {
        let buf = TimeInterval(bufferMinutes * 60)
        var raw: [(Date, Date)] = []
        for ev in events {
            if ev.transparency == "transparent" { continue }
            if ev.myResponse == "declined" { continue }
            if ev.eventType == "workingLocation" { continue }
            let isOOO = ev.eventType == "outOfOffice"
            let isAllDay = ev.allDay == true
            if isAllDay && !isOOO { continue }
            guard let s = parseEventDate(ev.start, allDay: isAllDay, calendar: calendar) else { continue }
            var e = parseEventDate(ev.end, allDay: isAllDay, calendar: calendar)
            if e == nil || e! <= s {
                e = isAllDay
                    ? (calendar.date(byAdding: .day, value: 1, to: s) ?? s.addingTimeInterval(86400))
                    : s.addingTimeInterval(3600)
            }
            if isAllDay {
                raw.append((s, e!))
            } else {
                raw.append((s.addingTimeInterval(-buf), e!.addingTimeInterval(buf)))
            }
        }
        return mergeIntervals(raw)
    }

    private static func parseEventDate(_ raw: String?, allDay: Bool, calendar: Calendar) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        if allDay && raw.count >= 10 {
            let prefix = String(raw.prefix(10))
            let parts = prefix.split(separator: "-").compactMap { Int($0) }
            if parts.count == 3 {
                return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
            }
        }
        return DateParser.parse(raw)
    }

    private static func gregorianCalendar(timeZone: TimeZone) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal
    }

    private static func isWeekend(_ date: Date, calendar: Calendar) -> Bool {
        let wd = calendar.component(.weekday, from: date)
        return wd == 1 || wd == 7
    }

    private static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func isoString(_ date: Date, timeZone: TimeZone) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = timeZone
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }

    private static func formatDuration(_ minutes: Int) -> String {
        let clamped = max(0, minutes)
        let h = clamped / 60
        let m = clamped % 60
        if h > 0 && m > 0 { return "\(h)h \(m)m" }
        if h > 0 { return "\(h)h" }
        return "\(m)m"
    }

    private static func formatSlotLabel(start: Date, end: Date, timeZone: TimeZone) -> String {
        let dayFmt = DateFormatter()
        dayFmt.locale = Locale(identifier: "en_US_POSIX")
        dayFmt.timeZone = timeZone
        dayFmt.dateFormat = "EEE MMM d"

        let timeFmt = DateFormatter()
        timeFmt.locale = Locale(identifier: "en_US_POSIX")
        timeFmt.timeZone = timeZone
        timeFmt.dateFormat = "h:mma"

        func cleanTime(_ d: Date) -> String {
            timeFmt.string(from: d).replacingOccurrences(of: ":00", with: "")
        }
        return "\(dayFmt.string(from: start)) · \(cleanTime(start))–\(cleanTime(end))"
    }

    private static func dayWindow(for day: Date, startHour: Int, endHour: Int, calendar: Calendar) -> (Date, Date) {
        let base = calendar.startOfDay(for: day)
        let start = calendar.date(bySettingHour: startHour, minute: 0, second: 0, of: base) ?? base
        let end: Date
        if endHour >= 24 {
            end = calendar.date(byAdding: .day, value: 1, to: base) ?? base.addingTimeInterval(86400)
        } else {
            end = calendar.date(bySettingHour: endHour, minute: 0, second: 0, of: base) ?? start.addingTimeInterval(3600)
        }
        return (start, end)
    }

    // MARK: - 1. find_free_slots

    public static func findFreeSlots(
        events: [Event],
        timeZone: TimeZone = .current,
        startDate: Date? = nil,
        days: Int = 5,
        durationMinutes: Int = 60,
        workStartHour: Int = 9,
        workEndHour: Int = 16,
        includeWeekends: Bool = false,
        bufferMinutes: Int = 15,
        now: Date = .now
    ) -> FreeSlotsResult {
        let cal = gregorianCalendar(timeZone: timeZone)
        let baseDay = cal.startOfDay(for: startDate ?? now)
        let refDay = cal.startOfDay(for: now)
        let dur = max(15, min(480, durationMinutes))
        let buf = max(0, min(60, bufferMinutes))
        let ws = max(0, min(22, workStartHour))
        let we = max(ws + 1, min(24, workEndHour))

        let busy = collectBusyIntervals(events: events, calendar: cal, bufferMinutes: buf)
        var slots: [ScheduledFreeSlot] = []
        var totalFree = 0
        var checkedDays = 0
        var cursorDay = baseDay
        let maxScan = max(days * 3, 21)

        while checkedDays < days, (cal.dateComponents([.day], from: baseDay, to: cursorDay).day ?? 0) < maxScan {
            if !includeWeekends && isWeekend(cursorDay, calendar: cal) {
                cursorDay = cal.date(byAdding: .day, value: 1, to: cursorDay)!
                continue
            }
            checkedDays += 1
            var (winStart, winEnd) = dayWindow(for: cursorDay, startHour: ws, endHour: we, calendar: cal)
            if cursorDay == refDay {
                winStart = max(winStart, ceil15Minutes(now, calendar: cal))
            }
            if winStart < winEnd {
                var freeCursor = winStart
                for (bs, be) in busy {
                    if be <= freeCursor { continue }
                    if bs >= winEnd { break }
                    if bs > freeCursor {
                        let gapMins = Int(bs.timeIntervalSince(freeCursor) / 60)
                        if gapMins >= dur {
                            totalFree += gapMins
                            let slotEnd = freeCursor.addingTimeInterval(TimeInterval(dur * 60))
                            slots.append(ScheduledFreeSlot(
                                start: freeCursor,
                                end: slotEnd,
                                startISO: isoString(freeCursor, timeZone: timeZone),
                                endISO: isoString(slotEnd, timeZone: timeZone),
                                durationMinutes: dur,
                                availableMinutes: gapMins,
                                dayKey: dayKey(cursorDay, calendar: cal),
                                label: formatSlotLabel(start: freeCursor, end: slotEnd, timeZone: timeZone)
                            ))
                        }
                    }
                    freeCursor = max(freeCursor, be)
                }
                if freeCursor < winEnd {
                    let gapMins = Int(winEnd.timeIntervalSince(freeCursor) / 60)
                    if gapMins >= dur {
                        totalFree += gapMins
                        let slotEnd = freeCursor.addingTimeInterval(TimeInterval(dur * 60))
                        slots.append(ScheduledFreeSlot(
                            start: freeCursor,
                            end: slotEnd,
                            startISO: isoString(freeCursor, timeZone: timeZone),
                            endISO: isoString(slotEnd, timeZone: timeZone),
                            durationMinutes: dur,
                            availableMinutes: gapMins,
                            dayKey: dayKey(cursorDay, calendar: cal),
                            label: formatSlotLabel(start: freeCursor, end: slotEnd, timeZone: timeZone)
                        ))
                    }
                }
            }
            cursorDay = cal.date(byAdding: .day, value: 1, to: cursorDay)!
        }

        return FreeSlotsResult(slots: slots, totalFreeMinutes: totalFree)
    }

    // MARK: - 2. plan_chunks

    public static func planChunks(
        events: [Event],
        totalMinutes: Int = 120,
        minChunkMinutes: Int = 30,
        maxChunkMinutes: Int = 120,
        timeZone: TimeZone = .current,
        startDate: Date? = nil,
        deadline: Date? = nil,
        days: Int = 14,
        workStartHour: Int = 9,
        workEndHour: Int = 16,
        includeWeekends: Bool = false,
        bufferMinutes: Int = 15,
        now: Date = .now
    ) -> ChunkPlanResult {
        let cal = gregorianCalendar(timeZone: timeZone)
        let baseDay = cal.startOfDay(for: startDate ?? now)
        let refDay = cal.startOfDay(for: now)
        let deadlineDay = deadline.map { cal.startOfDay(for: $0) }
        let total = max(15, min(2400, totalMinutes))
        let minChunk = max(15, min(240, minChunkMinutes))
        let maxChunk = max(minChunk, min(480, maxChunkMinutes))
        let buf = max(0, min(60, bufferMinutes))
        let ws = max(0, min(22, workStartHour))
        let we = max(ws + 1, min(24, workEndHour))
        let maxWorkdays = max(1, min(30, days))

        let busy = collectBusyIntervals(events: events, calendar: cal, bufferMinutes: buf)
        var rawChunks: [(start: Date, end: Date, dur: Int, dayKey: String)] = []
        var remaining = total
        var checkedDays = 0
        var cursorDay = baseDay
        var maxScan = max(maxWorkdays * 3, 45)
        if let deadlineDay {
            let span = (cal.dateComponents([.day], from: baseDay, to: deadlineDay).day ?? 0) + 1
            maxScan = max(maxScan, span)
        }

        while remaining > 0, checkedDays < maxWorkdays, (cal.dateComponents([.day], from: baseDay, to: cursorDay).day ?? 0) < maxScan {
            if let deadlineDay, cursorDay > deadlineDay { break }
            if !includeWeekends && isWeekend(cursorDay, calendar: cal) {
                cursorDay = cal.date(byAdding: .day, value: 1, to: cursorDay)!
                continue
            }
            checkedDays += 1
            var (winStart, winEnd) = dayWindow(for: cursorDay, startHour: ws, endHour: we, calendar: cal)
            if cursorDay == refDay {
                winStart = max(winStart, ceil15Minutes(now, calendar: cal))
            }
            if winStart < winEnd {
                var gaps: [(Date, Date)] = []
                var freeCursor = winStart
                for (bs, be) in busy {
                    if be <= freeCursor { continue }
                    if bs >= winEnd { break }
                    if bs > freeCursor { gaps.append((freeCursor, bs)) }
                    freeCursor = max(freeCursor, be)
                }
                if freeCursor < winEnd { gaps.append((freeCursor, winEnd)) }

                let dKey = dayKey(cursorDay, calendar: cal)
                for (gapS, gapE) in gaps {
                    var cur = gapS
                    while remaining > 0 {
                        let availMins = Int(gapE.timeIntervalSince(cur) / 60)
                        let usable = (availMins / 15) * 15
                        let chunk: Int
                        if remaining < minChunk {
                            let need = max(15, ((remaining + 14) / 15) * 15)
                            if usable < need { break }
                            chunk = need
                        } else {
                            if usable < minChunk { break }
                            var c = min(remaining, maxChunk, usable)
                            c = max(minChunk, (c / 15) * 15)
                            if remaining - c > 0 && remaining - c < minChunk {
                                let alt = ((remaining - minChunk) / 15) * 15
                                if alt >= minChunk {
                                    c = alt
                                } else if usable >= remaining && remaining <= maxChunk {
                                    c = ((remaining + 14) / 15) * 15
                                }
                            }
                            chunk = c
                        }
                        let chunkEnd = cur.addingTimeInterval(TimeInterval(chunk * 60))
                        rawChunks.append((cur, chunkEnd, chunk, dKey))
                        remaining = max(0, remaining - chunk)
                        cur = chunkEnd.addingTimeInterval(TimeInterval(buf * 60))
                    }
                }
            }
            cursorDay = cal.date(byAdding: .day, value: 1, to: cursorDay)!
        }

        let count = rawChunks.count
        let planned = rawChunks.enumerated().map { idx, item in
            PlannedChunk(
                index: idx + 1,
                totalChunks: count,
                start: item.start,
                end: item.end,
                startISO: isoString(item.start, timeZone: timeZone),
                endISO: isoString(item.end, timeZone: timeZone),
                durationMinutes: item.dur,
                dayKey: item.dayKey,
                label: "\(formatSlotLabel(start: item.start, end: item.end, timeZone: timeZone)) (\(formatDuration(item.dur)))"
            )
        }
        return ChunkPlanResult(
            chunks: planned,
            scheduledMinutes: total - remaining,
            requestedMinutes: total,
            remainingMinutes: remaining,
            complete: remaining == 0
        )
    }

    // MARK: - 3. organize_day

    public static func organizeDay(
        events: [Event],
        tasks: [OrganizeDayTask],
        targetDate: Date,
        timeZone: TimeZone = .current,
        lookaheadDays: Int = 14,
        includeUndated: Bool = true,
        defaultTaskMinutes: Int = 45,
        minChunkMinutes: Int = 30,
        maxChunkMinutes: Int = 90,
        workStartHour: Int = 9,
        workEndHour: Int = 16,
        bufferMinutes: Int = 10,
        linkedCardIdsOnDay: Set<String> = [],
        linkedReminderIdsOnDay: Set<String> = [],
        linkedReminderTitlesOnDay: Set<String> = [],
        excludedTaskTitles: Set<String> = [],
        windowStart: Date? = nil,
        windowEnd: Date? = nil,
        now: Date = .now
    ) -> OrganizeDayResult {
        let excludedNorm = Set(excludedTaskTitles.map(normalizeTaskTitle).filter { !$0.isEmpty })
        let cal = gregorianCalendar(timeZone: timeZone)
        let targetDay = cal.startOfDay(for: targetDate)
        let todayDay = cal.startOfDay(for: now)
        let ws = max(0, min(22, workStartHour))
        let we = max(ws + 1, min(24, workEndHour))
        let buf = max(0, min(60, bufferMinutes))
        let minC = max(15, min(120, minChunkMinutes))
        let maxC = max(minC, min(240, maxChunkMinutes))
        let lookahead = max(1, min(30, lookaheadDays))

        let busy = collectBusyIntervals(events: events, calendar: cal, bufferMinutes: buf)
        var winStart: Date
        let winEnd: Date
        if let wsCustom = windowStart, let weCustom = windowEnd {
            winStart = wsCustom
            winEnd = weCustom
        } else {
            (winStart, winEnd) = dayWindow(for: targetDay, startHour: ws, endHour: we, calendar: cal)
            if targetDay == todayDay {
                winStart = max(winStart, ceil15Minutes(now, calendar: cal))
            }
        }

        var gaps: [(start: Date, end: Date)] = []
        var totalFree = 0
        if winStart < winEnd {
            var freeCursor = winStart
            for (bs, be) in busy {
                if be <= freeCursor { continue }
                if bs >= winEnd { break }
                if bs > freeCursor {
                    let gapMins = Int(bs.timeIntervalSince(freeCursor) / 60)
                    if gapMins >= 15 {
                        gaps.append((freeCursor, bs))
                        totalFree += gapMins
                    }
                }
                freeCursor = max(freeCursor, be)
            }
            if freeCursor < winEnd {
                let gapMins = Int(winEnd.timeIntervalSince(freeCursor) / 60)
                if gapMins >= 15 {
                    gaps.append((freeCursor, winEnd))
                    totalFree += gapMins
                }
            }
        }

        let maxDueDate = cal.date(byAdding: .day, value: lookahead, to: targetDay)!
        let shortDayFmt = DateFormatter()
        shortDayFmt.locale = Locale(identifier: "en_US_POSIX")
        shortDayFmt.timeZone = timeZone
        shortDayFmt.dateFormat = "MMM d"

        let pulledDayFmt = DateFormatter()
        pulledDayFmt.locale = Locale(identifier: "en_US_POSIX")
        pulledDayFmt.timeZone = timeZone
        pulledDayFmt.dateFormat = "EEE MMM d"

        struct Candidate {
            var prio: Int
            var flagRank: Int
            var dueDay: Date
            var lowerTitle: String
            var taskId: String
            var source: String
            var title: String
            var listLabel: String
            var estimatedMinutes: Int
            var bucket: String
            var reason: String
        }

        var candidates: [Candidate] = []
        for t in tasks {
            if t.completed { continue }
            let taskId = t.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = t.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if taskId.isEmpty || title.isEmpty { continue }
            let normTitle = normalizeTaskTitle(title)
            if excludedNorm.contains(normTitle) { continue }
            if t.source == "trello" && linkedCardIdsOnDay.contains(taskId) { continue }
            if t.source == "reminder" && (
                linkedReminderIdsOnDay.contains(taskId) ||
                linkedReminderTitlesOnDay.contains(normTitle)
            ) { continue }

            let prio: Int
            let bucket: String
            let reason: String
            let sortDue: Date

            if let due = t.due {
                let dueDay = cal.startOfDay(for: due)
                sortDue = dueDay
                if dueDay < todayDay {
                    prio = 0
                    bucket = "overdue"
                    reason = "Overdue (\(shortDayFmt.string(from: dueDay)))"
                } else if dueDay < targetDay {
                    continue
                } else if dueDay == targetDay {
                    prio = 1
                    bucket = "today"
                    reason = targetDay == todayDay ? "Due today" : "Due \(shortDayFmt.string(from: targetDay))"
                } else if dueDay <= maxDueDate {
                    prio = 2
                    bucket = "pulled_forward"
                    reason = "Pulled from \(pulledDayFmt.string(from: dueDay))"
                } else {
                    continue
                }
            } else {
                guard includeUndated else { continue }
                prio = 3
                bucket = "undated"
                reason = "Undated"
                sortDue = .distantFuture
            }

            let est = estimateTaskMinutes(title, defaultMinutes: defaultTaskMinutes)
            candidates.append(Candidate(
                prio: prio,
                flagRank: t.flagged ? 0 : 1,
                dueDay: sortDue,
                lowerTitle: title.lowercased(),
                taskId: taskId,
                source: t.source,
                title: title,
                listLabel: t.listLabel,
                estimatedMinutes: est,
                bucket: bucket,
                reason: reason
            ))
        }

        candidates.sort {
            ($0.prio, $0.flagRank, $0.dueDay, $0.lowerTitle) < ($1.prio, $1.flagRank, $1.dueDay, $1.lowerTitle)
        }

        var blocks: [OrganizeDayBlock] = []
        var unscheduled: [UnscheduledTaskInfo] = []
        var bookedMins = 0
        var pulledForwardCount = 0

        for cand in candidates {
            if blocks.count >= 20 {
                unscheduled.append(UnscheduledTaskInfo(
                    taskId: cand.taskId, source: cand.source, title: cand.title,
                    bucket: cand.bucket, reason: cand.reason, estimatedMinutes: cand.estimatedMinutes
                ))
                continue
            }

            let est = cand.estimatedMinutes
            var placedIdx: Int?
            var placedDur = 0

            for (gi, gap) in gaps.enumerated() {
                let usable = (Int(gap.end.timeIntervalSince(gap.start) / 60) / 15) * 15
                if usable >= est && est <= maxC {
                    placedIdx = gi
                    placedDur = est
                    break
                }
            }

            if placedIdx == nil {
                let minNeeded = est < minC ? est : minC
                for (gi, gap) in gaps.enumerated() {
                    let usable = (Int(gap.end.timeIntervalSince(gap.start) / 60) / 15) * 15
                    if usable >= minNeeded {
                        placedIdx = gi
                        let rawDur = min(est, maxC, usable)
                        placedDur = max(15, (rawDur / 15) * 15)
                        break
                    }
                }
            }

            guard let gi = placedIdx else {
                unscheduled.append(UnscheduledTaskInfo(
                    taskId: cand.taskId, source: cand.source, title: cand.title,
                    bucket: cand.bucket, reason: cand.reason, estimatedMinutes: est
                ))
                continue
            }

            let gap = gaps[gi]
            let blockEnd = gap.start.addingTimeInterval(TimeInterval(placedDur * 60))
            blocks.append(OrganizeDayBlock(
                taskId: cand.taskId,
                source: cand.source,
                title: cand.title,
                listLabel: cand.listLabel,
                start: gap.start,
                end: blockEnd,
                startISO: isoString(gap.start, timeZone: timeZone),
                endISO: isoString(blockEnd, timeZone: timeZone),
                durationMinutes: placedDur,
                estimatedMinutes: est,
                isPartial: placedDur < est,
                bucket: cand.bucket,
                reason: cand.reason,
                label: "\(formatSlotLabel(start: gap.start, end: blockEnd, timeZone: timeZone)) (\(formatDuration(placedDur)))"
            ))
            bookedMins += placedDur
            if cand.bucket == "pulled_forward" { pulledForwardCount += 1 }
            let nextStart = blockEnd.addingTimeInterval(TimeInterval(buf * 60))
            if nextStart >= gap.end {
                gaps.remove(at: gi)
            } else {
                gaps[gi].start = nextStart
            }
        }

        return OrganizeDayResult(
            dateKey: dayKey(targetDay, calendar: cal),
            blocks: blocks,
            unscheduled: unscheduled,
            totalFreeMinutes: totalFree,
            bookedMinutes: bookedMins,
            remainingFreeMinutes: max(0, totalFree - bookedMins),
            pulledForwardCount: pulledForwardCount
        )
    }
}
