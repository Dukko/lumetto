import SwiftUI
import WidgetKit

struct TodayWidgetView: View {
    let snap: Snapshot
    let now: Date
    let family: WidgetFamily
    @Environment(\.colorScheme) private var scheme

    private var tasks: [WidgetTask] { snap.due(at: now) }

    var body: some View {
        if snap.signedOut {
            SignedOut()
        } else if family == .systemMedium {
            medium
        } else {
            large
        }
    }

    private var medium: some View {
        let look = Look(scheme)
        let next = snap.events(on: now).filter { !$0.allDay && $0.end > now }.prefix(2)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(now.formatted(.dateTime.weekday(.abbreviated).day())).font(.wHead).foregroundStyle(look.p.parchment)
                StaleLine(snap: snap, now: now)
                if next.isEmpty {
                    Text("Free today").font(.wRow).foregroundStyle(look.secondary)
                }
                ForEach(Array(next.enumerated()), id: \.element.id) { i, e in
                    Link(destination: DeepLink.event(e.id).url) {
                        VStack(alignment: .leading, spacing: 0) {
                            let soon = i == 0
                            Text(!soon ? "\(e.start.clockOnly) – \(e.end.clockOnly)"
                                 : e.start <= now ? "Now · \(span(e.end.timeIntervalSince(now))) left"
                                 : "\(e.start.clockOnly) · in \(span(e.start.timeIntervalSince(now)))")
                                .font(soon ? .wTiny.weight(.semibold) : .wTiny)
                                .foregroundStyle(soon ? look.p.brass : look.secondary)
                                .widgetAccentable(soon)
                            Text(e.title).font(.wHead).foregroundStyle(look.p.parchment).privacySensitive(!snap.showTitlesWhenLocked)
                            AccountDot(event: e, place: false)
                        }
                        .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .leading)

            Rectangle().fill(look.p.hairline).frame(width: 1)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Due today").font(.wMeta.weight(.semibold)).foregroundStyle(look.secondary)
                    Spacer(minLength: 0)
                    PlusButton()
                }
                if tasks.isEmpty {
                    Text("All done").font(.wRow).foregroundStyle(look.secondary)
                }
                ForEach(tasks.prefix(3)) { t in
                    TaskRow(task: t, now: now, detail: dueText(t, now))
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private enum Item: Identifiable {
        case event(WidgetEvent), now, free(String, Date)
        var id: String {
            switch self {
            case .event(let e): e.id
            case .now: "now"
            case .free(_, let d): "free\(d.timeIntervalSince1970)"
            }
        }
    }

    /// The meetings still to come with the gaps between them, and where now falls.
    private func agenda(_ events: [WidgetEvent]) -> [Item] {
        var items: [Item] = []
        let shown = Array(events.filter { $0.end > now }.prefix(3))
        var cursor = now
        if let first = shown.first, first.start <= now {
            items.append(.event(first))
            cursor = first.end
        }
        items.append(.now)
        for e in shown where e.start > now {
            let gap = e.start.timeIntervalSince(cursor)
            if gap >= 15 * 60 { items.append(.free("\(span(gap)) free", cursor)) }
            items.append(.event(e))
            cursor = max(cursor, e.end)
        }
        // The rest of the working day.
        if let five = Calendar.current.date(bySettingHour: 17, minute: 0, second: 0, of: now),
           events.filter({ $0.end > now }).count <= 3, five.timeIntervalSince(cursor) >= 30 * 60 {
            let rest = span(five.timeIntervalSince(cursor)).replacingOccurrences(of: #"(h \d+) min"#, with: "$1", options: .regularExpression)
            items.append(.free(shown.isEmpty ? "Free until 5:00" : "\(rest) free until 5:00", cursor))
        }
        return items
    }

    private var large: some View {
        let look = Look(scheme)
        let today = snap.events(on: now)
        let timed = today.filter { !$0.allDay }
        let allDay = today.filter(\.allDay)
        let items = agenda(timed)
        let rows = tasks.prefix(3)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(now.formatted(.dateTime.weekday(.wide).day())).font(.wHead).foregroundStyle(look.p.parchment)
                Text(allDay.first.map { $0.title } ?? "\(today.count) event\(today.count == 1 ? "" : "s")")
                    .font(.wMeta).foregroundStyle(look.secondary).lineLimit(1)
                StaleLine(snap: snap, now: now)
                Spacer(minLength: 0)
                PlusButton()
            }
            ForEach(items) { item in
                switch item {
                case .event(let e): eventRow(e, look)
                case .now:
                    HStack(spacing: 6) {
                        Text(now.clockOnly).font(.wTiny.weight(.bold)).frame(width: 40, alignment: .trailing)
                        Rectangle().frame(height: 2)
                    }
                    .foregroundStyle(look.p.brass).widgetAccentable()
                case .free(let text, _):
                    HStack(spacing: 8) {
                        Text(text).font(.wTiny).foregroundStyle(look.secondary).fixedSize()
                        Line().stroke(look.p.hairline, style: StrokeStyle(lineWidth: 1, dash: [3, 3])).frame(height: 1)
                    }
                    .padding(.leading, 48)
                }
            }
            Spacer(minLength: 2)
            if !rows.isEmpty {
                Divider().overlay(look.p.hairline)
                ForEach(rows) { TaskRow(task: $0, now: now, trailing: dueText($0, now)) }
            }
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func eventRow(_ e: WidgetEvent, _ look: Look) -> some View {
        let on = e.start <= now
        return Link(destination: DeepLink.event(e.id).url) {
            HStack(spacing: 8) {
                Text(e.start.clockOnly).font(.wTiny).foregroundStyle(look.secondary).frame(width: 40, alignment: .trailing)
                Capsule().fill(look.color(e)).frame(width: 3).widgetAccentable()
                VStack(alignment: .leading, spacing: 0) {
                    Text(e.title).font(.wHead).foregroundStyle(look.p.parchment).privacySensitive(!snap.showTitlesWhenLocked)
                    Text([e.account, on ? "until \(e.end.clockOnly)" : e.where_].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.wTiny).foregroundStyle(look.ink(e))
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, on ? 3 : 0)
            .background(on ? look.color(e).opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 7))
        }
    }
}

private struct Line: Shape {
    func path(in r: CGRect) -> Path {
        Path { $0.move(to: CGPoint(x: r.minX, y: r.midY)); $0.addLine(to: CGPoint(x: r.maxX, y: r.midY)) }
    }
}
