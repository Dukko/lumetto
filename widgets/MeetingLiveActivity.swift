// The meeting on the Lock Screen and in the Dynamic Island. LiveMeeting in the app starts it.
#if os(iOS)
import ActivityKit
import SwiftUI
import WidgetKit

struct MeetingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MeetingActivityAttributes.self) { context in
            MeetingLockScreen(context: context)
        } dynamicIsland: { context in
            let meeting = context.state
            let brass = Look(.dark).p.brass
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(context.attributes.account).font(.caption.weight(.semibold)).foregroundStyle(brass)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    MeetingClock(meeting: meeting).frame(maxWidth: 110, alignment: .trailing)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    let redact = !(meeting.showTitleWhenLocked == true)
                    let place = meeting.location?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let hasPlace = !(place ?? "").isEmpty
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(meeting.title).font(.headline).lineLimit(2).privacySensitive(redact)
                            if let place, hasPlace {
                                Label(place, systemImage: "mappin.and.ellipse")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(brass)
                                    .lineLimit(1)
                                    .privacySensitive(redact)
                            }
                        }
                        Spacer(minLength: 8)
                        if let join = meeting.join, !hasPlace { JoinLink(url: join, tint: brass, ink: .black) }
                    }
                }
            } compactLeading: {
                Image(systemName: "calendar").foregroundStyle(brass).accessibilityLabel("Meeting")
            } compactTrailing: {
                MeetingClock(meeting: meeting, compact: true).frame(maxWidth: 52)
            } minimal: {
                Image(systemName: "calendar").foregroundStyle(brass).accessibilityLabel("Meeting")
            }
            .widgetURL(DeepLink.event(context.attributes.eventKey).url)
            .keylineTint(brass)
        }
    }
}

private struct MeetingLockScreen: View {
    let context: ActivityViewContext<MeetingActivityAttributes>
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let look = Look(scheme)
        let meeting = context.state
        let redact = !(meeting.showTitleWhenLocked == true)
        let place = meeting.location?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasPlace = !(place ?? "").isEmpty
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(context.attributes.account).font(.caption.weight(.semibold)).foregroundStyle(look.p.brass)
                Spacer()
                MeetingClock(meeting: meeting)
            }
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(meeting.title).font(.headline).lineLimit(2).privacySensitive(redact)
                    if let place, hasPlace {
                        Label(place, systemImage: "mappin.and.ellipse")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(look.p.brass)
                            .lineLimit(1)
                            .privacySensitive(redact)
                    }
                    Text("\(meeting.start.short) – \(meeting.end.short)").font(.caption).foregroundStyle(look.secondary)
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
                if let join = meeting.join, !hasPlace { JoinLink(url: join, tint: look.p.brass, ink: look.onBrass) }
            }
        }
        .padding(14)
        .foregroundStyle(look.p.parchment)
        .activityBackgroundTint(look.p.canvas)
        .widgetURL(DeepLink.event(context.attributes.eventKey).url)
    }
}

/// "Starts in 12:00", then "Ends in 29:00", said in words so it doesn't rest on color.
private struct MeetingClock: View {
    let meeting: MeetingActivityAttributes.ContentState
    var compact = false

    var body: some View {
        let now = Date.now
        if now >= meeting.end {
            Text("Ended").font(.caption)
        } else {
            let started = now >= meeting.start
            let timer = Text(timerInterval: now...(started ? meeting.end : meeting.start), countsDown: true)
            Group {
                if compact { timer } else { Text("\(started ? "Ends in" : "Starts in") \(timer)") }
            }
            .font(.caption).monospacedDigit().multilineTextAlignment(.trailing).lineLimit(1)
        }
    }
}

/// Opens the app, which passes the link on to the meeting's own app.
private struct JoinLink: View {
    let url: URL
    let tint: Color
    let ink: Color

    var body: some View {
        Link(destination: DeepLink.join(url).url) {
            Label("Join", systemImage: "video.fill").font(.subheadline.weight(.semibold))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(tint, in: Capsule()).foregroundStyle(ink)
        }
    }
}
#endif
