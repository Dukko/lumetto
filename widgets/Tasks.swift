import SwiftUI
import WidgetKit

struct TasksWidgetView: View {
    let snap: Snapshot
    let now: Date
    let family: WidgetFamily
    var source: (key: String, name: String)? = nil
    @Environment(\.colorScheme) private var scheme

    private var all: [WidgetTask] { snap.due(at: now, filter: source?.key) }
    private var open: [WidgetTask] { all.filter { !$0.checked } }

    var body: some View {
        switch family {
        #if os(iOS)
        case .accessoryRectangular: rectangular
        case .accessoryCircular: circular
        #endif
        case .systemSmall: small
        case .systemMedium: medium
        default: large
        }
    }

    private var empty: some View { Message(title: "All done", text: "Nothing overdue or due today.") }

    private var small: some View {
        let look = Look(scheme)
        let late = open.count { $0.overdue(at: now) }
        return VStack(alignment: .leading, spacing: 8) {
            if snap.signedOut {
                SignedOut()
            } else if all.isEmpty {
                empty
            } else {
                HStack(spacing: 8) {
                    Text("\(open.count)").font(.largeTitle.weight(.bold)).foregroundStyle(look.p.parchment)
                        .monospacedDigit().widgetAccentable()
                    VStack(alignment: .leading, spacing: 0) {
                        Text("to do").font(.wHead).foregroundStyle(look.p.parchment)
                        if late > 0 { Text("\(late) overdue").font(.wMeta.weight(.medium)).foregroundStyle(look.p.danger) }
                        StaleLine(snap: snap, now: now)
                    }
                }
                Spacer(minLength: 0)
                ForEach(all.prefix(2)) { TaskRow(task: $0, now: now, detail: dueText($0, now)) }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func header(_ subtitle: String) -> some View {
        let look = Look(scheme)
        return HStack(spacing: 8) {
            Text("Tasks").font(.wHead).foregroundStyle(look.p.parchment)
            Text(subtitle).font(.wMeta).foregroundStyle(look.secondary).lineLimit(1)
            StaleLine(snap: snap, now: now)
            Spacer(minLength: 0)
            PlusButton()
        }
    }

    private var medium: some View {
        VStack(alignment: .leading, spacing: 8) {
            if snap.signedOut {
                SignedOut()
            } else {
                header(source.map { "\($0.name) · \(open.count) to do" } ?? "\(open.count) to do")
                if all.isEmpty {
                    empty
                } else {
                    ForEach(all.prefix(3)) { t in
                        TaskRow(task: t, now: now, trailing: [dueText(t, now), t.progress.map { "\($0.done)/\($0.total)" }]
                            .compactMap { $0 }.joined(separator: " · "))
                        .frame(maxHeight: .infinity)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var large: some View {
        let look = Look(scheme)
        // Room for six rows under the two section headings.
        let shown = Array(all.prefix(6))
        let late = shown.filter { $0.overdue(at: now) && !$0.checked }
        let today = shown.filter { !$0.overdue(at: now) || $0.checked }
        return VStack(alignment: .leading, spacing: 6) {
            if snap.signedOut {
                SignedOut()
            } else {
                header(source?.name ?? "All lists")
                if all.isEmpty {
                    empty
                } else {
                    if !late.isEmpty {
                        Text("Overdue").font(.wMeta.weight(.semibold)).foregroundStyle(look.p.danger)
                        ForEach(late) { row($0) }
                    }
                    if !today.isEmpty {
                        Text("Today").font(.wMeta.weight(.semibold)).foregroundStyle(look.secondary).padding(.top, 2)
                        ForEach(today) { row($0) }
                    }
                    if all.count > shown.count {
                        Link(destination: DeepLink.tasks.url) {
                            Text("\(all.count - shown.count) more").font(.wTiny).foregroundStyle(look.secondary)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func row(_ t: WidgetTask) -> some View {
        TaskRow(task: t, now: now, detail: t.checked ? "Done" : [t.source, dueText(t, now), t.progress.map { "\($0.done) of \($0.total)" }]
            .compactMap { $0 }.joined(separator: " · "))
    }

    #if os(iOS)
    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            if snap.signedOut {
                Text("Open Lumetto to sign in").font(.headline)
            } else if open.isEmpty {
                Text("All done").font(.headline)
                Text("Nothing due today").font(.caption)
            } else {
                ForEach(open.prefix(3)) { t in
                    Label {
                        Text(t.title).privacySensitive()
                    } icon: {
                        Image(systemName: t.card ? "square" : "circle").widgetAccentable()
                    }
                    .font(.caption.weight(.semibold))
                }
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: -2) {
                Text(snap.signedOut ? "–" : "\(open.count)").font(.title2.weight(.bold)).monospacedDigit()
                Text("to do").font(.caption2)
            }
        }
        .accessibilityElement(children: .combine)
    }
    #endif
}
