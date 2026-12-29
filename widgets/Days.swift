import SwiftUI
import WidgetKit

struct NextDaysView: View {
    let snap: Snapshot
    let now: Date
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if snap.signedOut {
            SignedOut()
        } else {
            let look = Look(scheme)
            let cal = Calendar.current
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Next days").font(.wHead).foregroundStyle(look.p.parchment)
                    Spacer()
                    StaleLine(snap: snap, now: now)
                }
                .padding(.bottom, 6)
                ForEach(1...5, id: \.self) { n in
                    let day = cal.date(byAdding: .day, value: n, to: cal.startOfDay(for: now))!
                    let events = snap.events(on: day)
                    Divider().overlay(look.p.hairline)
                    Link(destination: DeepLink.day(day).url) {
                        HStack(alignment: .top, spacing: 8) {
                            VStack(spacing: -2) {
                                Text(day.formatted(.dateTime.weekday(.abbreviated))).font(.wTiny).foregroundStyle(look.secondary)
                                Text(day.formatted(.dateTime.day())).font(.title3.weight(.bold)).foregroundStyle(look.p.parchment)
                            }
                            .frame(width: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                if events.isEmpty {
                                    Text("Nothing scheduled").font(.wMeta).foregroundStyle(look.secondary)
                                }
                                ForEach(events.prefix(2)) { e in
                                    HStack(spacing: 6) {
                                        Circle().fill(look.color(e)).frame(width: 7, height: 7).widgetAccentable()
                                        // The account in words for tinted looks, where the dot can't say it.
                                        TimeLabel(event: e)
                                        Text(e.title).font(.wRow).foregroundStyle(look.p.parchment).privacySensitive(!snap.showTitlesWhenLocked)
                                    }
                                    .lineLimit(1)
                                }
                                if events.count > 2 {
                                    Text("\(events.count - 2) more").font(.wTiny).foregroundStyle(look.secondary).padding(.leading, 13)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(maxHeight: .infinity, alignment: .center)
                        .clipped()
                        .contentShape(Rectangle())
                    }
                }
            }
            .monospacedDigit()
        }
    }
}

private struct TimeLabel: View {
    let event: WidgetEvent
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        let time = event.ooo ? "OOO" : event.allDay ? "All day" : event.start.clockOnly
        Text(mode == .fullColor ? time : "\(time) \(event.account)")
            .font(.wMeta).foregroundStyle(Look(scheme).secondary)
            .frame(minWidth: 44, alignment: .leading).fixedSize()
    }
}

/// Today and the two days after as a clean 3-column chronological schedule, with an aligned due-task footer.
struct ThreeDaysView: View {
    let snap: Snapshot
    let now: Date
    @Environment(\.colorScheme) private var scheme

    #if os(macOS)
    private let rowHeight: CGFloat = 22
    #else
    private let rowHeight: CGFloat = 20
    #endif
    private let rowSpacing: CGFloat = 3

    private enum SlotItem: Identifiable {
        case event(WidgetEvent, isPast: Bool, isNow: Bool)
        case nowDivider
        case more(Int, Date)

        var id: String {
            switch self {
            case .event(let e, _, _): "e:\(e.id)"
            case .nowDivider: "now"
            case .more(let n, let day): "more:\(n):\(day.timeIntervalSince1970)"
            }
        }
    }

    var body: some View {
        if snap.signedOut {
            SignedOut()
        } else {
            schedule
        }
    }

    private var schedule: some View {
        let look = Look(scheme)
        let cal = Calendar.current
        let days = (0..<3).map { cal.date(byAdding: .day, value: $0, to: cal.startOfDay(for: now))! }
        let tasks: [WidgetTask?] = days.enumerated().map { i, day in
            let eventTitles = Set(snap.events(on: day).map { TrelloCalendarFilter.normalizedTitle($0.title) }.filter { !$0.isEmpty })
            let candidates = i == 0 ? snap.due(at: now) : snap.tasks.filter { !$0.checked && cal.isDate($0.due, inSameDayAs: day) }
            return candidates.first { t in
                guard t.card else { return true }
                let norm = TrelloCalendarFilter.normalizedTitle(t.title)
                return norm.isEmpty || !eventTitles.contains(norm)
            }
        }
        let hasAnyTask = tasks.contains { $0 != nil }

        return VStack(alignment: .leading, spacing: 6) {
            headerBar(days: days, look: look)
            Divider().overlay(look.p.hairline)

            HStack(alignment: .top, spacing: 8) {
                ForEach(Array(days.enumerated()), id: \.offset) { i, day in
                    if i > 0 {
                        Rectangle()
                            .fill(look.p.hairline)
                            .frame(width: 1)
                    }
                    dayColumn(
                        day: day,
                        isToday: i == 0,
                        events: snap.events(on: day),
                        task: tasks[i],
                        showTaskFooter: hasAnyTask,
                        look: look
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        }
        .monospacedDigit()
    }

    @ViewBuilder
    private func headerBar(days: [Date], look: Look) -> some View {
        let cal = Calendar.current
        let sameMonth = cal.isDate(days[0], equalTo: days[2], toGranularity: .month)
        HStack(spacing: 8) {
            if sameMonth {
                Text(days[0].formatted(.dateTime.month(.wide)))
                    .font(.wHead)
                    .foregroundStyle(look.p.parchment)
                Text("\(days[0].formatted(.dateTime.day())) – \(days[2].formatted(.dateTime.day()))")
                    .font(.wMeta)
                    .foregroundStyle(look.secondary)
            } else {
                Text("\(days[0].formatted(.dateTime.month(.abbreviated).day())) – \(days[2].formatted(.dateTime.month(.abbreviated).day()))")
                    .font(.wHead)
                    .foregroundStyle(look.p.parchment)
            }
            StaleLine(snap: snap, now: now)
            Spacer(minLength: 0)
            PlusButton()
        }
    }

    private func dayColumn(
        day: Date,
        isToday: Bool,
        events: [WidgetEvent],
        task: WidgetTask?,
        showTaskFooter: Bool,
        look: Look
    ) -> some View {
        let allDay = events.filter(\.allDay)
        let timed = events.filter { !$0.allDay }.sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }

        return VStack(alignment: .leading, spacing: 5) {
            // Day header
            Link(destination: DeepLink.day(day).url) {
                HStack(spacing: 4) {
                    Text(day.formatted(.dateTime.weekday(.abbreviated)))
                        .font(.wMeta.weight(isToday ? .semibold : .medium))
                        .foregroundStyle(isToday ? look.p.brass : look.secondary)
                        .widgetAccentable(isToday)
                    if isToday {
                        Text(day.formatted(.dateTime.day()))
                            .font(.wTiny.weight(.bold))
                            .foregroundStyle(look.onBrass)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(look.p.brass, in: Capsule())
                            .widgetAccentable()
                    } else {
                        Text(day.formatted(.dateTime.day()))
                            .font(.wMeta.weight(.bold))
                            .foregroundStyle(look.p.parchment)
                    }
                    Spacer(minLength: 0)
                    if !events.isEmpty {
                        Text("\(events.count)")
                            .font(.wTiny)
                            .foregroundStyle(look.secondary)
                    }
                }
                .contentShape(Rectangle())
            }

            // Optional compact all-day strip
            if let firstAllDay = allDay.first {
                Link(destination: DeepLink.event(firstAllDay.id).url) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(look.color(firstAllDay))
                            .frame(width: 5, height: 5)
                            .widgetAccentable()
                        Text(firstAllDay.title)
                            .font(.wTiny.weight(.semibold))
                            .foregroundStyle(look.p.parchment)
                            .lineLimit(1)
                            .privacySensitive(!snap.showTitlesWhenLocked)
                        Spacer(minLength: 0)
                        if allDay.count > 1 {
                            Text("+\(allDay.count - 1)")
                                .font(.wTiny.weight(.medium))
                                .foregroundStyle(look.ink(firstAllDay))
                                .fixedSize()
                        }
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(look.color(firstAllDay).opacity(look.dark ? 0.18 : 0.12), in: RoundedRectangle(cornerRadius: 4))
                }
            }

            // Chronological timed events (guaranteed non-overlapping)
            GeometryReader { geo in
                let pitch = rowHeight + rowSpacing
                let maxSlots = max(2, Int((geo.size.height + rowSpacing) / pitch))
                let items = visibleSlots(for: timed, day: day, isToday: isToday, maxSlots: maxSlots)

                if items.isEmpty {
                    Text("No events")
                        .font(.wTiny)
                        .foregroundStyle(look.secondary)
                        .padding(.top, 2)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    VStack(alignment: .leading, spacing: rowSpacing) {
                        ForEach(items) { item in
                            switch item {
                            case .event(let e, let isPast, let isNow):
                                eventRow(e, isPast: isPast, isNow: isNow, look: look)
                            case .nowDivider:
                                nowDividerRow(look: look)
                            case .more(let count, let targetDay):
                                Link(destination: DeepLink.day(targetDay).url) {
                                    Text("+\(count) more")
                                        .font(.wTiny.weight(.medium))
                                        .foregroundStyle(look.secondary)
                                        .padding(.horizontal, 6)
                                        .frame(maxWidth: .infinity, minHeight: rowHeight - 2, maxHeight: rowHeight - 2, alignment: .leading)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }

            // Aligned compact due-task footer
            if showTaskFooter {
                Divider().overlay(look.p.hairline)
                if let task {
                    TaskRow(task: task, now: now, compact: true)
                        .frame(height: 18)
                } else {
                    Color.clear.frame(height: 18)
                }
            }
        }
    }

    private func visibleSlots(for timed: [WidgetEvent], day: Date, isToday: Bool, maxSlots: Int) -> [SlotItem] {
        guard !timed.isEmpty else { return [] }

        if !isToday {
            if timed.count <= maxSlots {
                return timed.map { .event($0, isPast: false, isNow: false) }
            }
            let keep = max(1, maxSlots - 1)
            let hidden = timed.count - keep
            return timed.prefix(keep).map { .event($0, isPast: false, isNow: false) } + [.more(hidden, day)]
        }

        let past = timed.filter { $0.end <= now }
        let current = timed.filter { $0.start <= now && $0.end > now }
        let upcoming = timed.filter { $0.start > now }
        let showDivider = !past.isEmpty || !current.isEmpty || !upcoming.isEmpty

        let active: [SlotItem] = current.map { .event($0, isPast: false, isNow: true) }
            + upcoming.map { .event($0, isPast: false, isNow: false) }

        if active.count > maxSlots {
            let keep = max(1, maxSlots - 1)
            let hidden = active.count - keep
            return Array(active.prefix(keep)) + [.more(hidden, day)]
        }

        let dividerCost = showDivider ? 1 : 0
        let remainingForPast = max(0, maxSlots - active.count - dividerCost)
        let keptPast = remainingForPast > 0 ? Array(past.suffix(remainingForPast)) : []

        var result: [SlotItem] = keptPast.map { .event($0, isPast: true, isNow: false) }
        if showDivider && (!keptPast.isEmpty || !active.isEmpty) {
            // Only show the divider line when there's room and something sits beside it.
            if result.count + 1 + active.count <= maxSlots {
                result.append(.nowDivider)
            }
        }
        result.append(contentsOf: active)
        return result
    }

    private func eventRow(_ e: WidgetEvent, isPast: Bool, isNow: Bool, look: Look) -> some View {
        Link(destination: DeepLink.event(e.id).url) {
            HStack(spacing: 5) {
                Circle()
                    .fill(look.color(e))
                    .frame(width: 6, height: 6)
                    .widgetAccentable()
                Text(e.ooo ? "OOO" : e.start.clockOnly)
                    .font(.wTiny.weight(.medium))
                    .foregroundStyle(look.ink(e))
                    .frame(minWidth: 30, alignment: .leading)
                    .fixedSize()
                Text(e.title)
                    .font(.wTiny.weight(.semibold))
                    .foregroundStyle(look.p.parchment)
                    .lineLimit(1)
                    .privacySensitive(!snap.showTitlesWhenLocked)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: rowHeight, maxHeight: rowHeight, alignment: .leading)
            .background(
                look.color(e).opacity(isNow ? (look.dark ? 0.28 : 0.20) : (look.dark ? 0.14 : 0.10)),
                in: RoundedRectangle(cornerRadius: 5)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(
                        isNow ? look.p.brass.opacity(0.85) : look.color(e).opacity(look.dark ? 0.30 : 0.25),
                        lineWidth: isNow ? 1 : 0.5
                    )
            }
            .opacity(isPast ? 0.52 : 1.0)
        }
    }

    private func nowDividerRow(look: Look) -> some View {
        HStack(spacing: 4) {
            Text(now.clockOnly)
                .font(.wTiny.weight(.bold))
                .foregroundStyle(look.p.brass)
                .fixedSize()
            Circle()
                .fill(look.p.brass)
                .frame(width: 5, height: 5)
            Rectangle()
                .fill(look.p.brass)
                .frame(height: 1.5)
        }
        .frame(height: min(14, rowHeight))
        .widgetAccentable()
    }
}
