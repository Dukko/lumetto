// What Siri, Spotlight and the Action button can ask of Lumetto. Built into the app only, so the
// app's own Store does the work. The two questions only read: they never send what is waiting.
import AppIntents
import Foundation

struct QuickCaptureIntent: AppIntent {
    static let title: LocalizedStringResource = "Capture"
    static let description = IntentDescription("Add an event, reminder or card from one sentence.")
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresAuthentication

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
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresAuthentication

    @Dependency private var store: Store

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let events = await store.glance()?.events else {
            return .result(dialog: "I couldn’t load your calendar.")
        }
        guard let event = events.nextMeeting(after: .now), let start = event.startDate, let end = event.endDate else {
            return .result(dialog: "No more meetings today.")
        }
        let name = event.summary ?? "Untitled event"
        if start <= .now { return .result(dialog: "\(name) is on until \(end.clock). \(event.accountWord) calendar.") }
        let minutes = max(1, Int(start.timeIntervalSinceNow / 60))
        let wait = minutes < 60 ? "in \(minutes) minutes" : "in \(minutes / 60) hours \(minutes % 60) minutes"
        return .result(dialog: "\(name) at \(start.clock), \(wait). \(event.accountWord) calendar.")
    }
}

struct GotTimeIntent: AppIntent {
    static let title: LocalizedStringResource = "Got time"
    static let description = IntentDescription("Tasks that fit the time you have.")
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresAuthentication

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

struct LumettoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: QuickCaptureIntent(),
                    phrases: ["Capture in \(.applicationName)", "Add to \(.applicationName)"],
                    shortTitle: "Capture", systemImageName: "plus.circle")
        AppShortcut(intent: UpNextIntent(),
                    phrases: ["What's next in \(.applicationName)", "Up next in \(.applicationName)"],
                    shortTitle: "What’s next", systemImageName: "calendar.badge.clock")
        AppShortcut(intent: GotTimeIntent(),
                    phrases: ["Got time in \(.applicationName)", "What fits in \(.applicationName)"],
                    shortTitle: "Got time", systemImageName: "hourglass")
    }
}
