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

/// Today and the two days after on an hour grid, with one due task over each.
struct ThreeDaysView: View {
    let snap: Snapshot
    let now: Date
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if snap.signedOut {
            SignedOut()
        } else {
            grid
        }
    }

    private var grid: some View {
        let look = Look(scheme)
        let cal = Calendar.current
        let days = (0..<3).map { cal.date(byAdding: .day, value: $0, to: cal.startOfDay(for: now))! }
        let timed = days.map { d in snap.events(on: d).filter { !$0.allDay } }
        // 9 to 5, stretched to fit whatever starts earlier or ends later.
        let hourOf = { (date: Date, day: Date) in date.timeIntervalSince(day) / 3600 }
        let first = max(0, min(9, Int(zip(days, timed).flatMap { d, es in es.map { hourOf($0.start, d) } }.min() ?? 9)))
        let last = min(24, max(17, Int((zip(days, timed).flatMap { d, es in es.map { hourOf($0.end, d) } }.max() ?? 17).rounded(.up))))
        let month = days[0].formatted(.dateTime.month(.wide))
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(month).font(.wHead).foregroundStyle(look.p.parchment)
                Text("\(days[0].formatted(.dateTime.day())) – \(days[2].formatted(.dateTime.day()))").font(.wMeta).foregroundStyle(look.secondary)
                StaleLine(snap: snap, now: now)
                Spacer()
                PlusButton()
            }
            HStack(alignment: .top, spacing: 10) {
                Color.clear.frame(width: 18, height: 1)
                ForEach(Array(days.enumerated()), id: \.offset) { i, day in
                    let task = i == 0 ? snap.due(at: now).first : snap.tasks.first { !$0.checked && cal.isDate($0.due, inSameDayAs: day) }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(day.formatted(.dateTime.weekday(.abbreviated).day())).font(.wHead)
                            .foregroundStyle(i == 0 ? look.p.brass : look.p.parchment).widgetAccentable(i == 0)
                        if let task {
                            TaskRow(task: task, now: now)
                        } else {
                            Color.clear.frame(height: 22)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            GeometryReader { geo in
                let hour = geo.size.height / CGFloat(last - first)
                let column = (geo.size.width - 18 - 30) / 3
                ZStack(alignment: .topLeading) {
                    ForEach(first..<last, id: \.self) { h in
                        Text("\(h % 12 == 0 ? 12 : h % 12)").font(.wTiny).foregroundStyle(look.secondary)
                            .frame(width: 18, alignment: .trailing)
                            .offset(y: CGFloat(h - first) * hour)
                        Rectangle().fill(look.p.hairline).frame(width: geo.size.width - 28, height: 1)
                            .offset(x: 28, y: CGFloat(h - first) * hour)
                    }
                    ForEach(0..<3, id: \.self) { i in
                        let x = 28 + CGFloat(i) * (column + 10)
                        ForEach(timed[i]) { e in
                            let top = max(0, hourOf(e.start, days[i]) - Double(first))
                            let bottom = min(Double(last - first), hourOf(e.end, days[i]) - Double(first))
                            let height = max(16, CGFloat(bottom - top) * hour - 2)
                            block(e, height: height, look: look)
                                .frame(width: column, height: height, alignment: .topLeading)
                                .offset(x: x, y: CGFloat(top) * hour + 1)
                        }
                        let nowHour = hourOf(now, days[0]) - Double(first)
                        if i == 0 && nowHour >= 0 && nowHour <= Double(last - first) {
                            Rectangle().fill(look.p.brass).frame(width: column, height: 2)
                                .offset(x: x, y: CGFloat(nowHour) * hour).widgetAccentable()
                        }
                    }
                }
            }
        }
        .monospacedDigit()
    }

    private func block(_ e: WidgetEvent, height: CGFloat, look: Look) -> some View {
        Link(destination: DeepLink.event(e.id).url) {
            VStack(alignment: .leading, spacing: 0) {
                Text(e.title).font(.wTiny.weight(.semibold)).foregroundStyle(look.p.parchment).privacySensitive(!snap.showTitlesWhenLocked)
                if height >= 40 {
                    Text([e.account, e.where_].filter { !$0.isEmpty }.joined(separator: " · ")).font(.wTiny).foregroundStyle(look.ink(e))
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: height < 20 ? .leading : .topLeading)
            .background(look.color(e).opacity(0.22), in: RoundedRectangle(cornerRadius: 5))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(look.color(e).opacity(0.6), lineWidth: 1) }
        }
    }
}
