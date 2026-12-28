import SwiftUI
import WidgetKit

/// The meeting going on, else the next one today, else tomorrow's first.
struct UpNext {
    var current: WidgetEvent?
    var next: WidgetEvent?
    var later: WidgetEvent?
    var tomorrow: WidgetEvent?

    init(_ snap: Snapshot, _ now: Date) {
        let timed = { (day: Date) in snap.events(on: day).filter { !$0.allDay && !$0.ooo } }
        let today = timed(now).filter { $0.end > now }
        current = today.first { $0.start <= now }
        let ahead = today.filter { $0.start > now }
        next = ahead.first
        later = ahead.dropFirst().first
        if current == nil && next == nil {
            tomorrow = timed(Calendar.current.date(byAdding: .day, value: 1, to: now)!).first
        }
    }

    /// Tapping joins the meeting that is on, or opens the event shown.
    var link: DeepLink {
        if let join = current?.join { return .join(join) }
        return (current ?? next ?? tomorrow).map { .event($0.id) } ?? .today
    }
}

struct UpNextView: View {
    let snap: Snapshot
    let now: Date
    let family: WidgetFamily
    @Environment(\.colorScheme) private var scheme
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var redactTitles: Bool { !snap.showTitlesWhenLocked }
    private var adaptiveForeground: Bool { !showsBackground || renderingMode != .fullColor }

    private func primaryInk(_ look: Look) -> AnyShapeStyle {
        adaptiveForeground ? AnyShapeStyle(.primary) : AnyShapeStyle(look.p.parchment)
    }

    private func secondaryInk(_ look: Look) -> AnyShapeStyle {
        adaptiveForeground ? AnyShapeStyle(.secondary) : AnyShapeStyle(look.secondary)
    }

    var body: some View {
        switch family {
        #if os(iOS)
        case .accessoryRectangular: rectangular
        case .accessoryCircular: circular
        case .accessoryInline: inline
        #endif
        default: small
        }
    }

    private var small: some View {
        let look = Look(scheme)
        let up = UpNext(snap, now)
        return VStack(alignment: .leading, spacing: 2) {
            if snap.signedOut {
                SignedOut()
            } else {
                StaleLine(snap: snap, now: now)
                if let event = up.current {
                    headline("Now · \(span(event.end.timeIntervalSince(now))) left", look)
                    title(event, look)
                    Text("until \(event.end.clockOnly)").font(.wMeta).foregroundStyle(secondaryInk(look))
                    AccountDot(event: event)
                    Spacer(minLength: 2)
                    if showsBackground && event.join != nil { Pill(text: "Join") }
                } else if let event = up.next {
                    headline("In \(span(event.start.timeIntervalSince(now)))", look).padding(.bottom, 4)
                    title(event, look)
                    Text("\(event.start.clockOnly) – \(event.end.clockOnly)").font(.wMeta).foregroundStyle(secondaryInk(look))
                    AccountDot(event: event)
                    Spacer(minLength: 2)
                    if let later = up.later {
                        Divider().overlay(adaptiveForeground ? AnyShapeStyle(.tertiary) : AnyShapeStyle(look.p.hairline))
                        Text("\(later.start.clockOnly) \(later.title)").font(.wMeta).foregroundStyle(secondaryInk(look))
                            .lineLimit(1).privacySensitive(redactTitles)
                    }
                } else {
                    headline("Free today", look)
                    Spacer(minLength: 4)
                    if let event = up.tomorrow {
                        Text("Tomorrow").font(.wMeta).foregroundStyle(secondaryInk(look))
                        title(event, look)
                        Text("\(event.start.clockOnly) – \(event.end.clockOnly)").font(.wMeta).foregroundStyle(secondaryInk(look))
                        AccountDot(event: event, place: false)
                    } else {
                        Text("Nothing tomorrow either").font(.wMeta).foregroundStyle(secondaryInk(look))
                    }
                }
            }
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func headline(_ text: String, _ look: Look) -> some View {
        Text(text).font(.wHead).foregroundStyle(adaptiveForeground ? AnyShapeStyle(.primary) : AnyShapeStyle(look.p.brass))
            .lineLimit(1).minimumScaleFactor(0.8).widgetAccentable()
    }
    private func title(_ event: WidgetEvent, _ look: Look) -> some View {
        Text(event.title).font(.wTitle).foregroundStyle(primaryInk(look)).lineLimit(2)
            .fixedSize(horizontal: false, vertical: true).privacySensitive(redactTitles)
    }

    #if os(iOS)
    private var rectangular: some View {
        let up = UpNext(snap, now)
        return VStack(alignment: .leading, spacing: 0) {
            if snap.signedOut {
                Text("Open Lumetto to sign in").font(.headline)
            } else if let e = up.current ?? up.next ?? up.tomorrow {
                Text(up.current != nil ? "Now · \(span(e.end.timeIntervalSince(now))) left"
                     : up.next != nil ? "In \(span(e.start.timeIntervalSince(now)))" : "Tomorrow")
                    .font(.caption).widgetAccentable()
                Text(e.title).font(.headline).privacySensitive(redactTitles)
                Text([e.start.clockOnly, e.where_].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption)
            } else {
                Text("Free today").font(.headline)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var circular: some View {
        let up = UpNext(snap, now)
        return ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                if let e = up.current ?? up.next, !snap.signedOut {
                    Text(up.current != nil ? e.end.clockOnly : e.start.clockOnly).font(.headline).monospacedDigit()
                    Text(e.title.prefix { $0 != " " }).font(.caption2).privacySensitive(redactTitles)
                } else {
                    Image(systemName: snap.signedOut ? "person.crop.circle.badge.exclamationmark" : "calendar").font(.title3)
                    Text(snap.signedOut ? "Sign in" : "Free").font(.caption2)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.7).padding(2)
        }
    }

    private var inline: some View {
        let up = UpNext(snap, now)
        let text: String = if snap.signedOut { "Open Lumetto to sign in" }
            else if let e = up.current { "\(e.title) until \(e.end.clockOnly)" }
            else if let e = up.next { "\(e.title) in \(span(e.start.timeIntervalSince(now)))" }
            else { "Free today" }
        return Label(text, systemImage: "calendar").privacySensitive(redactTitles)
    }
    #endif
}
