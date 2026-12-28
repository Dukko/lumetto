// The Live Activity for the meeting that is on or about to be. All local: no push, no alerts. iOS
// only lets the app start one while it is in front; updating and ending also work in a refresh.
import ActivityKit
import Foundation

@MainActor
enum LiveMeeting {
    enum DriveStartResult {
        case started(Event)
        case noUpcomingMeeting
        case activitiesDisabled
        case failed(Event)
    }

    nonisolated static let driveLead: TimeInterval = 90 * 60
    /// The one already started, so that swiping it away is respected.
    private static let startedKey = "liveMeeting.started"
    /// Active event explicitly started for a drive/CarPlay automation, so `sync` keeps it visible past the default lead.
    private static let driveEventKey = "liveMeeting.driveEvent"

    static func sync(_ store: Store, canStart: Bool, lead: TimeInterval = 30 * 60, now: Date = .now) async {
        // Only when what is loaded includes today. Otherwise what is showing is left alone.
        let away = Calendar.current.dateComponents([.day], from: now, to: store.anchor).day ?? 0
        guard store.data.calendar != nil, abs(away) < Store.loadedMargin else { return }

        let imminent = store.events.imminentMeeting(at: now, within: lead)
        let activities = Activity<MeetingActivityAttributes>.activities
        let activeDriveKey = UserDefaults.standard.string(forKey: driveEventKey)
        let preservedDriveEvent: Event? = {
            guard imminent == nil, let activeDriveKey,
                  activities.contains(where: { $0.attributes.eventKey == activeDriveKey }),
                  let driveEvent = store.events.imminentMeeting(at: now, within: max(lead, driveLead)),
                  driveEvent.key == activeDriveKey else { return nil }
            return driveEvent
        }()
        let targetEvent = imminent ?? preservedDriveEvent
        if targetEvent == nil || targetEvent?.key != activeDriveKey {
            UserDefaults.standard.removeObject(forKey: driveEventKey)
        }

        let showTitles = store.showTitlesWhenLocked
        var showing = false
        for activity in activities {
            // iCloud events arrive after the rest at launch; don't end theirs before they have.
            if store.useICloud && store.iCloudEvents.isEmpty && activity.attributes.eventKey.hasPrefix("icloud:")
                && activity.content.state.end > now { showing = true; continue }
            guard let targetEvent, !showing, activity.attributes.eventKey == targetEvent.key else {
                await activity.end(nil, dismissalPolicy: .immediate)
                continue
            }
            showing = true
            let content = content(targetEvent, now: now, showTitleWhenLocked: showTitles)
            if activity.content.state != content.state || activity.content.staleDate != content.staleDate {
                await activity.update(content)
            }
        }
        guard let imminent, !showing, canStart, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let started = "\(imminent.key)|\(imminent.start ?? "")"
        guard UserDefaults.standard.string(forKey: startedKey) != started else { return }
        let attributes = MeetingActivityAttributes(eventKey: imminent.key, account: imminent.accountWord)
        if (try? Activity.request(attributes: attributes, content: content(imminent, now: now, showTitleWhenLocked: showTitles), pushType: nil)) != nil {
            UserDefaults.standard.set(started, forKey: startedKey)
        }
    }

    /// Starts or refreshes the Live Activity explicitly for a CarPlay connection automation.
    @discardableResult
    static func startForDrive(_ store: Store, events: [Event]? = nil, lead: TimeInterval = driveLead, now: Date = .now) async -> DriveStartResult {
        let sourceEvents = events ?? store.events
        guard let event = sourceEvents.imminentMeeting(at: now, within: lead) else { return .noUpcomingMeeting }
        let showTitles = store.showTitlesWhenLocked
        let content = content(event, now: now, showTitleWhenLocked: showTitles)
        var showing = false
        for activity in Activity<MeetingActivityAttributes>.activities {
            if !showing && activity.attributes.eventKey == event.key {
                showing = true
                await activity.update(content)
            } else {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        if showing {
            UserDefaults.standard.set(event.key, forKey: driveEventKey)
            return .started(event)
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return .activitiesDisabled }
        let attributes = MeetingActivityAttributes(eventKey: event.key, account: event.accountWord)
        guard (try? Activity.request(attributes: attributes, content: content, pushType: nil)) != nil else {
            return .failed(event)
        }
        UserDefaults.standard.set("\(event.key)|\(event.start ?? "")", forKey: startedKey)
        UserDefaults.standard.set(event.key, forKey: driveEventKey)
        return .started(event)
    }

    /// Updates title-redaction state on any active Live Activity regardless of loaded calendar window.
    static func updatePrivacy(showTitles: Bool) async {
        for activity in Activity<MeetingActivityAttributes>.activities {
            guard activity.content.state.showTitleWhenLocked != showTitles else { continue }
            var state = activity.content.state
            state.showTitleWhenLocked = showTitles
            await activity.update(ActivityContent(state: state, staleDate: activity.content.staleDate))
        }
    }

    private static func content(_ event: Event, now: Date, showTitleWhenLocked: Bool) -> ActivityContent<MeetingActivityAttributes.ContentState> {
        let start = event.startDate ?? now, end = event.endDate ?? now
        let state = MeetingActivityAttributes.ContentState(title: event.summary ?? "Untitled", start: start, end: end,
                                                           join: event.meetingURL, location: event.shortLocation,
                                                           showTitleWhenLocked: showTitleWhenLocked)
        // Going stale redraws it: once as the meeting starts, then as it ends.
        return ActivityContent(state: state, staleDate: start > now ? start : end)
    }

    /// For signing out.
    static func endAll() {
        UserDefaults.standard.removeObject(forKey: startedKey)
        UserDefaults.standard.removeObject(forKey: driveEventKey)
        Task {
            for activity in Activity<MeetingActivityAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }
}
