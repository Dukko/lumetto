// Alerts before events and when tasks are due, scheduled on this device, with buttons to join,
// finish or snooze. One cleared or acted on here is cleared on the other devices too, through the
// Lumetto server. Shared with the iOS app, so no AppKit or UIKit here.
import Combine
import SwiftUI
import UserNotifications

/// The switches, kept on this device.
enum AlertSetting {
    static let events = "alerts.events", lead = "alerts.lead", cards = "alerts.cards", reminders = "alerts.reminders"
    static let mutedCalendars = "alerts.mutedCalendars"
    /// Apple's Reminders app already alerts for reminders with a time, so ours start off.
    static let defaults: [String: Any] = [events: true, lead: 10, cards: true, reminders: false]
    static let leads = [0, 5, 10, 15, 30, 60]
}

/// The buttons on an alert. A click on the alert itself only clears it.
private enum AlertButton: String {
    case join, done, snoozeShort, snoozeHour, tomorrow

    private var action: UNNotificationAction {
        let title: String, icon: String
        var options: UNNotificationActionOptions = []
        switch self {
        case .join:
            (title, icon) = ("Join Meeting", "video")
            // An iPhone only opens a link from an app in front.
            #if os(iOS)
            options = .foreground
            #endif
        case .done:
            (title, icon) = ("Mark Done", "checkmark.circle")
            // Changes a card or reminder, so not from a locked screen without Face ID.
            options = .authenticationRequired
        case .snoozeShort: (title, icon) = ("Snooze 5 Minutes", "clock")
        case .snoozeHour: (title, icon) = ("Snooze 1 Hour", "clock")
        case .tomorrow: (title, icon) = ("Tomorrow at 9", "sunrise")
        }
        return UNNotificationAction(identifier: rawValue, title: title, options: options,
                                    icon: UNNotificationActionIcon(systemImageName: icon))
    }

    /// When a snooze pressed now should alert again.
    var again: Date? {
        switch self {
        case .snoozeShort: return .now + 5 * 60
        case .snoozeHour: return .now + 3600
        case .tomorrow:
            let cal = Calendar.current
            let day = cal.date(byAdding: .day, value: 1, to: .now)!
            return cal.date(bySettingHour: 9, minute: 0, second: 0, of: day)
        case .join, .done: return nil
        }
    }

    /// Which buttons an alert gets.
    enum Buttons: String, CaseIterable {
        case meeting = "lumetto.alert.meeting", event = "lumetto.alert", task = "lumetto.alert.task"

        var category: UNNotificationCategory {
            let buttons: [AlertButton] = switch self {
            case .meeting: [.join, .snoozeShort]
            case .event: [.snoozeShort]
            case .task: [.done, .snoozeHour, .tomorrow]
            }
            return UNNotificationCategory(identifier: rawValue, actions: buttons.map(\.action),
                                          intentIdentifiers: [], options: [.customDismissAction])
        }
    }
}

@MainActor
final class Alerts: NSObject, ObservableObject {
    static let shared = Alerts()

    /// The system has notifications switched off for Lumetto.
    @Published private(set) var blocked = false

    private struct Planned: Equatable {
        /// The same on every device, so a dismissal can name it.
        var id: String
        var title: String
        var body: String
        var at: Date
        var buttons = AlertButton.Buttons.task
        var link: URL?
    }
    private enum Kind: String, CaseIterable { case event, card, reminder }

    private static let prefix = "lumetto.alert."
    private static let linkKey = "link"
    private static let snoozeMark = "snooze:"
    /// The server has no place of its own for dismissals, so they go in a fixed number of
    /// preference entries, which keeps what it stores from growing.
    private static let slots: UInt64 = 512
    nonisolated static let slotPrefix = "alert/"
    private static let horizon: TimeInterval = 4 * 24 * 3600

    private let center = UNUserNotificationCenter.current()
    private let defaults = UserDefaults.standard
    private weak var store: Store?
    private var watching: AnyCancellable?
    private var planning = false
    private var planAgain = false
    private var lastPlanned: [Planned]?
    private var lastZoneID: String?
    /// Opens a meeting link. Each app sets this, since opening is AppKit's or UIKit's.
    var openLink: @MainActor (URL) -> Void = { _ in }

    /// Dismissed alerts and when, here or elsewhere.
    private var dismissed: [String: Double] {
        get { defaults.dictionary(forKey: "alerts.dismissed") as? [String: Double] ?? [:] }
        set { defaults.set(newValue, forKey: "alerts.dismissed") }
    }
    /// Snoozed alerts and when they alert again, set here or elsewhere.
    private var snoozed: [String: Double] {
        get { defaults.dictionary(forKey: "alerts.snoozed") as? [String: Double] ?? [:] }
        set { defaults.set(newValue, forKey: "alerts.snoozed") }
    }
    /// Dismissed or snoozed here and not yet told to the server.
    private var unsent: [String] {
        get { defaults.stringArray(forKey: "alerts.unsent") ?? [] }
        set { defaults.set(newValue, forKey: "alerts.unsent") }
    }

    override private init() {
        super.init()
        defaults.register(defaults: AlertSetting.defaults)
        center.delegate = self
        center.setNotificationCategories(Set(AlertButton.Buttons.allCases.map(\.category)))
    }

    func attach(_ store: Store, requestAuthorization: Bool = true) {
        guard self.store == nil else { return }
        self.store = store
        watching = store.objectWillChange
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] _ in Task { await self?.plan() } }
        if requestAuthorization {
            Task {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
                await plan()
            }
        }
    }

    @discardableResult
    func requestAuthorization() async -> Bool {
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        await plan()
        return granted
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    /// Takes in what was dismissed elsewhere, sends what was dismissed here, and schedules.
    func sync() async {
        await send()
        await fetch()
        await plan()
    }

    /// Forgets every alert, for signing out.
    func clear() {
        lastPlanned = nil
        lastZoneID = nil
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
        defaults.removeObject(forKey: "alerts.unsent")
        defaults.removeObject(forKey: "alerts.snoozed")
        defaults.removeObject(forKey: "alerts.version")
    }

    // MARK: Scheduling

    func plan() async {
        guard !planning else { planAgain = true; return }
        planning = true
        defer { planning = false }
        repeat {
            planAgain = false
            await planOnce()
        } while planAgain
    }

    private func planOnce() async {
        let status = await center.notificationSettings().authorizationStatus
        if blocked != (status == .denied) { blocked = status == .denied }
        guard let store else { return }
        let now = Date.now
        let done = dismissed
        var wanted: [Planned] = []
        // Kinds whose data is here. Alerts of the others are left as they are.
        var known: Set<Kind> = []
        /// Alerts for tasks since checked off, which have no reason to stay on screen.
        var finished: Set<String> = []

        // The store holds the days around the calendar's position, which may be somewhere else.
        let cal = Calendar.current
        let from = cal.date(byAdding: .day, value: -14, to: store.anchor)!
        let to = cal.date(byAdding: .day, value: store.dayCount + 14, to: store.anchor)!
        if !defaults.bool(forKey: AlertSetting.events) {
            known.insert(.event)
        } else if store.data.calendar != nil, from <= now, to >= now + Self.horizon {
            known.insert(.event)
            let lead = defaults.integer(forKey: AlertSetting.lead)
            for event in store.events where event.isHiddenPreview != true && event.allDay != true && !event.isOOO && !event.isWorkLocation
                && event.myResponse != "declined" && store.shouldAlert(for: event) {
                guard let start = event.startDate else { continue }
                // iCloud ids differ between devices, so those are told apart by title.
                let name = event.account == ICloudCalendars.account ? event.summary ?? "" : event.id
                var body = "Starts at \(start.formatted(date: .omitted, time: .shortened))"
                if let place = event.location, !place.isEmpty { body += " · \(place)" }
                let meetingURL = event.meetingURL
                wanted.append(Planned(id: Self.id(.event, "\(event.account ?? "personal")|\(name)", start),
                                      title: event.summary ?? "Untitled", body: body,
                                      at: start - TimeInterval(lead * 60),
                                      buttons: meetingURL == nil ? .event : .meeting, link: meetingURL))
            }
        }

        var tasks: [(Kind, String, TaskItem)] = []
        if store.data.trello?.cards != nil {
            known.insert(.card)
            if defaults.bool(forKey: AlertSetting.cards) && !store.hidden.contains(.trello) {
                tasks += store.cards.map { (.card, $0.id, .card($0)) }
            }
        }
        if store.reminderListsReady {
            known.insert(.reminder)
            if defaults.bool(forKey: AlertSetting.reminders) && !store.hidden.contains(.reminders) {
                // By title: a reminder's id differs between devices.
                tasks += store.reminders.map { (.reminder, $0.title ?? "", .reminder($0)) }
            }
        }
        for (kind, name, task) in tasks {
            guard !task.allDay, let due = task.due else { continue }
            let id = Self.id(kind, name, due)
            if task.done {
                finished.insert(id)
            } else {
                // The time, not "now": a snoozed alert comes back later.
                let time = due.formatted(date: .omitted, time: .shortened)
                wanted.append(Planned(id: id, title: task.title, body: "Due \(time) · \(task.context)", at: due))
            }
        }

        // The system keeps only 64 waiting on an iPhone.
        var seen: Set<String> = []
        let later = snoozed
        let next = wanted
            .map { alert in
                var alert = alert
                if let until = later[alert.id] { alert.at = Date(timeIntervalSince1970: until) }
                return alert
            }
            .filter { $0.at > now && $0.at < now + Self.horizon && done[$0.id] == nil && seen.insert($0.id).inserted }
            .sorted { $0.at < $1.at }
            .prefix(48)
        let nextArray = Array(next)
        let keep = Set(nextArray.map { Self.prefix + $0.id })
        let stale = await center.pendingNotificationRequests().map(\.identifier).filter { identifier in
            guard identifier.hasPrefix(Self.prefix), !keep.contains(identifier),
                  let kind = Kind(rawValue: String(identifier.dropFirst(Self.prefix.count).prefix { $0 != "|" }))
            else { return false }
            return known.contains(kind)
        }
        let zoneID = cal.timeZone.identifier
        let cleared = finished.union(done.keys)
        if !stale.isEmpty { center.removePendingNotificationRequests(withIdentifiers: stale) }
        clearDelivered(cleared)
        if nextArray == lastPlanned && lastZoneID == zoneID && stale.isEmpty { return }
        lastPlanned = nextArray
        lastZoneID = zoneID

        for alert in nextArray {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            content.sound = .default
            content.categoryIdentifier = alert.buttons.rawValue
            if let link = alert.link { content.userInfo = [Self.linkKey: link.absoluteString] }
            let when = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: alert.at)
            try? await center.add(UNNotificationRequest(
                identifier: Self.prefix + alert.id, content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false)))
        }
    }

    private static func id(_ kind: Kind, _ name: String, _ date: Date) -> String {
        "\(kind.rawValue)|\(name.prefix(150))|\(Int(date.timeIntervalSince1970))"
    }

    private func clearDelivered(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        let identifiers = ids.map { Self.prefix + $0 }
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    // MARK: Buttons and dismissals

    fileprivate func respond(_ action: String, _ identifier: String, _ content: UNNotificationContent) async {
        guard identifier.hasPrefix(Self.prefix) else { return }
        let id = String(identifier.dropFirst(Self.prefix.count))
        let button = AlertButton(rawValue: action)
        if let until = button?.again {
            await snooze(id, content, until: until)
        } else if button == .done {
            if await finish(id) {
                await dismiss(id)
            } else {
                await putBack(id, content)
            }
        } else {
            if button == .join, let link = content.userInfo[Self.linkKey] as? String, let url = URL(string: link) {
                openLink(url)
            }
            await dismiss(id)
        }
    }

    private func dismiss(_ id: String) async {
        lastPlanned = nil
        snoozed[id] = nil
        remember([id])
        await tell(id, id)
    }

    /// Schedules it again here at once, without waiting for data, and tells the other devices.
    private func snooze(_ id: String, _ content: UNNotificationContent, until: Date) async {
        lastPlanned = nil
        keep(id, until: until)
        let wait = max(1, until.timeIntervalSinceNow)
        try? await center.add(UNNotificationRequest(
            identifier: Self.prefix + id, content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false)))
        await tell(id, "\(Self.snoozeMark)\(Int(until.timeIntervalSince1970)):\(id)")
    }

    private func keep(_ id: String, until: Date) {
        dismissed[id] = nil
        var all = snoozed.filter { $0.value > Date.now.timeIntervalSince1970 - 24 * 3600 }
        all[id] = until.timeIntervalSince1970
        snoozed = all
    }

    /// Checks off the card or reminder behind an alert. False if it couldn't.
    private func finish(_ id: String) async -> Bool {
        guard let store else { return false }
        let parts = id.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        if parts.first == Kind.card.rawValue, parts.count == 3 {
            return await store.write("PATCH", "/trello/cards/\(API.escape(parts[1]))", ["dueComplete": true])
        }
        // A reminder is named by title and time, so look for it in what Reminders has now.
        await store.enableEventKit(requestIfUndetermined: false)
        if !store.usingEventKit { await store.refresh() }
        guard let reminder = store.allReminders.first(where: { r in
            r.completed != true && DateParser.parse(r.due).map { Self.id(.reminder, r.title ?? "", $0) } == id
        }) else { return false }
        if store.usingEventKit { return await store.toggleEventKitReminder(reminder, to: true) }
        return await store.write("PATCH", "/reminders/\(API.escape(reminder.id))", ["completed": true])
    }

    /// The button took the alert off screen, so a failure has to say so.
    private func putBack(_ id: String, _ content: UNNotificationContent) async {
        guard let copy = content.mutableCopy() as? UNMutableNotificationContent else { return }
        copy.body = "Couldn’t mark it done. Open Lumetto to try again."
        try? await center.add(UNNotificationRequest(identifier: Self.prefix + id, content: copy, trigger: nil))
    }

    private func tell(_ id: String, _ value: String) async {
        unsent = unsent.filter { Self.parse($0).id != id } + [value]
        await send()
    }

    /// What the server holds: an id alone for a dismissal, or one marked with the snooze time.
    private static func parse(_ value: String) -> (id: String, until: Date?) {
        guard value.hasPrefix(snoozeMark) else { return (value, nil) }
        let rest = value.dropFirst(snoozeMark.count).split(separator: ":", maxSplits: 1)
        guard rest.count == 2, let time = Double(rest[0]) else { return (value, nil) }
        return (String(rest[1]), Date(timeIntervalSince1970: time))
    }

    private func remember(_ ids: [String]) {
        let now = Date.now.timeIntervalSince1970
        var all = dismissed.filter { now - $0.value < 8 * 24 * 3600 }
        for id in ids { all[id] = now }
        dismissed = all
    }

    private func send() async {
        let batch = Array(unsent.suffix(100))
        guard !batch.isEmpty else { return }
        let now = SettingsSync.stamp()
        let items: [[String: Any]] = batch.map { value in
            // One entry per alert, so a later dismissal replaces its snooze.
            let slot = stableHash(Self.parse(value).id) % Self.slots
            return ["group": "newItems", "key": Self.slotPrefix + String(slot), "value": value, "updatedAt": now]
        }
        // What fails, offline or signed out, goes with the next sync.
        guard (try? await API.send("PATCH", "/preferences", body: ["device": API.device, "items": items])) != nil
        else { return }
        unsent = unsent.filter { !batch.contains($0) }
    }

    private func fetch() async {
        struct Reply: Decodable {
            struct Item: Decodable {
                var key: String
                var value: PrefValue?
            }
            var items: [Item]
            var version: Int
        }
        var since = defaults.integer(forKey: "alerts.version")
        var query = ["groups": "newItems"]
        if since > 0 { query["since"] = String(since) }
        guard let raw = try? await API.send("GET", "/preferences", query: query),
              var reply = try? JSONDecoder().decode(Reply.self, from: raw) else { return }
        // The server's store was replaced, so read it all again.
        if reply.version < since {
            since = 0
            guard let again = try? await API.send("GET", "/preferences", query: ["groups": "newItems"]),
                  let full = try? JSONDecoder().decode(Reply.self, from: again) else { return }
            reply = full
        }
        let found = reply.items.filter { $0.key.hasPrefix(Self.slotPrefix) }
            .compactMap { $0.value?.text }.map(Self.parse)
        let ids = found.filter { $0.until == nil }.map(\.id)
        if !ids.isEmpty {
            var all = snoozed
            for id in ids { all[id] = nil }
            snoozed = all
            remember(ids)
            clearDelivered(Set(ids))
            center.removePendingNotificationRequests(withIdentifiers: ids.map { Self.prefix + $0 })
        }
        // A snooze still to come: take the old alert off screen. Planning moves the waiting one, and
        // one already waiting here may be this device's own, so it isn't removed.
        for item in found {
            guard let until = item.until, until > .now else { continue }
            keep(item.id, until: until)
            clearDelivered([item.id])
        }
        defaults.set(reply.version, forKey: "alerts.version")
    }

}

extension Alerts: UNUserNotificationCenterDelegate {
    // The completion-handler forms: the async ones can answer off the main thread, which crashes.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list, .sound])
    }

    /// A button, or cleared or clicked, which both mean it has been seen.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let action = response.actionIdentifier
        let identifier = response.notification.request.identifier
        nonisolated(unsafe) let content = response.notification.request.content
        nonisolated(unsafe) let finish = done
        Task { @MainActor in
            await Alerts.shared.respond(action, identifier, content)
            finish()
        }
    }
}

/// The settings rows, the same in both apps.
struct AlertChoices: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var alerts = Alerts.shared
    @AppStorage(AlertSetting.events) private var events = true
    @AppStorage(AlertSetting.lead) private var lead = 10
    @AppStorage(AlertSetting.cards) private var cards = true
    @AppStorage(AlertSetting.reminders) private var reminders = false

    private var groups: [CalendarAccountGroup] { store.alertCalendarGroups }
    private var allAlertCalendars: [CalendarInfo] { groups.flatMap(\.calendars) }
    private var visibleAlertCalendars: [CalendarInfo] { allAlertCalendars.filter { store.isCalendarVisible($0) } }
    private var mutedCount: Int { visibleAlertCalendars.filter { !store.isNotificationsEnabled(for: $0) }.count }
    private var calendarSummary: String {
        if allAlertCalendars.isEmpty { return "None loaded" }
        if visibleAlertCalendars.isEmpty { return "All hidden" }
        if mutedCount == 0 { return "All on" }
        if mutedCount == visibleAlertCalendars.count { return "All off" }
        return "\(mutedCount) muted"
    }

    var body: some View {
        Group {
            Section {
                Toggle("Events", isOn: $events)
                Picker("Alert me", selection: $lead) {
                    ForEach(AlertSetting.leads, id: \.self) { Text($0 == 0 ? "When it starts" : "\($0) minutes before").tag($0) }
                }
                .disabled(!events)
                #if os(iOS)
                NavigationLink {
                    CalendarAlertChoices()
                } label: {
                    LabeledContent("Calendars", value: calendarSummary)
                }
                .disabled(!events)
                #endif
                Toggle("Trello cards when due", isOn: $cards)
                Toggle("Reminders when due", isOn: $reminders)
            } header: {
                Text("Alerts")
            } footer: {
                Text(alerts.blocked
                     ? "Notifications are off for Lumetto. Turn them on in the system settings."
                     : "Apple's Reminders already alerts for reminders, so turning those on can show each one twice. An alert you clear is cleared on your other devices when Lumetto next runs there.")
                    .foregroundStyle(.secondary)
            }
            .onChange(of: [events, cards, reminders]) { Task { await alerts.plan() } }
            .onChange(of: lead) { Task { await alerts.plan() } }

            #if os(macOS)
            macOSCalendarAlertSections
            #endif
        }
        .task { await store.loadCalendars() }
    }

    #if os(macOS)
    @ViewBuilder private var macOSCalendarAlertSections: some View {
        let visibleCals = visibleAlertCalendars
        let anyMuted = mutedCount > 0
        if groups.isEmpty {
            Section("Calendar notifications") {
                Text("Calendars haven't loaded.")
                    .foregroundStyle(.secondary)
            }
            .disabled(!events)
        } else {
            ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                let ordered = group.calendars.filter { store.isCalendarVisible($0) }
                    + group.calendars.filter { !store.isCalendarVisible($0) }
                Section {
                    ForEach(ordered) { cal in
                        let visible = store.isCalendarVisible(cal)
                        Toggle(isOn: Binding(
                            get: { store.isNotificationsEnabled(for: cal) },
                            set: { enabled in
                                guard visible else { return }
                                store.setNotificationsEnabled(enabled, for: cal)
                                Task { await alerts.plan() }
                            }
                        )) {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(store.color(account: cal.account, calendar: cal.id))
                                    .opacity(visible ? 1 : 0.45)
                                    .frame(width: 8, height: 8)
                                Text(cal.name)
                                if !visible {
                                    Text("Hidden")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .disabled(!visible)
                    }
                } header: {
                    HStack {
                        Text(group.title)
                        Spacer()
                        if index == 0 && !visibleCals.isEmpty {
                            Button(anyMuted ? "Enable All" : "Mute All") {
                                let target = anyMuted
                                for cal in visibleCals {
                                    store.setNotificationsEnabled(target, for: cal)
                                }
                                Task { await alerts.plan() }
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }
                    }
                } footer: {
                    if index == groups.count - 1 {
                        Text("Hidden calendars automatically have notifications off. Muted calendars still appear on your schedule.")
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(!events)
            }
        }
    }
    #endif
}

#if os(iOS)
struct CalendarAlertChoices: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var alerts = Alerts.shared

    private var groups: [CalendarAccountGroup] { store.alertCalendarGroups }
    private var allCals: [CalendarInfo] { groups.flatMap(\.calendars) }
    private var visibleCals: [CalendarInfo] { allCals.filter { store.isCalendarVisible($0) } }
    private var anyMuted: Bool { visibleCals.contains { !store.isNotificationsEnabled(for: $0) } }

    var body: some View {
        Form {
            if groups.isEmpty {
                Section {
                    Text("No calendars loaded yet.")
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                    let ordered = group.calendars.filter { store.isCalendarVisible($0) }
                        + group.calendars.filter { !store.isCalendarVisible($0) }
                    Section {
                        ForEach(ordered) { cal in
                            let visible = store.isCalendarVisible(cal)
                            Toggle(isOn: Binding(
                                get: { store.isNotificationsEnabled(for: cal) },
                                set: { enabled in
                                    guard visible else { return }
                                    store.setNotificationsEnabled(enabled, for: cal)
                                    Task { await alerts.plan() }
                                }
                            )) {
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(store.color(account: cal.account, calendar: cal.id))
                                        .opacity(visible ? 1 : 0.45)
                                        .frame(width: 10, height: 10)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(cal.name)
                                        if !visible {
                                            Text("Hidden from calendar")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                            .disabled(!visible)
                        }
                    } header: {
                        Text(group.title)
                    } footer: {
                        if index == groups.count - 1 {
                            Text("Hidden calendars automatically have notifications off. Muted calendars still appear on your schedule.")
                        }
                    }
                }
            }
        }
        .navigationTitle("Calendar Alerts")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !visibleCals.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button(anyMuted ? "Enable All" : "Mute All") {
                        let target = anyMuted
                        for cal in visibleCals {
                            store.setNotificationsEnabled(target, for: cal)
                        }
                        Task { await alerts.plan() }
                    }
                }
            }
        }
        .task { await store.loadCalendars() }
    }
}
#endif
