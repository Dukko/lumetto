// What Siri, Spotlight and the Action button can ask of Lumetto. Built into the app only, so the
// app's own Store does the work. The two questions only read: they never send what is waiting.
import AppIntents
import Foundation
import MapKit
import UIKit

private func spokenTitle(_ summary: String?, fallback: String = "Untitled meeting") -> String {
    let trimmed = (summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? fallback : trimmed
}

struct QuickCaptureIntent: AppIntent {
    static let title: LocalizedStringResource = "Capture"
    static let description = IntentDescription("Add an event, reminder or card from one sentence.")
    static let authenticationPolicy = IntentAuthenticationPolicy.alwaysAllowed

    @Parameter(title: "Text", requestValueDialog: "What should I capture?") var text: String
    @Dependency private var store: Store

    static var parameterSummary: some ParameterSummary { Summary("Capture \(\.$text)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { throw $text.needsValueError("What should I capture?") }
        await store.enableEventKit(requestIfUndetermined: false)
        let waiting = store.pending.count

        // The on-device model, as in Quick capture. It can misread, so ask before saving.
        if SmartCapture.isAvailable && !line.contains("#") {
            var items = (try? await SmartCapture.parse(line)) ?? []
            for i in items.indices where items[i].kind == .card { items[i].listID = store.boards.first?.lists?.first?.id }
            if !items.isEmpty {
                let read = items.map(Self.describe).joined(separator: ". ")
                try await requestConfirmation(actionName: .add, dialog: "\(read). Add?")
                let failed = await store.add(items)
                guard failed.isEmpty else {
                    return .result(dialog: "I couldn’t save \(failed.map(\.title).joined(separator: ", ")).")
                }
                return .result(dialog: store.pending.count > waiting ? "Saved. It will send when you’re online." : "Added.")
            }
        }

        do {
            let queued = try await store.deliver("POST", "/capture", ["text": line, "defaultAccount": NewItemDefaults.account])
            return .result(dialog: queued ? "Saved. It will send when you’re online." : "Added.")
        } catch where Self.neverArrived(error) && store.usingEventKit {
            // Nothing reached the server, so keeping it as a reminder can't make two.
            let kept = await store.createReminder(title: line, listId: NewItemDefaults.reminderList, due: nil, allDay: false)
            return .result(dialog: kept ? "I couldn’t reach Lumetto, so I kept it as a reminder." : "I couldn’t save that.")
        }
    }

    private static func describe(_ item: CaptureItem) -> String {
        guard item.hasDate else { return "\(item.kind.rawValue): \(item.title)" }
        let day = item.start.formatted(.dateTime.weekday(.wide).month().day())
        return "\(item.kind.rawValue): \(item.title), \(day)" + (item.allDay ? "" : " at \(item.start.clock)")
    }

    private static func neverArrived(_ error: Error) -> Bool {
        if error is NeedsSignIn { return true }
        let unreachable: [URLError.Code] = [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed]
        return (error as? URLError).map { unreachable.contains($0.code) } == true
    }
}

struct UpNextIntent: AppIntent {
    static let title: LocalizedStringResource = "What’s next"
    static let description = IntentDescription("Your current or next meeting today.")
    static let authenticationPolicy = IntentAuthenticationPolicy.alwaysAllowed

    @Dependency private var store: Store

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let events = await store.glance()?.events else {
            return .result(dialog: "I couldn’t load your calendar.")
        }
        guard let event = events.nextMeeting(after: .now), let start = event.startDate, let end = event.endDate else {
            return .result(dialog: "No more meetings today.")
        }
        let name = spokenTitle(event.summary, fallback: "Untitled event")
        let place = event.shortLocation.map { ", at \($0)" } ?? ""
        if start <= .now { return .result(dialog: "\(name) is on until \(end.clock)\(place). \(event.accountWord) calendar.") }
        let minutes = max(1, Int(start.timeIntervalSinceNow / 60))
        let wait = minutes < 60 ? "in \(minutes) minutes" : "in \(minutes / 60) hours \(minutes % 60) minutes"
        return .result(dialog: "\(name) at \(start.clock), \(wait)\(place). \(event.accountWord) calendar.")
    }
}

struct GotTimeIntent: AppIntent {
    static let title: LocalizedStringResource = "Got time"
    static let description = IntentDescription("Tasks that fit the time you have.")
    static let authenticationPolicy = IntentAuthenticationPolicy.alwaysAllowed

    @Parameter(title: "Minutes", default: 15, inclusiveRange: (5, 240), requestValueDialog: "How many minutes do you have?")
    var minutes: Int
    @Dependency private var store: Store

    static var parameterSummary: some ParameterSummary { Summary("What fits in \(\.$minutes) minutes") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let overview = await store.glance()?.overview
        // Straight from the phone's Reminders when allowed, so it works offline too.
        let reminders = await EventKitReminders().fetch()?.items ?? overview?.reminders?.items ?? []
        let cards = overview?.trello?.cards ?? []
        let shown = reminders.filter { !store.hiddenLists.contains(Store.reminderKey($0.listId ?? "")) }
        let listed = cards.filter { !store.hiddenLists.contains(Store.trelloKey($0.listId ?? "")) }
        // Estimate a few that have none yet, on the device.
        let open = Store.gotTime(minutes, reminders: shown, cards: listed).all
        for task in open.filter({ GotTime.estimate($0.title, notes: $0.notes) == nil }).prefix(8) {
            await GotTime.guess(task.title, notes: task.notes)
        }
        let found = Store.gotTime(minutes, reminders: shown, cards: listed)
        let fits = (found.now + found.ahead).prefix(3).map(\.title)
        guard !fits.isEmpty else { return .result(dialog: "Nothing on your lists fits \(minutes) minutes.") }
        return .result(dialog: "For \(minutes) minutes: \(fits.joined(separator: "; ")).")
    }
}

struct CommuteBriefIntent: AppIntent {
    static let title: LocalizedStringResource = "Commute brief"
    static let description = IntentDescription("A short spoken summary of your upcoming meetings today.")
    static let authenticationPolicy = IntentAuthenticationPolicy.alwaysAllowed

    @Dependency private var store: Store

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let events = await store.glance()?.events else {
            return .result(dialog: "I couldn’t load your calendar.")
        }
        let brief = await SmartCapture.commuteBrief(from: events)
        return .result(dialog: "\(brief)")
    }
}

struct NavigateToNextMeetingIntent: AppIntent {
    static let title: LocalizedStringResource = "Navigate to next meeting"
    static let description = IntentDescription("Start driving directions in Apple Maps to your next meeting's location.")
    static let authenticationPolicy = IntentAuthenticationPolicy.alwaysAllowed
    static let supportedModes: IntentModes = .background

    @Dependency private var store: Store

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let events = await store.glance()?.events else {
            return .result(dialog: "I couldn’t load your calendar.")
        }
        let next = events.nextMeeting(after: .now)
        let target = (next?.physicalLocation != nil ? next : nil) ?? events.nextNavigableMeeting(after: .now)
        guard let target, let address = target.physicalLocation else {
            if let next, let host = next.meetingURL?.host(), let start = next.startDate {
                let service = host.contains("zoom") ? "Zoom" : host.contains("meet") ? "Google Meet" : "Teams"
                let nextName = spokenTitle(next.summary, fallback: "Your next meeting")
                return .result(dialog: "\(nextName) at \(start.clock) is online on \(service) with no street address.")
            }
            return .result(dialog: "No upcoming meetings today have a street address.")
        }
        let label = target.shortLocation ?? address
        let meetingName = spokenTitle(target.summary, fallback: "your meeting")
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = address
        if let item = (try? await MKLocalSearch(request: request).start())?.mapItems.first {
            item.name = item.name ?? label
            if item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving]) {
                return .result(dialog: "Starting directions to \(label) for \(meetingName).")
            }
        }
        var components = URLComponents()
        components.scheme = "maps"
        components.queryItems = [
            URLQueryItem(name: "daddr", value: address),
            URLQueryItem(name: "dirflg", value: "d"),
        ]
        if let mapsURL = components.url, await UIApplication.shared.open(mapsURL) {
            return .result(dialog: "Starting directions to \(label) for \(meetingName).")
        }
        return .result(dialog: "I couldn’t open Apple Maps for \(label).")
    }
}

struct StartDriveActivityIntent: AppIntent {
    static let title: LocalizedStringResource = "Start drive Live Activity"
    static let description = IntentDescription("Start your next meeting Live Activity for CarPlay. Useful in a CarPlay connection automation.")
    static let authenticationPolicy = IntentAuthenticationPolicy.alwaysAllowed
    static let isDiscoverable = true

    @Dependency private var store: Store

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let events = await store.glance()?.events ?? store.events
        switch await LiveMeeting.startForDrive(store, events: events) {
        case .started(let event):
            let name = spokenTitle(event.summary, fallback: "your meeting")
            if let start = event.startDate, start <= .now, let end = event.endDate {
                return .result(dialog: "Started Live Activity for \(name), on until \(end.clock).")
            }
            if let start = event.startDate {
                return .result(dialog: "Started Live Activity for \(name) at \(start.clock).")
            }
            return .result(dialog: "Started Live Activity for \(name).")
        case .noUpcomingMeeting:
            return .result(dialog: "No meetings coming up in the next 90 minutes.")
        case .activitiesDisabled:
            return .result(dialog: "Live Activities are turned off for Lumetto in Settings.")
        case .failed(let event):
            let name = spokenTitle(event.summary, fallback: "your meeting")
            return .result(dialog: "Couldn’t start a Live Activity for \(name). Open Lumetto and try again.")
        }
    }
}

struct LumettoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: QuickCaptureIntent(),
                    phrases: ["Capture in \(.applicationName)", "Add to \(.applicationName)"],
                    shortTitle: "Capture", systemImageName: "plus.circle")
        AppShortcut(intent: UpNextIntent(),
                    phrases: ["What's next in \(.applicationName)", "Up next in \(.applicationName)"],
                    shortTitle: "What’s next", systemImageName: "calendar.badge.clock")
        AppShortcut(intent: CommuteBriefIntent(),
                    phrases: ["Brief my day in \(.applicationName)", "Commute brief in \(.applicationName)"],
                    shortTitle: "Commute brief", systemImageName: "car")
        AppShortcut(intent: NavigateToNextMeetingIntent(),
                    phrases: ["Navigate to my next meeting in \(.applicationName)", "Drive to my next meeting in \(.applicationName)"],
                    shortTitle: "Navigate next", systemImageName: "map")
        AppShortcut(intent: GotTimeIntent(),
                    phrases: ["Got time in \(.applicationName)", "What fits in \(.applicationName)"],
                    shortTitle: "Got time", systemImageName: "hourglass")
    }
}
