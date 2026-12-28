#if os(iOS)
import SwiftUI
import WidgetKit

/// Glance-first small widget designed for CarPlay Dashboard, StandBy, and HomeView:
/// countdown, title, and destination (or time range) with zero video-join pills.
struct DriveNextWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "drivenext", provider: Provider()) { entry in
            Frame(link: entry.snap.signedOut ? .today : Self.driveLink(entry.snap, entry.date)) { _ in
                DriveNextView(snap: entry.snap, now: entry.date)
            }
        }
        .configurationDisplayName("Drive — Up next")
        .description("Glanceable next meeting and destination for CarPlay and HomeView.")
        .supportedFamilies([.systemSmall])
    }

    private static func driveLink(_ snap: Snapshot, _ now: Date) -> DeepLink {
        let up = UpNext(snap, now)
        return (up.current ?? up.next ?? up.tomorrow).map { .event($0.id) } ?? .today
    }
}

struct DriveNextView: View {
    let snap: Snapshot
    let now: Date
    @Environment(\.colorScheme) private var scheme
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var adaptiveForeground: Bool { !showsBackground || renderingMode != .fullColor }
    private var redactTitles: Bool { !snap.showTitlesWhenLocked }

    private func primaryInk(_ look: Look) -> AnyShapeStyle {
        adaptiveForeground ? AnyShapeStyle(.primary) : AnyShapeStyle(look.p.parchment)
    }

    private func secondaryInk(_ look: Look) -> AnyShapeStyle {
        adaptiveForeground ? AnyShapeStyle(.secondary) : AnyShapeStyle(look.secondary)
    }

    private func accentInk(_ look: Look) -> AnyShapeStyle {
        adaptiveForeground ? AnyShapeStyle(.primary) : AnyShapeStyle(look.p.brass)
    }

    var body: some View {
        let look = Look(scheme)
        let up = UpNext(snap, now)
        VStack(alignment: .leading, spacing: 6) {
            if snap.signedOut {
                Text("Sign in")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(primaryInk(look))
                Text("Open Lumetto on iPhone.")
                    .font(.footnote)
                    .foregroundStyle(secondaryInk(look))
            } else if snap.unreachable {
                Text("Offline")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(primaryInk(look))
                Text("Server unreachable")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(secondaryInk(look))
                Spacer(minLength: 0)
            } else if let event = up.current ?? up.next {
                let status = up.current != nil
                    ? "Now · \(span(event.end.timeIntervalSince(now))) left"
                    : "In \(span(event.start.timeIntervalSince(now)))"
                Text(status)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(accentInk(look))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .widgetAccentable()
                Text(event.title)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(primaryInk(look))
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .privacySensitive(redactTitles)
                Spacer(minLength: 0)
                footer(for: event, look: look)
            } else {
                Text("Free today")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(accentInk(look))
                    .widgetAccentable()
                if let event = up.tomorrow {
                    Text(event.title)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(primaryInk(look))
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                        .privacySensitive(redactTitles)
                    Spacer(minLength: 0)
                    Text("Tomorrow · \(event.start.clockOnly)")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(secondaryInk(look))
                        .lineLimit(1)
                } else {
                    Text("Nothing scheduled")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(secondaryInk(look))
                    Spacer(minLength: 0)
                }
            }
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func footer(for event: WidgetEvent, look: Look) -> some View {
        if let short = event.shortPhysicalPlace {
            Label(short, systemImage: "mappin.and.ellipse")
                .font(.footnote.weight(.medium))
                .foregroundStyle(secondaryInk(look))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .privacySensitive(redactTitles)
        } else {
            Text("\(event.start.clockOnly) – \(event.end.clockOnly)")
                .font(.footnote.weight(.medium))
                .foregroundStyle(secondaryInk(look))
                .lineLimit(1)
        }
    }
}
#endif
