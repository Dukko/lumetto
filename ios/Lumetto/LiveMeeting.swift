// The Live Activity for the meeting that is on or about to be. All local: no push, no alerts. iOS
// only lets the app start one while it is in front; updating and ending also work in a refresh.
import ActivityKit
import Foundation

@MainActor
enum LiveMeeting {
    /// The one already started, so that swiping it away is respected.
    private static let startedKey = "liveMeeting.started"

    static func sync(_ store: Store, canStart: Bool, now: Date = .now) async {
        // Only when what is loaded includes today. Otherwise what is showing is left alone.
        let away = Calendar.current.dateComponents([.day], from: now, to: store.anchor).day ?? 0
        guard store.data.calendar != nil, abs(away) < Store.loadedMargin else { return }

        let event = store.events.imminentMeeting(at: now)
        var showing = false
        for activity in Activity<MeetingActivityAttributes>.activities {
            // iCloud events arrive after the rest at launch; don't end theirs before they have.
            if store.useICloud && store.iCloudEvents.isEmpty && activity.attributes.eventKey.hasPrefix("icloud:")
                && activity.content.state.end > now { showing = true; continue }
            guard let event, !showing, activity.attributes.eventKey == event.key else {
                await activity.end(nil, dismissalPolicy: .immediate)
                continue
            }
            showing = true
            let content = content(event, now: now)
            if activity.content.state != content.state || activity.content.staleDate != content.staleDate {
                await activity.update(content)
            }
        }
        guard let event, !showing, canStart, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let started = "\(event.key)|\(event.start ?? "")"
        guard UserDefaults.standard.string(forKey: startedKey) != started else { return }
        let attributes = MeetingActivityAttributes(eventKey: event.key, account: event.accountWord)
        if (try? Activity.request(attributes: attributes, content: content(event, now: now), pushType: nil)) != nil {
            UserDefaults.standard.set(started, forKey: startedKey)
        }
    }

    private static func content(_ event: Event, now: Date) -> ActivityContent<MeetingActivityAttributes.ContentState> {
        let start = event.startDate ?? now, end = event.endDate ?? now
        let state = MeetingActivityAttributes.ContentState(title: event.summary ?? "Untitled", start: start, end: end,
                                                           join: event.meetingURL)
        // Going stale redraws it: once as the meeting starts, then as it ends.
        return ActivityContent(state: state, staleDate: start > now ? start : end)
    }

    /// For signing out.
    static func endAll() {
        UserDefaults.standard.removeObject(forKey: startedKey)
        Task {
            for activity in Activity<MeetingActivityAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }
}
