import Network
import SwiftUI
import WebKit

enum Source: String, CaseIterable { case work, personal, reminders, trello }
enum RailSource: String, CaseIterable { case all = "All", reminders = "Reminders", trello = "Trello" }
enum CaptureKind: String, CaseIterable { case quick = "Quick", event = "Event", ooo = "OOO", reminder = "Reminder", card = "Trello" }

/// What the editor sheet is showing.
enum Editor: Identifiable {
    case event(Event)
    case reminder(Reminder)
    case card(Card)
    case capture(CaptureKind, title: String, start: Date?)
    case vault
    case mirror
    case icon(String)
    case plan(PlanRequest)
    case gotTime
    case findTime(TaskItem)
    case shortcuts
    case search
    case paywall(ProFeature?)
    case manageCalendars
    case subscribeCalendar
    case newCalendar
    case editCalendar(CalendarInfo)
    case changelog
    case whatsNew(ReleaseEntry)
    case setupAssistant
    case importICS(ICSImportResult)

    var id: String {
        switch self {
        case .event(let e): "e" + e.key
        case .reminder(let r): "r" + r.id
        case .card(let c): "c" + c.id
        case .capture(let k, _, _): "new" + k.rawValue
        case .vault: "vault"
        case .mirror: "mirror"
        case .icon(let title): "icon:" + title
        case .plan(let request): "plan" + request.title
        case .gotTime: "gotTime"
        case .findTime(let task): "time" + task.id
        case .shortcuts: "shortcuts"
        case .search: "search"
        case .paywall(let feature): "paywall:" + (feature?.rawValue ?? "all")
        case .manageCalendars: "manageCalendars"
        case .subscribeCalendar: "subscribeCalendar"
        case .newCalendar: "newCalendar"
        case .editCalendar(let cal): "editCal:" + cal.account + ":" + cal.id
        case .changelog: "changelog"
        case .whatsNew(let r): "whatsNew:\(r.build)"
        case .setupAssistant: "setupAssistant"
        case .importICS(let result): "importICS:\(result.id.uuidString)"
        }
    }
}

enum PendingDelete {
    case event(Event)
    case task(TaskItem)

    var title: String {
        switch self {
        case .event(let e):
            e.isInSeries ? "Delete recurring event “\(e.summary ?? "event")”?" : "Delete “\(e.summary ?? "event")”?"
        case .task(.reminder(let r)):
            r.recurrence != nil ? "Delete recurring reminder “\(r.title ?? "reminder")”?" : "Delete “\(r.title ?? "reminder")”?"
        case .task(.card(let c)): "Archive “\(c.name ?? "card")”?"
        }
    }
    var button: String { if case .task(.card) = self { "Archive" } else { "Delete" } }
}

struct Toast: Identifiable {
    let id = UUID()
    let message: String
    var isError = false
    var undo: (() async -> Void)?
}

private let referenceList = #"\b(done|templates?|info to have|team resources|meeting notes)\b"#

@MainActor
final class Store: ObservableObject {
    /// Active data mode: Local-First (default, zero server required) vs Self-Hosted Server.
    @Published var isDemoMode: Bool = DemoMode.isEnabled
    @Published var dataMode: LumettoMode = LumettoMode.current {
        didSet {
            guard dataMode != oldValue else { return }
            LumettoMode.current = dataMode
            overviewETag = nil
            invalidateDerived()
            if dataMode == .local {
                needsSignIn = false
            }
            Task {
                await refresh(force: true)
            }
        }
    }
    let localDataSource = LocalDataSource()
    let selfHostedDataSource = SelfHostedDataSource()
    let demoDataSource = DemoDataSource()
    var dataSource: any LumettoDataSource {
        if isDemoMode { return demoDataSource }
        return dataMode == .local ? localDataSource : selfHostedDataSource
    }
    var isLocalMode: Bool { isDemoMode || dataMode == .local }
    var isVaultConfigured: Bool { isDemoMode || LocalVaultEngine.shared.isConfigured }
    var vaultDisplayName: String? { isDemoMode ? demoDataSource.vaultDisplayName : LocalVaultEngine.shared.vaultDisplayName }

    func fetchLocalEvents(from start: Date, to end: Date) async -> (calendars: [CalendarInfo], events: [Event]) {
        if isDemoMode { return demoDataSource.fetchCalendarSnapshot(from: start, to: end) }
        async let calTask = localDataSource.calendars.fetch(from: start, to: end)
        async let subTask = localDataSource.subscriptions.fetchEvents(from: start, to: end, force: false)
        async let gcalTask = localDataSource.google.fetchEvents(from: start, to: end)
        let calRes = await calTask
        let subRes = await subTask
        let gcalRes = await gcalTask
        return (calRes.calendars + gcalRes.calendars + subRes.calendars, calRes.events + gcalRes.events + subRes.events)
    }

    func loadLocalMirrorConfig() -> LocalMirrorConfig {
        isDemoMode ? demoDataSource.loadMirrorConfig() : localDataSource.mirrorStore.loadConfig()
    }

    func saveLocalMirrorConfig(_ config: LocalMirrorConfig) {
        if isDemoMode {
            demoDataSource.saveMirrorConfig(config)
        } else {
            localDataSource.mirrorStore.saveConfig(config)
        }
    }

    func runLocalMirror(config: LocalMirrorConfig, dryRun: Bool) async throws -> (plan: MirrorReconcilePlan, errors: [String]) {
        if isDemoMode { return demoDataSource.runMirror(config: config, dryRun: dryRun) }
        return try await localDataSource.runLocalMirror(config: config, dryRun: dryRun)
    }

    private var localCalendarObserver: NSObjectProtocol?

    @Published var data = Overview() { didSet { invalidateDerived() } }
    @Published var error: String?
    @Published var isRefreshing = false
    @Published var hasLoadedOnce = false
    /// Incremented after every completed force refresh so pull-to-refresh views and haptics can react.
    @Published var refreshCount = 0
    @Published var needsSignIn = false {
        didSet {
            guard needsSignIn else { return }
            overviewETag = nil
            WidgetBridge.signedOut()
        }
    }
    @Published var localReminders: RemindersData? { didSet { invalidateDerived() } }
    @Published var usingEventKit = false { didSet { invalidateDerived() } }
    private var askedForReminders = false
    /// False until the lists are the ones this device will keep: Apple's ids differ from the server's.
    var reminderListsReady: Bool { usingEventKit ? localReminders != nil : askedForReminders }

    let eventKit = EventKitReminders()
    private var eventKitObserver: NSObjectProtocol?

    @Published var anchor = Calendar.current.startOfDay(for: .now)
    @Published var miniMonth = Date.now
    @Published var dayCount = max(1, min(14, UserDefaults.standard.object(forKey: "dayCount") as? Int ?? 7)) {
        didSet { if !isDemoMode { UserDefaults.standard.set(dayCount, forKey: "dayCount") } }
    }
    @Published var hidden = Set((UserDefaults.standard.stringArray(forKey: "hiddenSources") ?? [])
        .compactMap(Source.init(rawValue:))) {
        didSet {
            if !isDemoMode { UserDefaults.standard.set(hidden.map(\.rawValue).sorted(), forKey: "hiddenSources") }
            invalidateDerived()
            publishWidgetPrefs()
        }
    }
    /// Account slugs toggled off in Local-First mode (e.g. "google", "exchange", "icloud").
    @Published var hiddenAccounts = Set(UserDefaults.standard.stringArray(forKey: "hiddenAccounts") ?? []) {
        didSet {
            if !isDemoMode { UserDefaults.standard.set(hiddenAccounts.sorted(), forKey: "hiddenAccounts") }
            invalidateDerived()
            publishWidgetPrefs()
        }
    }
    /// Single calendars and task lists switched away from their default, by the keys below. Ask
    /// `isShown`. Kept on this device.
    @Published var hiddenLists = Set(UserDefaults.standard.stringArray(forKey: "hiddenLists") ?? []) {
        didSet {
            invalidateDerived()
            if !isDemoMode { UserDefaults.standard.set(hiddenLists.sorted(), forKey: "hiddenLists") }
            publishWidgetPrefs()
        }
    }
    /// Calendars whose event notifications are disabled on this device, stored as `Store.calendarKey` values.
    @Published var mutedCalendars = Set(UserDefaults.standard.stringArray(forKey: AlertSetting.mutedCalendars) ?? []) {
        didSet {
            if !isDemoMode {
                UserDefaults.standard.set(mutedCalendars.sorted(), forKey: AlertSetting.mutedCalendars)
            }
        }
    }
    /// Every calendar in both accounts. Kept, so colors are right from the start.
    @Published var calendars: [CalendarInfo] = UserDefaults.standard.data(forKey: "calendars")
        .flatMap { try? JSONDecoder().decode([CalendarInfo].self, from: $0) } ?? [] {
        didSet {
            if !isDemoMode { UserDefaults.standard.set(try? JSONEncoder().encode(calendars), forKey: "calendars") }
            applyColors()
        }
    }
    /// Colors picked in place of Google's, by "account/calendarId".
    @Published var calendarColors = UserDefaults.standard.dictionary(forKey: "calendarColors") as? [String: String] ?? [:] {
        didSet {
            if !isDemoMode { UserDefaults.standard.set(calendarColors, forKey: "calendarColors") }
            applyColors()
        }
    }
    /// Hidden events by their shared key, with the name to list them under. See Models.swift.
    @Published var hiddenEvents = UserDefaults.standard.dictionary(forKey: "hiddenEvents") as? [String: String] ?? [:] {
        didSet {
            invalidateDerived()
            if !isDemoMode { UserDefaults.standard.set(hiddenEvents, forKey: "hiddenEvents") }
            // With nothing left to show, the next one hidden shouldn't stay on screen.
            if hiddenEvents.isEmpty && showHidden { showHidden = false }
            publishWidgetPrefs()
        }
    }
    /// Recurring or routine tasks excluded from Organize my day, keyed by normalized title -> display title.
    @Published var unplannableTasks = UserDefaults.standard.dictionary(forKey: "unplannableTasks") as? [String: String] ?? [:] {
        didSet {
            if !isDemoMode { UserDefaults.standard.set(unplannableTasks, forKey: "unplannableTasks") }
        }
    }

    var excludedTaskTitleKeys: Set<String> { Set(unplannableTasks.keys) }

    func isUnplannable(title: String) -> Bool {
        let norm = SchedulingEngine.normalizeTaskTitle(title)
        guard !norm.isEmpty else { return false }
        return unplannableTasks[norm] != nil
    }

    func setUnplannable(title: String, _ excluded: Bool, withUndo: Bool = false) {
        let display = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let norm = SchedulingEngine.normalizeTaskTitle(display)
        guard !norm.isEmpty else { return }
        let previous = unplannableTasks[norm]
        if excluded {
            unplannableTasks[norm] = display
        } else {
            unplannableTasks[norm] = nil
        }
        guard withUndo else { return }
        let msg = excluded ? "Won’t auto-plan “\(display)”" : "Allowed “\(display)” in auto-planning"
        show(msg) {
            if let previous {
                self.unplannableTasks[norm] = previous
            } else {
                self.unplannableTasks[norm] = nil
            }
        }
    }

    func clearUnplannable(keys: [String]) {
        for key in keys { unplannableTasks[key] = nil }
    }

    // MARK: Unified Search

    struct UnifiedSearchResults {
        var events: [Event] = []
        var reminders: [Reminder] = []
        var cards: [Card] = []
        var notes: [VaultNote] = []

        var isEmpty: Bool {
            events.isEmpty && reminders.isEmpty && cards.isEmpty && notes.isEmpty
        }
    }

    private struct UnifiedServerSearchReply: Decodable {
        var events: [Event]?
        var reminders: [Reminder]?
        var cards: [Card]?
        var notes: [VaultNote]?
    }

    func quickLocalSearch(query: String, scope: SearchScope = .all, limit: Int = 30) -> UnifiedSearchResults {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return UnifiedSearchResults() }
        var out = UnifiedSearchResults()
        if scope == .all || scope == .events {
            let matched = events.filter { LumettoSearch.matches(query: trimmed, fields: LumettoSearch.eventFields($0)) }
            out.events = Array(LumettoSearch.sortEvents(LumettoSearch.deduplicateEvents(matched)).prefix(limit))
        }
        if scope == .all || scope == .tasks {
            out.reminders = Array(
                allReminders
                    .filter { LumettoSearch.matches(query: trimmed, fields: LumettoSearch.reminderFields($0)) }
                    .prefix(limit)
            )
            out.cards = Array(
                allCards
                    .filter { LumettoSearch.matches(query: trimmed, fields: LumettoSearch.cardFields($0)) }
                    .prefix(limit)
            )
        }
        return out
    }

    func unifiedSearch(query: String, scope: SearchScope = .all, limit: Int = 30) async -> UnifiedSearchResults {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return UnifiedSearchResults() }
        let now = Date.now
        let cal = Calendar.current
        let from = cal.date(byAdding: .day, value: -180, to: now) ?? now.addingTimeInterval(-180 * 86400)
        let to = cal.date(byAdding: .day, value: 365, to: now) ?? now.addingTimeInterval(365 * 86400)

        var out = UnifiedSearchResults()
        let wantsEvents = scope == .all || scope == .events
        let wantsTasks = scope == .all || scope == .tasks
        let wantsNotes = scope == .all || scope == .notes

        if isDemoMode {
            if wantsEvents {
                let rangeEvents = (try? await demoDataSource.fetchEvents(start: from, end: to).events) ?? []
                let matched = (rangeEvents + events).filter { LumettoSearch.matches(query: trimmed, fields: LumettoSearch.eventFields($0)) }
                out.events = Array(LumettoSearch.sortEvents(LumettoSearch.deduplicateEvents(matched), relativeTo: now).prefix(limit))
            }
            if wantsTasks {
                out.reminders = Array(
                    allReminders.filter { LumettoSearch.matches(query: trimmed, fields: LumettoSearch.reminderFields($0)) }.prefix(limit)
                )
                out.cards = Array(
                    allCards.filter { LumettoSearch.matches(query: trimmed, fields: LumettoSearch.cardFields($0)) }.prefix(limit)
                )
            }
            if wantsNotes {
                out.notes = (try? await searchVault(query: trimmed, scope: "all", limit: limit)) ?? []
            }
            return out
        }

        if isLocalMode {
            if wantsEvents {
                let rangeEvents = await fetchLocalEvents(from: from, to: to).events
                let matched = (rangeEvents + events).filter { LumettoSearch.matches(query: trimmed, fields: LumettoSearch.eventFields($0)) }
                out.events = Array(LumettoSearch.sortEvents(LumettoSearch.deduplicateEvents(matched), relativeTo: now).prefix(limit))
            }
            if wantsTasks {
                out.reminders = Array(
                    allReminders.filter { LumettoSearch.matches(query: trimmed, fields: LumettoSearch.reminderFields($0)) }.prefix(limit)
                )
                out.cards = Array(
                    allCards.filter { LumettoSearch.matches(query: trimmed, fields: LumettoSearch.cardFields($0)) }.prefix(limit)
                )
            }
            if wantsNotes && isVaultConfigured {
                out.notes = (try? await searchVault(query: trimmed, scope: "all", limit: limit)) ?? []
            }
            return out
        }

        // Self-Hosted: query server across full history + merge local iCloud/EventKit/subscribed items.
        var serverReply: UnifiedServerSearchReply?
        if let raw = try? await API.send("GET", "/search", query: [
            "q": trimmed,
            "scope": scope.apiValue,
            "limit": String(limit),
        ]) {
            serverReply = try? JSONDecoder().decode(UnifiedServerSearchReply.self, from: raw)
        }

        if wantsEvents {
            var pool: [Event] = serverReply?.events ?? []
            pool += events.filter { LumettoSearch.matches(query: trimmed, fields: LumettoSearch.eventFields($0)) }
            pool += subscribedEvents.filter { LumettoSearch.matches(query: trimmed, fields: LumettoSearch.eventFields($0)) }
            if useICloud {
                let localICloud = await iCloud.fetch(from: from, to: to).events
                pool += localICloud.filter { LumettoSearch.matches(query: trimmed, fields: LumettoSearch.eventFields($0)) }
            }
            out.events = Array(LumettoSearch.sortEvents(LumettoSearch.deduplicateEvents(pool), relativeTo: now).prefix(limit))
        }
        if wantsTasks {
            var remByID: [String: Reminder] = [:]
            for r in (serverReply?.reminders ?? []) { remByID[r.id] = r }
            for r in allReminders where LumettoSearch.matches(query: trimmed, fields: LumettoSearch.reminderFields(r)) {
                remByID[r.id] = r
            }
            out.reminders = Array(remByID.values.sorted { ($0.title ?? "") < ($1.title ?? "") }.prefix(limit))

            var cardByID: [String: Card] = [:]
            for c in (serverReply?.cards ?? []) { cardByID[c.id] = c }
            for c in allCards where LumettoSearch.matches(query: trimmed, fields: LumettoSearch.cardFields(c)) {
                cardByID[c.id] = c
            }
            out.cards = Array(cardByID.values.sorted { ($0.name ?? "") < ($1.name ?? "") }.prefix(limit))
        }
        if wantsNotes {
            out.notes = Array((serverReply?.notes ?? []).prefix(limit))
        }
        return out
    }
    /// Draws hidden events too, dimmed.
    @Published var showHidden = false { didSet { invalidateDerived() } }
    /// Hides Google/EventKit "Home" / "Office" working-location entries across calendar views.
    @Published var hideWorkLocations = UserDefaults.standard.bool(forKey: "hideWorkLocations") {
        didSet {
            invalidateDerived()
            if !isDemoMode { UserDefaults.standard.set(hideWorkLocations, forKey: "hideWorkLocations") }
            publishWidgetPrefs()
        }
    }
    /// Shows meeting titles on CarPlay and Lock Screen widgets and Live Activities while locked.
    @Published var showTitlesWhenLocked = UserDefaults.standard.bool(forKey: "showTitlesWhenLocked") {
        didSet {
            if !isDemoMode { UserDefaults.standard.set(showTitlesWhenLocked, forKey: "showTitlesWhenLocked") }
            publishWidgetPrefs()
        }
    }
    // iCloud calendars, on this device only. See ICloudCalendars.swift.
    let iCloud = ICloudCalendars()
    var iCloudObserver: NSObjectProtocol?
    var iCloudGeneration = 0
    @Published var useICloud = UserDefaults.standard.bool(forKey: "useICloud") {
        didSet {
            invalidateDerived()
            if !isDemoMode { UserDefaults.standard.set(useICloud, forKey: "useICloud") }
            publishWidgetPrefs()
        }
    }
    @Published var iCloudEvents: [Event] = [] { didSet { invalidateDerived() } }
    @Published var iCloudCalendars: [CalendarInfo] = []
    @Published var subscribedEvents: [Event] = [] { didSet { invalidateDerived() } }
    @Published var subscribedCalendars: [CalendarInfo] = [] { didSet { applyColors() } }
    private var subscribedGeneration = 0
    @Published var showSidebar = true
    @Published var showRail = true
    /// Lamp Focus spotlights only the next 3 hours across the calendar and tasks rail.
    @Published var lampFocus = false
    /// Active drag metadata used to draw a grounded landing shadow underneath the cursor/finger.
    var draggingTask: TaskItem? = nil
    var draggingEvent: Event? = nil
    @Published var dropHoverDay: Date? = nil
    /// The Mac's side panel holds the agent in place of the tasks.
    @Published var showAgent = false
    @Published var editor: Editor?
    @Published var toast: Toast?
    /// A task or event the Mac app is asking to delete.
    @Published var pendingDelete: PendingDelete?
    /// Puts the last moved event back. One step only.
    var undoMove: (() async -> Void)?

    @Published var railSource = RailSource.all
    @Published var scope = "all"
    @Published var showDone = UserDefaults.standard.bool(forKey: "showDone") {
        didSet {
            if !isDemoMode { UserDefaults.standard.set(showDone, forKey: "showDone") }
            invalidateDerived()
            if showDone && !oldValue && usingEventKit && !isDemoMode {
                Task { await reloadEventKit() }
            }
        }
    }
    @Published var undatedOpen = true
    /// Lists only what has no date. Not kept between launches, as on the web.
    @Published var undatedOnly = false
    @Published var undatedLimit = 40

    /// Changes made without a connection, oldest first. See Outbox.swift.
    @Published var pending = PendingChange.load() {
        didSet { if pending != oldValue { PendingChange.save(pending) } }
    }
    /// Stand-in ids of things created offline, and what the server called them.
    var renamed: [String: String] = [:]
    var sending: Task<Void, Never>?
    var sendingID: UUID?
    var retrying: Task<Void, Never>?

    private var generation = 0
    private var calendarGeneration = 0
    private var activeRefresh: (key: String, task: Task<Void, Never>)?
    private var lastWrite = Date.distantPast
    /// Lets the server answer "unchanged". Cleared whenever `data` is changed here.
    var overviewETag: String?
    private var pendingSync: Task<Void, Never>?

    // MARK: Saved copy

    /// The last overview, so the next launch has something to show while the server answers.
    private static let savedCopy: URL = {
        var folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        #if os(macOS)
        // Unlike an iPhone app's, the Mac's caches folder is shared by every app.
        folder.appendPathComponent("app.lumetto.client")
        #endif
        return folder.appendingPathComponent("overview.json")
    }()
    /// Serial, so a write still waiting can't bring back a copy that sign out just removed.
    private let disk = DispatchQueue(label: "lumetto.cache", qos: .utility)

    init() {
        // A sign-in saved by an earlier version goes to the Keychain, where there is one to share.
        SessionStore.shared.migrate()
        EntitlementStore.shared.start()
        if isDemoMode {
            #if DEBUG
            EntitlementStore.shared.isDemoMode = true
            #endif
            applyDemoState()
        } else if let saved = savedOverview() {
            data = withPending(saved)
            hasLoadedOnce = true
        }
    }

    func setDemoMode(_ enabled: Bool) {
        guard isDemoMode != enabled else { return }
        isDemoMode = enabled
        #if DEBUG
        EntitlementStore.shared.isDemoMode = enabled
        #endif
        AgentModel.shared.clear()
        overviewETag = nil
        visibleEvents = nil
        error = nil
        needsSignIn = false
        if enabled {
            applyDemoState()
        } else {
            restoreRealState()
        }
    }

    private func applyDemoState() {
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: -Store.loadedMargin, to: anchor)!
        let end = cal.date(byAdding: .day, value: dayCount + Store.loadedMargin, to: anchor)!
        hidden = []
        hiddenAccounts = []
        hiddenLists = []
        mutedCalendars = []
        hiddenEvents = [:]
        showHidden = false
        hideWorkLocations = false
        showDone = false
        useICloud = false
        iCloudCalendars = []
        iCloudEvents = []
        calendars = demoDataSource.calendars()
        calendarColors = [:]
        usingEventKit = true
        let demoReminders = demoDataSource.fetchReminders()
        localReminders = demoReminders
        SourceColors.lists = Dictionary((demoReminders.lists ?? []).compactMap { l in l.color.map { (l.id, $0) } },
                                        uniquingKeysWith: { first, _ in first })
        let snap = demoDataSource.fetchCalendarSnapshot(from: start, to: end)
        let sources = Dictionary(uniqueKeysWithValues: Set(snap.calendars.map(\.account)).map { ($0, "demo") })
        data = Overview(
            timeblocks: demoDataSource.listTimeblockLinks(),
            status: Status(
                obsidian: Status.Obsidian(connected: true, noteCount: 5),
                google: nil,
                eventkit: Status.EventKitStatus(connected: true),
                trello: Status.Trello(configured: true)
            ),
            calendar: CalendarData(events: snap.events, sources: sources),
            reminders: demoReminders,
            trello: nil,
            errors: nil
        )
        applyColors()
        hasLoadedOnce = true
        Task { await refresh(force: true) }
    }

    private func restoreRealState() {
        hidden = Set((UserDefaults.standard.stringArray(forKey: "hiddenSources") ?? []).compactMap(Source.init(rawValue:)))
        hiddenAccounts = Set(UserDefaults.standard.stringArray(forKey: "hiddenAccounts") ?? [])
        hiddenLists = Set(UserDefaults.standard.stringArray(forKey: "hiddenLists") ?? [])
        mutedCalendars = Set(UserDefaults.standard.stringArray(forKey: AlertSetting.mutedCalendars) ?? [])
        calendars = UserDefaults.standard.data(forKey: "calendars").flatMap { try? JSONDecoder().decode([CalendarInfo].self, from: $0) } ?? []
        calendarColors = UserDefaults.standard.dictionary(forKey: "calendarColors") as? [String: String] ?? [:]
        hiddenEvents = UserDefaults.standard.dictionary(forKey: "hiddenEvents") as? [String: String] ?? [:]
        hideWorkLocations = UserDefaults.standard.bool(forKey: "hideWorkLocations")
        showDone = UserDefaults.standard.bool(forKey: "showDone")
        useICloud = UserDefaults.standard.bool(forKey: "useICloud")
        localReminders = nil
        usingEventKit = false
        data = savedOverview().map(withPending) ?? Overview()
        applyColors()
        Task {
            await startEventKit()
            await startLocalCalendars(requestIfUndetermined: false)
            await refresh(force: true)
        }
    }

    func savedOverview() -> Overview? {
        (try? Data(contentsOf: Self.savedCopy)).flatMap { try? JSONDecoder().decode(Overview.self, from: $0) }
    }

    private func saveCopy(_ raw: Data) {
        guard !isDemoMode else { return }
        let url = Self.savedCopy
        disk.async {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? raw.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    /// Forgets the sign-in and everything saved on this device.
    func signOut() async {
        await WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                                      modifiedSince: .distantPast)
        removeSavedCopy()
        API.update {
            $0.cookie = nil
            $0.token = nil
            $0.cfAccessClientId = nil
            $0.cfAccessClientSecret = nil
        }
        forgetPending()
        Alerts.shared.clear()
        data = Overview()
        if dataMode == .selfHosted {
            needsSignIn = true
        }
    }

    func removeSavedCopy() {
        AgentModel.shared.clear()
        #if os(iOS)
        LiveMeeting.endAll()
        #endif
        let url = Self.savedCopy
        disk.async { try? FileManager.default.removeItem(at: url) }
        WidgetBridge.signedOut()
    }

    /// Reads a server answer off the main thread, so scrolling doesn't stutter while it loads.
    private func decode<T: Decodable & Sendable>(_ type: T.Type, from raw: Data) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try JSONDecoder().decode(type, from: raw) }.value
    }

    // MARK: Derived data

    /// Views ask for `events`, `reminders`, `cards`, and `tasksByDay` many times per redraw.
    private var visibleEvents: [Event]?
    private var cachedReminders: [Reminder]?
    private var cachedCards: [Card]?
    private var cachedTasksByDay: (tz: String, map: [Date: [TaskItem]])?

    private func invalidateDerived() {
        visibleEvents = nil
        cachedReminders = nil
        cachedCards = nil
        cachedTasksByDay = nil
    }

    var events: [Event] {
        if let visibleEvents { return visibleEvents }
        let found = shown(allEvents)
        visibleEvents = found
        return found
    }

    /// Dated reminders and deduplicated Trello cards grouped by day, cached until Store state or timezone changes.
    var tasksByDay: [Date: [TaskItem]] {
        let tz = Calendar.current.timeZone.identifier
        if let cachedTasksByDay, cachedTasksByDay.tz == tz { return cachedTasksByDay.map }
        var tasks: [TaskItem] = []
        if !hidden.contains(.reminders) { tasks += reminders.map(TaskItem.reminder) }
        if !hidden.contains(.trello) {
            let filterIndex = TrelloCalendarFilter.Index(visibleEvents: events, timeblocks: data.timeblocks ?? [])
            tasks += cards.filter { c in
                guard let due = DateParser.parse(c.due) else { return false }
                return !filterIndex.isRepresented(card: c, due: due)
            }.map(TaskItem.card)
        }
        var days: [Date: [TaskItem]] = [:]
        let cal = Calendar.current
        for task in tasks {
            guard let due = task.due, showDone || !task.done else { continue }
            days[cal.startOfDay(for: due), default: []].append(task)
        }
        cachedTasksByDay = (tz, days)
        return days
    }
    /// Every loaded event, switched off and hidden ones too.
    /// In Local-First mode, `LocalCalendarService` already reads iCloud + all other EventKit sources,
    /// so `iCloudEvents` is only appended in Self-Hosted mode.
    private var allEvents: [Event] {
        (data.calendar?.events ?? []) + (isLocalMode ? [] : (iCloudEvents + subscribedEvents))
    }
    /// What a calendar draws from these: visible ones, a meeting on several calendars once.
    func shown(_ events: [Event]) -> [Event] {
        let keys = Set(hiddenEvents.keys)
        return Event.collapsed(events.compactMap { event in
            if hideWorkLocations && event.isWorkLocation { return nil }
            guard isVisible(event) else { return nil }
            guard event.isHidden(in: keys) else { return event }
            guard showHidden else { return nil }
            var event = event
            event.isHiddenPreview = true
            return event
        })
    }
    /// The freshest copy of one event, whether or not it is drawn on its own.
    func find(_ event: Event) -> Event? {
        allEvents.first { $0.id == event.id && $0.account == event.account && $0.calendarId == event.calendarId }
    }
    func event(key: String) -> Event? { events.first { $0.key == key } ?? allEvents.first { $0.key == key } }
    func isHidden(_ event: Event) -> Bool { event.isHidden(in: Set(hiddenEvents.keys)) }

    // MARK: Hiding

    /// Hides from Lumetto only. Nothing changes in the calendar itself.
    func hide(_ events: [Event], series: Bool = false) {
        guard let first = events.first else { return }
        let before = hiddenEvents
        var next = hiddenEvents
        for event in events {
            guard let key = series ? event.seriesKey : event.hiddenKeys.first else { continue }
            next[key] = event.hiddenLabel(series: series)
        }
        hiddenEvents = next
        let name = first.summary ?? "event"
        show(series ? "Hid series “\(name)”" : "Hid “\(name)”") { self.hiddenEvents = before }
    }
    func unhide(_ events: [Event]) {
        let keys = events.flatMap { $0.hiddenKeys + [$0.seriesKey].compactMap { $0 } }
        unhide(keys: keys)
        show("Restored “\(events.first?.summary ?? "event")”")
    }
    func unhide(keys: [String]) {
        var next = hiddenEvents
        for key in keys { next[key] = nil }
        hiddenEvents = next
    }
    /// Whether an account/calendar pair is currently toggled on (neither its account/source nor the calendar itself is hidden).
    func isCalendarVisible(account: String?, calendarId: String?) -> Bool {
        if isLocalMode {
            let acct = account ?? "local"
            guard !hiddenAccounts.contains(acct) else { return false }
            return isShown(Store.calendarKey(acct, calendarId))
        }
        if account == SubscribedCalendar.accountSlug {
            return !hiddenAccounts.contains(SubscribedCalendar.accountSlug)
                && isShown(Store.calendarKey(SubscribedCalendar.accountSlug, calendarId))
        }
        if account == ICloudCalendars.account {
            return useICloud && isShown(Store.calendarKey(account, calendarId))
        }
        let source: Source = account == "work" ? .work : .personal
        return !hidden.contains(source) && isShown(Store.calendarKey(account, calendarId))
    }

    func isCalendarVisible(_ calendar: CalendarInfo) -> Bool {
        isCalendarVisible(account: calendar.account, calendarId: calendar.id)
    }

    /// Whether its account and calendar are switched on.
    func isVisible(_ event: Event) -> Bool {
        isCalendarVisible(account: event.account, calendarId: event.calendarId)
    }

    /// Dynamic calendar groups derived from `EKCalendar.source.title` in Local-First mode,
    /// or server accounts in Self-Hosted mode.
    var accountGroups: [CalendarAccountGroup] {
        if isLocalMode {
            let grouped = Dictionary(grouping: calendars) { $0.account }
            return grouped.map { slug, cals in
                let title = cals.first?.sourceTitle ?? slug.capitalized
                return CalendarAccountGroup(slug: slug, title: title, calendars: cals)
            }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        }
        var groups: [CalendarAccountGroup] = []
        for (slug, label) in [("work", "Work"), ("personal", "Personal")] {
            groups.append(CalendarAccountGroup(slug: slug, title: label, calendars: calendars.filter { $0.account == slug }))
        }
        return groups
    }

    /// All writable account groups (excludes read-only groups such as Subscribed).
    var writableAccountGroups: [CalendarAccountGroup] {
        accountGroups.filter { $0.calendars.contains { $0.writable != false && $0.readOnly != true } }
    }

    var allSubscribedCalendars: [CalendarInfo] {
        if isDemoMode { return [] }
        return isLocalMode ? calendars.filter(\.isLumettoSubscription) : subscribedCalendars
    }

    /// All writable calendars across every connected account (Local-First or Self-Hosted).
    var writableCalendars: [CalendarInfo] {
        if isLocalMode {
            return calendars.filter { $0.writable != false && $0.readOnly != true }
        }
        let google = calendars.filter { ($0.account == "work" || $0.account == "personal") && $0.readOnly != true }
        let base = google.isEmpty
            ? [CalendarInfo(id: "primary", account: "work", name: "Work", sourceTitle: "Work"),
               CalendarInfo(id: "primary", account: "personal", name: "Personal", sourceTitle: "Personal")]
            : google
        return base + iCloudTargets
    }

    enum CalendarRole { case work, personal }

    /// Resolves a stored `"account::calendarId"` key against writable calendars (matching iCloud by name if needed).
    func calendar(forKey key: String) -> CalendarInfo? {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let sep = trimmed.range(of: "::") else { return nil }
        let acct = String(trimmed[..<sep.lowerBound])
        let idOrName = String(trimmed[sep.upperBound...])
        let all = writableCalendars
        if let exact = all.first(where: { $0.account == acct && $0.id == idOrName }) {
            return exact
        }
        if acct == ICloudCalendars.account {
            return all.first { $0.account == acct && $0.name == idOrName }
        }
        return nil
    }

    /// Resolves the user's preferred default Work or Personal calendar, with sensible fallbacks.
    func defaultCalendar(for role: CalendarRole) -> CalendarInfo? {
        let storedKey = role == .work ? NewItemDefaults.workCalendarKey : NewItemDefaults.personalCalendarKey
        if let saved = calendar(forKey: storedKey) { return saved }
        let all = writableCalendars
        let preferredAccount = role == .work ? "work" : "personal"
        if let primary = all.first(where: { $0.account == preferredAccount && $0.id == "primary" }) {
            return primary
        }
        if let accountMatch = all.first(where: { $0.account == preferredAccount }) {
            return accountMatch
        }
        if role == .work, let workNamed = all.first(where: {
            $0.name.localizedCaseInsensitiveContains("work") || ($0.sourceTitle ?? "").localizedCaseInsensitiveContains("work")
        }) {
            return workNamed
        }
        if role == .personal, let personalNamed = all.first(where: {
            $0.name.localizedCaseInsensitiveContains("personal") || $0.name.localizedCaseInsensitiveContains("home")
        }) {
            return personalNamed
        }
        return all.first
    }

    var defaultTrelloListID: String? {
        if let chosen = NewItemDefaults.trelloListId,
           boards.contains(where: { ($0.lists ?? []).contains { $0.id == chosen } }) {
            return chosen
        }
        return boards.first?.lists?.first?.id
    }

    func trelloListLabel(for id: String?) -> String? {
        guard let id, !id.isEmpty else { return nil }
        for board in boards {
            if let list = (board.lists ?? []).first(where: { $0.id == id }) {
                return "\(board.name) — \(list.name)"
            }
        }
        return nil
    }
    /// Without the hidden lists. Look things up by id in `allReminders` and `allCards`.
    var reminders: [Reminder] {
        if let cachedReminders { return cachedReminders }
        let found = allReminders.filter { !hiddenLists.contains(Store.reminderKey($0.listId ?? "")) }
        cachedReminders = found
        return found
    }
    var cards: [Card] {
        if let cachedCards { return cachedCards }
        let found = allCards.filter { !hiddenLists.contains(Store.trelloKey($0.listId ?? "")) }
        cachedCards = found
        return found
    }
    var allReminders: [Reminder] { (usingEventKit ? localReminders?.items : nil) ?? data.reminders?.items ?? [] }
    var allCards: [Card] { data.trello?.cards ?? [] }
    var lists: [ReminderList] { (usingEventKit ? localReminders?.lists : nil) ?? data.reminders?.lists ?? [] }
    var boards: [Board] { data.trello?.boards ?? [] }
    var remindersOffline: Bool { !usingEventKit && data.reminders?.error != nil }

    // MARK: What's shown

    nonisolated static func calendarKey(_ account: String?, _ id: String?) -> String {
        "cal:\(account ?? "personal"):\(id ?? "primary")"
    }
    nonisolated static func reminderKey(_ listID: String) -> String { "rem:" + listID }
    nonisolated static func trelloKey(_ listID: String) -> String { "list:" + listID }

    /// For filters. Pickers that save something new use `lists` and `boards`, which have everything.
    var shownLists: [ReminderList] { lists.filter { !hiddenLists.contains(Store.reminderKey($0.id)) } }
    var shownBoards: [Board] {
        boards.compactMap { board in
            var board = board
            let all = board.lists ?? []
            board.lists = all.filter { !hiddenLists.contains(Store.trelloKey($0.id)) }
            return !all.isEmpty && board.lists?.isEmpty == true ? nil : board
        }
    }

    /// Lists and each account's main calendar start on. In Local-First mode, all EventKit calendars
    /// start on so a fresh install immediately displays the user's schedule.
    nonisolated static func startsHidden(_ key: String) -> Bool {
        if key.hasPrefix("cal:\(SubscribedCalendar.accountSlug):") { return false }
        if LumettoMode.current == .local { return false }
        return key.hasPrefix("cal:") && !key.hasSuffix(":primary")
    }
    func isShown(_ key: String) -> Bool {
        if isDemoMode { return !hiddenLists.contains(key) }
        return hiddenLists.contains(key) == Store.startsHidden(key)
    }
    /// Shows or hides every list on a board at once (single `hiddenLists` write).
    func setShown(_ board: Board, _ shown: Bool) {
        var next = hiddenLists
        for list in board.lists ?? [] {
            let key = Store.trelloKey(list.id)
            if shown == Store.startsHidden(key) { next.insert(key) } else { next.remove(key) }
        }
        if next != hiddenLists { hiddenLists = next }
    }
    func allShown(_ board: Board) -> Bool { (board.lists ?? []).allSatisfy { isShown(Store.trelloKey($0.id)) } }
    /// "5/12 lists" while some are hidden.
    var trelloListSummary: String? {
        let all = boards.flatMap { $0.lists ?? [] }
        let shown = all.filter { isShown(Store.trelloKey($0.id)) }.count
        return shown < all.count ? "\(shown)/\(all.count) lists" : nil
    }

    func applyColors() {
        SourceColors.chosen = calendarColors
        SourceColors.original = Dictionary((calendars + iCloudCalendars + subscribedCalendars).compactMap { c in c.color.map { ("\(c.account)/\(c.id)", $0) } },
                                           uniquingKeysWith: { first, _ in first })
        publishWidgetPrefs()
    }

    private func publishWidgetPrefs() {
        guard !isDemoMode else { return }
        WidgetBridge.publish(Shared.Prefs(hidden: hidden.map(\.rawValue).sorted(), hiddenLists: hiddenLists.sorted(),
                                          calendarColors: calendarColors, originalColors: SourceColors.original,
                                          useICloud: useICloud, hiddenEvents: hiddenEvents.keys.sorted(),
                                          showTitlesWhenLocked: showTitlesWhenLocked))
    }

    func color(account: String, calendar: String) -> Color {
        let key = "\(account)/\(calendar)"
        return Color(hexString: calendarColors[key]) ?? Color(hexString: SourceColors.original[key])
            ?? (account == "work" ? .work : .personal)
    }

    func setShown(_ key: String, _ shown: Bool) {
        if isDemoMode {
            if shown { hiddenLists.remove(key) } else { hiddenLists.insert(key) }
            return
        }
        if shown == Store.startsHidden(key) { hiddenLists.insert(key) } else { hiddenLists.remove(key) }
    }

    func isCalendarMuted(for account: String?, calendarId: String?) -> Bool {
        mutedCalendars.contains(Store.calendarKey(account, calendarId))
    }

    func isCalendarMuted(_ calendar: CalendarInfo) -> Bool {
        isCalendarMuted(for: calendar.account, calendarId: calendar.id)
    }

    func isNotificationsEnabled(for account: String?, calendarId: String?) -> Bool {
        isCalendarVisible(account: account, calendarId: calendarId) && !isCalendarMuted(for: account, calendarId: calendarId)
    }

    func isNotificationsEnabled(for calendar: CalendarInfo) -> Bool {
        isNotificationsEnabled(for: calendar.account, calendarId: calendar.id)
    }

    func setNotificationsEnabled(_ enabled: Bool, for account: String?, calendarId: String?) {
        let key = Store.calendarKey(account, calendarId)
        if enabled {
            mutedCalendars.remove(key)
        } else {
            mutedCalendars.insert(key)
        }
    }

    func setNotificationsEnabled(_ enabled: Bool, for calendar: CalendarInfo) {
        setNotificationsEnabled(enabled, for: calendar.account, calendarId: calendar.id)
    }

    func shouldAlert(for event: Event) -> Bool {
        event.isAlertAllowed(mutedCalendarKeys: mutedCalendars) { account, calendarId in
            isCalendarVisible(account: account, calendarId: calendarId)
        }
    }

    /// All known calendars grouped by account for per-calendar notification settings.
    var alertCalendarGroups: [CalendarAccountGroup] {
        if isLocalMode {
            let regular = accountGroups.filter { $0.slug != SubscribedCalendar.accountSlug && !$0.calendars.isEmpty }
            let subs = accountGroups.filter { $0.slug == SubscribedCalendar.accountSlug && !$0.calendars.isEmpty }
            return regular + subs
        }
        var groups: [CalendarAccountGroup] = []
        let work = calendars.filter { $0.account == "work" }
        if !work.isEmpty { groups.append(CalendarAccountGroup(slug: "work", title: "Work", calendars: work)) }
        let personal = calendars.filter { $0.account == "personal" }
        if !personal.isEmpty { groups.append(CalendarAccountGroup(slug: "personal", title: "Personal", calendars: personal)) }
        if useICloud && !iCloudCalendars.isEmpty {
            groups.append(CalendarAccountGroup(slug: ICloudCalendars.account, title: "iCloud", calendars: iCloudCalendars))
        }
        if !subscribedCalendars.isEmpty {
            groups.append(CalendarAccountGroup(slug: SubscribedCalendar.accountSlug, title: "Subscribed", calendars: subscribedCalendars))
        }
        return groups
    }

    /// Number of known calendars currently excluded from the calendar grid.
    var hiddenCalendarCount: Int {
        alertCalendarGroups.flatMap(\.calendars).filter { !isCalendarVisible($0) }.count
    }

    /// Offline, or on a server without this, the list stays as it was.
    func loadCalendars(force: Bool = false) async {
        if isDemoMode {
            let demo = demoDataSource.calendars()
            if demo != calendars { calendars = demo }
            return
        }
        if isLocalMode {
            let local = localDataSource.calendars.calendars()
                + localDataSource.google.cachedCalendars()
                + localDataSource.subscriptions.calendars()
            if local != calendars { calendars = local }
            return
        }
        let subs = localDataSource.subscriptions.calendars()
        if subs != subscribedCalendars { subscribedCalendars = subs }
        struct Reply: Decodable { var calendars: [CalendarInfo] }
        let query = force ? ["includeMeta": "1", "refresh": "1"] : ["includeMeta": "1"]
        guard let raw = try? await API.send("GET", "/calendar/calendars", query: query),
              let reply = try? JSONDecoder().decode(Reply.self, from: raw) else { return }
        // The main calendar first, then by name.
        let stamped = reply.calendars.map { cal -> CalendarInfo in
            var copy = cal
            if copy.provider == nil && (copy.account == "work" || copy.account == "personal") {
                copy.provider = "google-server"
            }
            return copy
        }
        let sorted = stamped.sorted {
            ($0.id != "primary" ? 1 : 0, $0.name.lowercased()) < ($1.id != "primary" ? 1 : 0, $1.name.lowercased())
        }
        if sorted != calendars { calendars = sorted }
    }

    func reloadSubscribed(force: Bool = false) {
        Task { [weak self] in
            await self?.reloadSubscribedAndWait(force: force)
        }
    }

    func reloadSubscribedAndWait(force: Bool = false) async {
        guard !isDemoMode else { return }
        subscribedGeneration += 1
        let mine = subscribedGeneration
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: -Store.loadedMargin, to: anchor)!
        let end = cal.date(byAdding: .day, value: dayCount + Store.loadedMargin, to: anchor)!
        let result = await localDataSource.subscriptions.fetchEvents(from: start, to: end, force: force)
        guard mine == subscribedGeneration else { return }
        if result.calendars != subscribedCalendars { subscribedCalendars = result.calendars }
        if result.events != subscribedEvents { subscribedEvents = result.events }
    }

    // MARK: Calendar Management

    func writableCalendarSources() -> [CalendarSourceInfo] {
        guard isLocalMode, !isDemoMode else { return [] }
        return localDataSource.calendars.writableSources()
    }

    @discardableResult
    func subscribeToCalendar(url: String, name: String?, colorHex: String?) async throws -> (SubscribedCalendar, Int) {
        let result = try await localDataSource.subscriptions.subscribe(urlString: url, name: name, colorHex: colorHex)
        await loadCalendars()
        if isLocalMode {
            await refresh(force: false)
        } else {
            reloadSubscribed(force: false)
        }
        show("Subscribed to “\(result.subscription.name)” (\(result.eventCount) event\(result.eventCount == 1 ? "" : "s"))")
        return result
    }

    func updateSubscribedCalendar(id: String, name: String, url: String, colorHex: String) async throws {
        let updated = try await localDataSource.subscriptions.update(id: id, name: name, urlString: url, colorHex: colorHex)
        // Clear any old override color so the edited subscription color displays cleanly.
        calendarColors["\(SubscribedCalendar.accountSlug)/\(id)"] = nil
        await loadCalendars()
        if isLocalMode {
            await refresh(force: false)
        } else {
            reloadSubscribed(force: false)
        }
        show("Updated “\(updated.name)”")
    }

    func deleteSubscribedCalendar(id: String) async {
        let name = allSubscribedCalendars.first(where: { $0.id == id })?.name ?? "subscription"
        localDataSource.subscriptions.delete(id: id)
        calendarColors["\(SubscribedCalendar.accountSlug)/\(id)"] = nil
        hiddenLists.remove(Store.calendarKey(SubscribedCalendar.accountSlug, id))
        mutedCalendars.remove(Store.calendarKey(SubscribedCalendar.accountSlug, id))
        await loadCalendars()
        if isLocalMode {
            await refresh(force: false)
        } else {
            reloadSubscribed(force: false)
        }
        show("Removed “\(name)”")
    }

    func refreshSubscribedCalendars() async {
        guard !isDemoMode else { return }
        if isLocalMode {
            let cal = Calendar.current
            let start = cal.date(byAdding: .day, value: -Store.loadedMargin, to: anchor)!
            let end = cal.date(byAdding: .day, value: dayCount + Store.loadedMargin, to: anchor)!
            let res = await localDataSource.subscriptions.fetchEvents(from: start, to: end, force: true)
            await loadCalendars()
            await refresh(force: false)
            let failed = res.calendars.filter { $0.lastError != nil }.count
            show(failed == 0 ? "Refreshed subscriptions" : "Refreshed (\(failed) failed)", isError: failed > 0)
        } else {
            let cal = Calendar.current
            let start = cal.date(byAdding: .day, value: -Store.loadedMargin, to: anchor)!
            let end = cal.date(byAdding: .day, value: dayCount + Store.loadedMargin, to: anchor)!
            let res = await localDataSource.subscriptions.fetchEvents(from: start, to: end, force: true)
            subscribedCalendars = res.calendars
            subscribedEvents = res.events
            let failed = res.calendars.filter { $0.lastError != nil }.count
            show(failed == 0 ? "Refreshed subscriptions" : "Refreshed (\(failed) failed)", isError: failed > 0)
        }
    }

    @discardableResult
    func createLocalCalendar(title: String, sourceId: String?, colorHex: String?) async throws -> CalendarInfo {
        let created = try localDataSource.calendars.createCalendar(title: title, sourceId: sourceId, colorHex: colorHex)
        await loadCalendars()
        await refresh(force: false)
        show("Created calendar “\(created.name)”")
        return created
    }

    func updateLocalCalendar(id: String, title: String, colorHex: String?) async throws {
        let updated = try localDataSource.calendars.updateCalendar(id: id, title: title, colorHex: colorHex)
        if colorHex != nil {
            calendarColors["\(updated.account)/\(id)"] = nil
        }
        await loadCalendars()
        await refresh(force: false)
        show("Updated “\(updated.name)”")
    }

    func deleteLocalCalendar(id: String) async throws {
        let match = calendars.first(where: { $0.id == id })
        let name = match?.name ?? "calendar"
        try localDataSource.calendars.deleteCalendar(id: id)
        if let match {
            calendarColors["\(match.account)/\(id)"] = nil
            hiddenLists.remove(Store.calendarKey(match.account, id))
            mutedCalendars.remove(Store.calendarKey(match.account, id))
        }
        await loadCalendars()
        await refresh(force: false)
        show("Deleted “\(name)”")
    }

    // MARK: Google Calendar Management (Local-First Direct + Self-Hosted)

    func manageableGoogleAccounts() -> [(slug: String, title: String)] {
        if isDemoMode { return [] }
        if isLocalMode {
            return localDataSource.google.accounts().map { ($0.accountSlug, $0.sourceTitle) }
        }
        var result: [(slug: String, title: String)] = []
        let accts = data.status?.google?.accounts
        for (slug, label) in [("work", "Google · Work"), ("personal", "Google · Personal")] {
            let connected = accts?[slug]?.connected == true || calendars.contains { $0.account == slug }
            if connected {
                result.append((slug, label))
            }
        }
        return result
    }

    @discardableResult
    func createGoogleCalendar(account: String, title: String, colorHex: String?) async throws -> CalendarInfo {
        let created: CalendarInfo
        if account.hasPrefix(DirectGoogleCalendarClient.accountPrefix) || isLocalMode {
            created = try await localDataSource.google.createCalendar(accountSlug: account, title: title, colorHex: colorHex)
        } else {
            var body: [String: Any] = ["account": account, "name": title.trimmingCharacters(in: .whitespacesAndNewlines)]
            if let colorHex { body["color"] = colorHex }
            let raw = try await API.send("POST", "/calendar/calendars", body: body)
            var decoded = try JSONDecoder().decode(CalendarInfo.self, from: raw)
            decoded.provider = "google-server"
            created = decoded
        }
        await loadCalendars()
        await refresh(force: true)
        show("Created Google calendar “\(created.name)”")
        return created
    }

    @discardableResult
    func subscribeGoogleCalendar(account: String, calendarId: String, title: String?, colorHex: String?) async throws -> CalendarInfo {
        let added: CalendarInfo
        if account.hasPrefix(DirectGoogleCalendarClient.accountPrefix) || isLocalMode {
            added = try await localDataSource.google.subscribeCalendar(accountSlug: account, calendarId: calendarId, title: title, colorHex: colorHex)
        } else {
            var body: [String: Any] = [
                "account": account,
                "calendarId": calendarId.trimmingCharacters(in: .whitespacesAndNewlines),
            ]
            if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                body["name"] = title
            }
            if let colorHex { body["color"] = colorHex }
            let raw = try await API.send("POST", "/calendar/calendars/subscribe", body: body)
            var decoded = try JSONDecoder().decode(CalendarInfo.self, from: raw)
            decoded.provider = "google-server"
            added = decoded
        }
        await loadCalendars()
        await refresh(force: true)
        show("Added Google calendar “\(added.name)”")
        return added
    }

    func updateGoogleCalendar(calendar: CalendarInfo, title: String, colorHex: String?) async throws {
        if calendar.provider == "google" || calendar.account.hasPrefix(DirectGoogleCalendarClient.accountPrefix) {
            let updated = try await localDataSource.google.updateCalendar(
                accountSlug: calendar.account,
                calendarId: calendar.id,
                title: title,
                colorHex: colorHex
            )
            if colorHex != nil { calendarColors["\(updated.account)/\(updated.id)"] = nil }
        } else {
            var body: [String: Any] = ["name": title.trimmingCharacters(in: .whitespacesAndNewlines)]
            if let colorHex { body["color"] = colorHex }
            _ = try await API.send("PATCH", "/calendar/calendars/\(calendar.account)/\(API.escape(calendar.id))", body: body)
            if colorHex != nil { calendarColors["\(calendar.account)/\(calendar.id)"] = nil }
        }
        await loadCalendars()
        await refresh(force: true)
        show("Updated “\(title)”")
    }

    func deleteGoogleCalendar(calendar: CalendarInfo, permanent: Bool) async throws {
        if calendar.provider == "google" || calendar.account.hasPrefix(DirectGoogleCalendarClient.accountPrefix) {
            try await localDataSource.google.deleteCalendar(accountSlug: calendar.account, calendarId: calendar.id, permanent: permanent)
        } else {
            _ = try await API.send(
                "DELETE",
                "/calendar/calendars/\(calendar.account)/\(API.escape(calendar.id))",
                query: ["permanent": permanent ? "1" : "0"]
            )
        }
        calendarColors["\(calendar.account)/\(calendar.id)"] = nil
        hiddenLists.remove(Store.calendarKey(calendar.account, calendar.id))
        mutedCalendars.remove(Store.calendarKey(calendar.account, calendar.id))
        await loadCalendars()
        await refresh(force: true)
        show(permanent ? "Deleted “\(calendar.name)”" : "Unsubscribed from “\(calendar.name)”")
    }

    func startLocalCalendars(requestIfUndetermined: Bool = true) async {
        guard isLocalMode, !isDemoMode else { return }
        let granted = requestIfUndetermined
            ? await localDataSource.calendars.requestAccess()
            : localDataSource.calendars.isAuthorized
        guard granted else { return }
        if localCalendarObserver == nil {
            localCalendarObserver = localDataSource.calendars.observeChanges { [weak self] in
                Task { @MainActor in await self?.refresh() }
            }
        }
        await refresh()
    }

    var days: [Date] { (0..<dayCount).map { Calendar.current.date(byAdding: .day, value: $0, to: anchor)! } }

    var rangeTitle: String {
        let last = days.last ?? anchor
        if dayCount == 1 { return anchor.formatted(.dateTime.weekday(.abbreviated).month(.wide).day()) }
        let start = anchor.formatted(.dateTime.month(.abbreviated).day())
        let sameMonth = Calendar.current.isDate(anchor, equalTo: last, toGranularity: .month)
        let end = sameMonth ? last.formatted(.dateTime.day()) : last.formatted(.dateTime.month(.abbreviated).day())
        return "\(start) – \(end)"
    }

    var rangeSubtitle: String {
        let week = Calendar(identifier: .iso8601).component(.weekOfYear, from: anchor)
        let end = Calendar.current.date(byAdding: .day, value: dayCount, to: anchor)!
        let booked = events.compactMap { e -> TimeInterval? in
            guard e.isHiddenPreview != true, e.allDay != true, !e.isDeclined, let s = e.startDate, let f = e.endDate, s >= anchor, s < end else { return nil }
            return f.timeIntervalSince(s)
        }
        let minutes = Int(booked.reduce(0, +) / 60)
        let h = minutes / 60, m = minutes % 60
        let time = h > 0 && m > 0 ? "\(h)h \(m)m" : h > 0 ? "\(h)h" : "\(m)m"
        return "W\(week) · \(time) booked · \(booked.count) event\(booked.count == 1 ? "" : "s")"
    }

    // MARK: Navigation

    func jump(to date: Date) {
        anchor = Calendar.current.startOfDay(for: date)
        miniMonth = date
        Task { await syncCalendar() }
    }
    func shift(days: Int) { jump(to: Calendar.current.date(byAdding: .day, value: days, to: anchor)!) }
    /// Where a scroll ended up. The calendar already shows those days.
    func scroll(days: Int) { shift(days: days) }
    func setDayCount(_ n: Int) {
        dayCount = max(1, min(14, n))
        Task { await syncCalendar() }
    }

    // MARK: Loading

    /// Days of events loaded on each side of the ones in view, so scrolling weeks away finds them there.
    nonisolated static let loadedMargin = 28

    private var rangeQuery: [String: String] {
        let cal = Calendar.current
        // Extra days on both sides, so scrolling shows events before the next load.
        // Without "allCalendars" the server sends only each account's main calendar.
        return ["allCalendars": "1",
                "start": cal.date(byAdding: .day, value: -Store.loadedMargin, to: anchor)!.ISO8601Format(),
                "end": cal.date(byAdding: .day, value: dayCount + Store.loadedMargin, to: anchor)!.ISO8601Format()]
    }

    /// Like the web app, moving around the calendar only reloads events, not tasks.
    private func syncCalendar() async {
        if isLocalMode {
            calendarGeneration += 1
            let mine = calendarGeneration
            let cal = Calendar.current
            let start = cal.date(byAdding: .day, value: -Store.loadedMargin, to: anchor)!
            let end = cal.date(byAdding: .day, value: dayCount + Store.loadedMargin, to: anchor)!
            let fetched = await fetchLocalEvents(from: start, to: end)
            guard mine == calendarGeneration else { return }
            if fetched.calendars != calendars { calendars = fetched.calendars }
            var next = data
            let sources = Dictionary(uniqueKeysWithValues: Set(fetched.calendars.map(\.account)).map { ($0, isDemoMode ? "demo" : "eventkit") })
            next.calendar = CalendarData(events: fetched.events, sources: sources)
            if next != data { data = next }
            if error != nil { error = nil }
            return
        }
        reloadICloud()
        reloadSubscribed()
        // Before the first full load there are no tasks yet, so get everything.
        guard data.reminders != nil else { return await refresh() }
        calendarGeneration += 1
        let mine = calendarGeneration
        do {
            let raw = try await API.send("GET", "/calendar/events", query: rangeQuery)
            let calendar = try await decode(CalendarData.self, from: raw)
            let problems = try await decode(CalendarProblems.self, from: raw).errors ?? [:]
            guard mine == calendarGeneration else { return }
            var next = data
            next.calendar = calendar
            next.errors?["calendar"] = problems.isEmpty ? nil : problems.map { "\($0.key): \($0.value)" }.joined(separator: "; ")
            next = withPending(next)
            // Publishing redraws the window, so skip it when the new range holds nothing new.
            if next != data {
                overviewETag = nil
                data = next
            }
            if error != nil { error = nil }
        } catch is NeedsSignIn {
            needsSignIn = true
        } catch {
            guard mine == calendarGeneration else { return }
            self.error = error.localizedDescription
        }
    }

    func refresh(force: Bool = false, skipSideLoads: Bool = false) async {
        let key = "\(dataMode.rawValue)-\(anchor.timeIntervalSince1970)-\(dayCount)"
        if !force, let active = activeRefresh, active.key == key {
            await active.task.value
            return
        }
        let work = Task { @MainActor in
            await self.performRefresh(force: force, skipSideLoads: skipSideLoads)
        }
        activeRefresh = (key, work)
        await work.value
        if activeRefresh?.task == work {
            activeRefresh = nil
        }
    }

    private func performRefresh(force: Bool, skipSideLoads: Bool) async {
        if isLocalMode {
            generation += 1
            let mine = generation
            let cal = Calendar.current
            let start = cal.date(byAdding: .day, value: -Store.loadedMargin, to: anchor)!
            let end = cal.date(byAdding: .day, value: dayCount + Store.loadedMargin, to: anchor)!
            if !isDemoMode && !localDataSource.calendars.isAuthorized {
                _ = await localDataSource.calendars.requestAccess()
            }
            do {
                let overview = try await dataSource.fetchOverview(start: start, end: end, days: dayCount, force: force)
                let localCals = isDemoMode
                    ? demoDataSource.calendars()
                    : (localDataSource.calendars.calendars()
                        + localDataSource.google.cachedCalendars()
                        + localDataSource.subscriptions.calendars())
                guard mine == generation else { return }
                if localCals != calendars { calendars = localCals }
                if overview != data { data = overview }
                if isDemoMode {
                    let rem = demoDataSource.fetchReminders()
                    SourceColors.lists = Dictionary((rem.lists ?? []).compactMap { l in l.color.map { (l.id, $0) } },
                                                    uniquingKeysWith: { first, _ in first })
                    localReminders = rem
                    usingEventKit = true
                } else {
                    let today = cal.startOfDay(for: .now)
                    let offset = cal.dateComponents([.day], from: today, to: anchor).day ?? 0
                    let coversWidgets = offset - Store.loadedMargin <= 0 && offset + dayCount + Store.loadedMargin >= 8
                    let snapshot = overview
                    Task.detached(priority: .utility) {
                        if let encoded = try? JSONEncoder().encode(snapshot) {
                            await MainActor.run {
                                self.saveCopy(encoded)
                                Task { await WidgetBridge.publish(overview: coversWidgets ? encoded : nil) }
                            }
                        }
                    }
                    SettingsSync.shared.dataLoaded()
                }
                if error != nil { error = nil }
            } catch {
                guard mine == generation else { return }
                self.error = error.localizedDescription
            }
            hasLoadedOnce = true
            return
        }
        keepSending()
        if !skipSideLoads {
            reloadICloud()
            reloadSubscribed(force: force)
        }
        generation += 1
        let mine = generation
        let seenCalendar = calendarGeneration
        var query = rangeQuery
        query["days"] = String(dayCount)
        if force { query["refresh"] = "1" }
        do {
            let (raw, tag) = try await API.overview(query: query, etag: force ? nil : overviewETag)
            guard mine == generation else { return }  // a newer request has replaced this one
            guard let raw else {
                hasLoadedOnce = true
                if error != nil { error = nil }
                if !pending.isEmpty { Task { await sendPending() } }
                return
            }
            var decoded = try await decode(Overview.self, from: raw)
            guard mine == generation else { return }
            saveCopy(raw)
            let today = Calendar.current.startOfDay(for: .now)
            let offset = Calendar.current.dateComponents([.day], from: today, to: anchor).day ?? 0
            let coversWidgets = offset - Store.loadedMargin <= 0 && offset + dayCount + Store.loadedMargin >= 8
            Task { await WidgetBridge.publish(overview: coversWidgets ? raw : nil) }
            // If the calendar moved while this loaded, its events are for the old days.
            if seenCalendar != calendarGeneration {
                decoded.calendar = data.calendar
                decoded.errors?["calendar"] = data.errors?["calendar"]
            }
            decoded = withPending(decoded)
            // Publishing redraws the window, so skip it when nothing changed.
            if decoded != data { data = decoded }
            SettingsSync.shared.dataLoaded()
            overviewETag = seenCalendar == calendarGeneration ? tag : nil
            hasLoadedOnce = true
            if error != nil { error = nil }
            // The server answers, so anything waiting can go.
            if !pending.isEmpty { Task { await sendPending() } }
        } catch is NeedsSignIn {
            hasLoadedOnce = true
            needsSignIn = true
        } catch {
            guard mine == generation else { return }
            hasLoadedOnce = true
            self.error = error.localizedDescription
        }
    }

    /// Forces a full reload across every active data source (EventKit, iCloud, Direct Google,
    /// iCal subscriptions, Trello, Reminders, Self-Hosted server, widgets, and alerts).
    func forceRefresh(showFeedback: Bool = true) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        overviewETag = nil
        if !isLocalMode && !isDemoMode && !pending.isEmpty {
            await sendPending()
        }

        await refresh(force: true, skipSideLoads: true)

        if !isLocalMode {
            await loadCalendars(force: true)
            if !isDemoMode {
                await reloadSubscribedAndWait(force: true)
                if useICloud {
                    await reloadICloudAndWait(force: true)
                }
            }
        }

        if usingEventKit {
            await reloadEventKit(force: true)
        }

        if !isDemoMode {
            await Alerts.shared.sync()
            #if os(iOS)
            await LiveMeeting.sync(self, canStart: true)
            #endif
        }

        refreshCount += 1

        if showFeedback {
            if let error, !error.isEmpty {
                show("Refresh failed: \(error)", isError: true)
            } else {
                show("Refreshed")
            }
        }
    }

    /// Runs lightweight background mirror sync when enabled & unlocked with Pro.
    func runScheduledMirrorIfEnabled() async {
        guard isLocalMode, !isDemoMode, EntitlementStore.shared.has(.busyMirroring) else { return }
        let cfg = localDataSource.mirrorStore.loadConfig()
        guard cfg.enabled, !cfg.sourceCalendarId.isEmpty, !cfg.destinationCalendarId.isEmpty else { return }
        _ = try? await localDataSource.runLocalMirror(config: cfg, dryRun: false)
    }

    /// Follows changes: CloudKit + EventKit in Local-First mode; SSE stream in Self-Hosted mode.
    func followChanges(requestIfUndetermined: Bool = true) async {
        if isDemoMode {
            applyColors()
            return
        }
        SettingsSync.shared.attach(self)
        applyColors()
        if isLocalMode {
            await startLocalCalendars(requestIfUndetermined: requestIfUndetermined)
            await CloudKitSyncManager.shared.startIfAvailable()
            await SettingsSync.shared.sync()
            while !Task.isCancelled && isLocalMode {
                try? await Task.sleep(for: .seconds(300))
                guard !Task.isCancelled, isLocalMode else { break }
                await runScheduledMirrorIfEnabled()
                await SettingsSync.shared.sync()
            }
            return
        }
        watchICloud()
        let network = NWPathMonitor()
        network.start(queue: .global(qos: .utility))
        defer { network.cancel() }
        var delay = 10
        while !Task.isCancelled && !isLocalMode {
            let connected = Date.now
            // Sends what was queued while offline, on each new connection.
            Task { await VaultUsage.sync() }
            Task { await SettingsSync.shared.sync() }
            Task { await Alerts.shared.sync() }
            Task { await loadCalendars() }
            try? await API.listen(usage: { Task { await VaultUsage.sync() } },
                                  preferences: {
                                      Task { await SettingsSync.shared.sync() }
                                      Task { await Alerts.shared.sync() }
                                  }) {
                // Our own writes already reload.
                guard Date.now.timeIntervalSince(lastWrite) > 1.5 else { return }
                pendingSync?.cancel()
                pendingSync = Task {
                    do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
                    // Only the wait is cancelled: a later event must not abort a reload in flight.
                    Task {
                        await refresh()
                    }
                }
            }
            // A stream that held for a while reconnects soon. One that keeps failing is asked less often.
            if Date.now.timeIntervalSince(connected) > 60 { delay = 10 }
            try? await Task.sleep(for: .seconds(delay))
            delay = min(delay * 2, 120)
            while !Task.isCancelled && !isLocalMode && network.currentPath.status == .unsatisfied {
                try? await Task.sleep(for: .seconds(2))
                delay = 10
            }
        }
    }

    // MARK: Changes

    func show(_ message: String, isError: Bool = false, undo: (() async -> Void)? = nil) {
        let toast = Toast(message: message, isError: isError, undo: undo)
        self.toast = toast
        Task {
            try? await Task.sleep(for: .seconds(undo == nil && !isError ? 3.4 : 5.8))
            if self.toast?.id == toast.id { self.toast = nil }
        }
    }

    /// Sends a change, then reloads so the screen shows what is stored.
    /// In Local-First mode, routes calendar, Trello, and time-block writes directly to `LocalDataSource`.
    @discardableResult
    func write(_ method: String, _ path: String, _ body: [String: Any]? = nil,
               success: String? = nil, undo: (() async -> Void)? = nil) async -> Bool {
        if isLocalMode {
            return await writeLocal(method, path, body, success: success, undo: undo)
        }
        if let done = writeICloud(method, path, body) {
            if done, let success { show(success, undo: undo) }
            return done
        }
        lastWrite = .now
        overviewETag = nil
        do {
            if try await deliver(method, path, body) {
                show("Saved offline · will send when you’re back online", undo: undo)
                return true
            }
        } catch is NeedsSignIn {
            needsSignIn = true
            return false
        } catch {
            show(error.localizedDescription, isError: true)
            return false
        }
        if let success { show(success, undo: undo) }
        await refresh()
        return true
    }

    private func writeLocal(_ method: String, _ path: String, _ body: [String: Any]?,
                            success: String?, undo: (() async -> Void)?) async -> Bool {
        do {
            if path == "/calendar/events", method == "POST" {
                let b = body ?? [:]
                let summary = (b["summary"] as? String) ?? "Untitled"
                let allDay = b["allDay"] as? Bool == true
                let start = DateParser.parse(b["start"] as? String) ?? .now
                let end = DateParser.parse(b["end"] as? String) ?? start.addingTimeInterval(3600)
                let acct = (b["account"] as? String) ?? writableCalendars.first?.account ?? "local"
                let calId = b["calendarId"] as? String
                _ = try await dataSource.createEvent(CalendarEventInput(
                    account: acct,
                    calendarId: calId,
                    summary: summary,
                    start: start,
                    end: end,
                    allDay: allDay,
                    location: b["location"] as? String,
                    description: b["description"] as? String
                ))
            } else if path.hasPrefix("/calendar/events/") {
                let parts = path.split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
                // /calendar/events/{account}/{calendarId}/{eventId}[/rsvp]
                guard parts.count >= 5 else { throw LocalCalendarService.Failure.notFound }
                let acct = parts[2], calId = parts[3], eventId = parts[4]
                if parts.count >= 6 && parts[5] == "rsvp" && method == "POST" {
                    if isDemoMode {
                        let response = (body?["response"] as? String) ?? "accepted"
                        let scope = (body?["scope"] as? String) ?? "this"
                        _ = try demoDataSource.rsvpEvent(account: acct, calendarId: calId, id: eventId, response: response, scope: scope)
                    }
                } else if method == "DELETE" {
                    try await dataSource.deleteEvent(account: acct, calendarId: calId, id: eventId)
                } else {
                    _ = try await dataSource.updateEvent(account: acct, calendarId: calId, id: eventId, patch: body ?? [:])
                }
            } else if path == "/trello/cards", method == "POST" {
                let b = body ?? [:]
                let name = (b["name"] as? String) ?? "Untitled"
                let listId = (b["listId"] as? String) ?? ""
                _ = try await dataSource.createTrelloCard(name: name, listId: listId, desc: b["desc"] as? String, due: b["due"] as? String)
            } else if path.contains("/checkItem/"), path.hasPrefix("/trello/cards/") {
                let parts = path.split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
                // /trello/cards/{cardId}/checkItem/{itemId}
                if parts.count >= 5 {
                    try await dataSource.toggleTrelloCheckItem(
                        cardId: parts[2],
                        checkItemId: parts[4],
                        complete: body?["complete"] as? Bool == true
                    )
                }
            } else if path.hasPrefix("/trello/cards/") {
                let id = path.split(separator: "/").last.flatMap { String($0).removingPercentEncoding } ?? ""
                try await dataSource.updateTrelloCard(id: id, fields: body ?? [:])
            } else if path == "/timeblocks", method == "POST" {
                let b = body ?? [:]
                let summary = (b["summary"] as? String) ?? (b["cardName"] as? String) ?? "Time block"
                let start = DateParser.parse(b["start"] as? String) ?? .now
                let end = DateParser.parse(b["end"] as? String) ?? start.addingTimeInterval(3600)
                let acct = (b["account"] as? String) ?? writableCalendars.first?.account ?? "local"
                let created = try await dataSource.createEvent(CalendarEventInput(
                    account: acct,
                    calendarId: b["calendarId"] as? String,
                    summary: summary,
                    start: start,
                    end: end,
                    allDay: false
                ))
                let key = "event:\(created.account ?? acct):\(created.id)"
                let link = Timeblock(
                    eventKey: key,
                    cardId: (b["cardId"] as? String) ?? "",
                    cardName: b["cardName"] as? String,
                    completed: false,
                    reminderTitle: b["reminderTitle"] as? String,
                    source: ((b["cardId"] as? String)?.isEmpty == false) ? "trello" : "reminder",
                    reminderId: b["reminderId"] as? String,
                    eventId: created.id,
                    account: created.account ?? acct,
                    calendarId: created.calendarId,
                    summary: summary,
                    start: created.start,
                    end: created.end
                )
                dataSource.saveTimeblockLink(link)
            } else if path.hasPrefix("/timeblocks/") && path.hasSuffix("/complete") {
                let parts = path.split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
                if parts.count >= 3 {
                    let eventKey = parts[1]
                    if isDemoMode {
                        demoDataSource.markTimeblockCompleted(eventKey: eventKey)
                    } else {
                        if let link = localDataSource.listTimeblockLinks().first(where: { $0.eventKey == eventKey }),
                           !link.cardId.isEmpty {
                            try await localDataSource.updateTrelloCard(id: link.cardId, fields: ["dueComplete": true])
                        }
                        localDataSource.timeblocks.markCompleted(eventKey: eventKey)
                    }
                }
            } else if path == "/capture", method == "POST" {
                let text = (body?["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    _ = await createReminder(title: text, listId: NewItemDefaults.reminderList, due: nil)
                    return true
                }
            }
            if let success { show(success, undo: undo) }
            await refresh()
            return true
        } catch {
            show(error.localizedDescription, isError: true)
            return false
        }
    }

    // MARK: EventKit (Apple Reminders on-device)

    func startEventKit() async {
        if isDemoMode {
            askedForReminders = true
            usingEventKit = true
            localReminders = demoDataSource.fetchReminders()
            return
        }
        await enableEventKit(requestIfUndetermined: true)
    }

    @discardableResult
    func enableEventKit(requestIfUndetermined: Bool = true) async -> Bool {
        if isDemoMode {
            askedForReminders = true
            usingEventKit = true
            localReminders = demoDataSource.fetchReminders()
            return true
        }
        let granted = requestIfUndetermined ? await eventKit.requestAccess() : eventKit.isAuthorized
        askedForReminders = true
        guard granted else {
            usingEventKit = false
            SettingsSync.shared.dataLoaded()
            return false
        }
        usingEventKit = true
        if eventKitObserver == nil {
            eventKitObserver = eventKit.observeChanges { [weak self] in
                guard let self else { return }
                Task { await self.reloadEventKit() }
            }
        }
        await reloadEventKit()
        return true
    }

    func reloadEventKit(force: Bool = false) async {
        if isDemoMode {
            let found = demoDataSource.fetchReminders()
            SourceColors.lists = Dictionary((found.lists ?? []).compactMap { l in l.color.map { (l.id, $0) } },
                                            uniquingKeysWith: { first, _ in first })
            localReminders = found
            usingEventKit = true
            return
        }
        guard eventKit.isAuthorized else {
            usingEventKit = false
            return
        }
        let found = await eventKit.fetch(
            refreshSources: force,
            includeCompleted: showDone,
            recentCompletedDays: showDone ? nil : 7
        )
        SourceColors.lists = Dictionary((found?.lists ?? []).compactMap { l in l.color.map { (l.id, $0) } },
                                        uniquingKeysWith: { first, _ in first })
        // Publishing redraws the window, so skip it when nothing changed.
        if found != localReminders {
            localReminders = found
            WidgetBridge.reload()
        }
        SettingsSync.shared.dataLoaded()
    }

    @discardableResult
    func createReminder(title: String, listId: String?, due: Date?, allDay: Bool = false, notes: String? = nil,
                        recurrence: ReminderRecurrence? = nil) async -> Bool {
        if isDemoMode {
            _ = demoDataSource.createReminder(title: title, listId: listId, due: due, allDay: allDay, notes: notes, recurrence: recurrence)
            await reloadEventKit()
            show("Saved “\(title)”")
            return true
        }
        if usingEventKit {
            do {
                try eventKit.create(title: title, listId: listId, due: due, allDay: allDay, notes: notes,
                                    recurrence: recurrence)
                await reloadEventKit()
                show("Saved “\(title)”")
                return true
            } catch {
                show(error.localizedDescription, isError: true)
                return false
            }
        }
        var body: [String: Any] = ["title": title]
        if let listId, !listId.isEmpty { body["listId"] = listId }
        if let due { body["due"] = due.ISO8601Format(); body["allDay"] = allDay }
        if let notes, !notes.isEmpty { body["notes"] = notes }
        return await write("POST", "/reminders", body, success: "Saved “\(title)”")
    }

    @discardableResult
    func updateReminder(_ reminder: Reminder, title: String, listId: String?, due: Date?, allDay: Bool,
                        notes: String?, completed: Bool, recurrence: ReminderRecurrence? = nil) async -> Bool {
        if isDemoMode {
            demoDataSource.updateReminder(id: reminder.id, title: title, listId: listId, due: due,
                                          allDay: allDay, notes: notes, completed: completed, recurrence: recurrence)
            await reloadEventKit()
            show("Reminder updated")
            return true
        }
        guard usingEventKit else {
            show("Enable Apple Reminders access to edit reminders.", isError: true)
            return false
        }
        do {
            try eventKit.update(id: reminder.id, .from(reminder, title: title, listId: listId, due: due,
                                                       allDay: allDay, notes: notes, completed: completed,
                                                       recurrence: recurrence))
            await reloadEventKit()
            show("Reminder updated")
            return true
        } catch {
            show(error.localizedDescription, isError: true)
            return false
        }
    }

    @discardableResult
    func stopRepeating(_ reminder: Reminder) async -> Bool {
        if isDemoMode {
            demoDataSource.setReminderRecurrence(id: reminder.id, nil)
            await reloadEventKit()
            show("Stopped repeating “\(reminder.title ?? "reminder")”")
            return true
        }
        guard usingEventKit else {
            show("Enable Apple Reminders access to edit reminders.", isError: true)
            return false
        }
        let old = reminder.recurrence
        do {
            try eventKit.setRecurrence(id: reminder.id, nil)
            await reloadEventKit()
            let title = reminder.title ?? "reminder"
            if let old, !old.isComplex {
                show("Stopped repeating “\(title)”") {
                    do {
                        try self.eventKit.setRecurrence(id: reminder.id, old)
                        await self.reloadEventKit()
                    } catch {
                        self.show(error.localizedDescription, isError: true)
                    }
                }
            } else {
                show("Stopped repeating “\(title)”")
            }
            return true
        } catch {
            show(error.localizedDescription, isError: true)
            return false
        }
    }

    @discardableResult
    func deleteReminder(_ reminder: Reminder) async -> Bool {
        if isDemoMode {
            demoDataSource.deleteReminder(id: reminder.id)
            await reloadEventKit()
            show("Reminder deleted")
            return true
        }
        guard usingEventKit else {
            show("Enable Apple Reminders access to delete reminders.", isError: true)
            return false
        }
        do {
            try eventKit.delete(id: reminder.id)
            await reloadEventKit()
            show("Reminder deleted")
            return true
        } catch {
            show(error.localizedDescription, isError: true)
            return false
        }
    }

    @discardableResult
    func rescheduleReminder(_ reminder: Reminder, due: Date?, allDay: Bool) async -> Bool {
        if isDemoMode {
            let oldDue = DateParser.parse(reminder.due)
            let oldAllDay = reminder.allDay == true
            demoDataSource.rescheduleReminder(id: reminder.id, due: due, allDay: allDay)
            await reloadEventKit()
            show("Scheduled “\(reminder.title ?? "reminder")”") {
                await self.rescheduleReminder(reminder, due: oldDue, allDay: oldAllDay)
            }
            return true
        }
        guard usingEventKit else { return false }
        let oldDue = DateParser.parse(reminder.due)
        let oldAllDay = reminder.allDay == true
        do {
            try eventKit.reschedule(id: reminder.id, due: due, allDay: allDay)
            await reloadEventKit()
            show("Scheduled “\(reminder.title ?? "reminder")”") {
                await self.rescheduleReminder(reminder, due: oldDue, allDay: oldAllDay)
            }
            return true
        } catch {
            show(error.localizedDescription, isError: true)
            return false
        }
    }

    /// Toggles Lamp Focus (next 3 hours). Jumps to Today if it isn't currently visible.
    func toggleLampFocus() {
        lampFocus.toggle()
        if lampFocus && !days.contains(where: { Calendar.current.isDateInToday($0) }) {
            jump(to: .now)
        }
    }

    /// Count of open reminders and Trello cards that are overdue or due today.
    func openTodayTaskCount(now: Date = .now) -> Int {
        let cal = Calendar.current
        let endOfToday = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) ?? now
        var count = 0
        if !hidden.contains(.reminders) {
            count += reminders.filter { r in
                r.completed != true && DateParser.parse(r.due).map { $0 < endOfToday } == true
            }.count
        }
        if !hidden.contains(.trello) {
            count += cards.filter { c in
                c.dueComplete != true && DateParser.parse(c.due).map { $0 < endOfToday } == true
            }.count
        }
        return count
    }

    @discardableResult
    func toggleEventKitReminder(_ reminder: Reminder, to done: Bool) async -> Bool {
        let beforeOpen = done ? openTodayTaskCount() : 0
        if isDemoMode {
            demoDataSource.setReminderCompleted(id: reminder.id, completed: done)
            await reloadEventKit()
            if done && beforeOpen > 0 && openTodayTaskCount() == 0 {
                show("All clear for today — desk lamp resting.")
            } else {
                show("\(done ? "Completed" : "Reopened") “\(reminder.title ?? "reminder")”") {
                    await self.toggleEventKitReminder(reminder, to: !done)
                }
            }
            return true
        }
        do {
            try eventKit.setCompleted(id: reminder.id, completed: done)
            await reloadEventKit()
            if done && beforeOpen > 0 && openTodayTaskCount() == 0 {
                show("All clear for today — desk lamp resting.")
            } else if done && reminder.recurrence != nil {
                // Completing a recurring reminder spawns the next occurrence in EventKit, so omit Undo.
                show("Completed “\(reminder.title ?? "reminder")” · next scheduled")
            } else {
                show("\(done ? "Completed" : "Reopened") “\(reminder.title ?? "reminder")”") {
                    await self.toggleEventKitReminder(reminder, to: !done)
                }
            }
            return true
        } catch {
            show(error.localizedDescription, isError: true)
            return false
        }
    }

    func toggle(_ task: TaskItem) async {
        let done = !task.checked
        if case .reminder(let r) = task, usingEventKit {
            await toggleEventKitReminder(r, to: done)
            return
        }
        let beforeOpen = done ? openTodayTaskCount() : 0
        let path: String, key: String
        switch task {
        case .reminder(let r): path = "/reminders/\(API.escape(r.id))"; key = "completed"
        case .card(let c): path = "/trello/cards/\(API.escape(c.id))"; key = "dueComplete"
        }
        let ok = await write("PATCH", path, [key: done], success: "\(done ? "Completed" : "Reopened") “\(task.title)”") {
            await self.write("PATCH", path, [key: !done])
        }
        if ok && done && beforeOpen > 0 && openTodayTaskCount() == 0 {
            show("All clear for today — desk lamp resting.")
        }
    }

    func eventPath(_ e: Event) -> String {
        "/calendar/events/\(API.escape(e.account ?? "personal"))/\(API.escape(e.calendarId ?? "primary"))/\(API.escape(e.id))"
    }

    func move(_ event: Event, start: Date, end: Date, verb: String = "Moved") async {
        func body(_ s: Date, _ e: Date) -> [String: Any] {
            var b: [String: Any] = ["start": s.ISO8601Format(), "end": e.ISO8601Format(), "allDay": false,
                                    "eventType": event.eventType ?? "default"]
            if event.isOOO, let p = event.outOfOfficeProperties {
                b["outOfOfficeProperties"] = ["autoDeclineMode": p.autoDeclineMode ?? "declineAllConflictingInvitations",
                                              "declineMessage": p.declineMessage ?? ""]
            }
            return b
        }
        guard let oldStart = event.startDate, let oldEnd = event.endDate else { return }
        // Show the new time at once; the reload after the write confirms it.
        if let i = data.calendar?.events?.firstIndex(where: {
            $0.id == event.id && $0.account == event.account && $0.calendarId == event.calendarId
        }) {
            data.calendar?.events?[i].start = start.ISO8601Format()
            data.calendar?.events?[i].end = end.ISO8601Format()
        }
        let path = eventPath(event)
        let back: () async -> Void = {
            self.undoMove = nil
            await self.write("PATCH", path, body(oldStart, oldEnd))
        }
        let ok = await write("PATCH", path, body(start, end), success: "\(verb) “\(event.summary ?? "event")”", undo: back)
        if ok { undoMove = back }
        if !ok {
            overviewETag = nil
            await refresh()
        }
    }

    /// A task from the queue dropped on a day (and optionally a time).
    func drop(_ id: String, at date: Date, timed: Bool) {
        if let card = cards.first(where: { "trello:" + $0.id == id }) {
            // Dropped on a day, a card keeps its time, or gets 5 PM.
            let current = DateParser.parse(card.due).map { Calendar.current.dateComponents([.hour, .minute], from: $0) }
            let when = timed ? date : Calendar.current.date(bySettingHour: current?.hour ?? 17, minute: current?.minute ?? 0, second: 0, of: date)!
            let path = "/trello/cards/\(API.escape(card.id))"
            let old: Any = card.due ?? NSNull()
            Task {
                await write("PATCH", path, ["due": when.ISO8601Format()], success: "Scheduled “\(card.name ?? "card")”") {
                    await self.write("PATCH", path, ["due": old])
                }
            }
        } else if let reminder = reminders.first(where: { "reminder:" + $0.id == id }) {
            if usingEventKit {
                let target = timed ? date : Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: date)!
                Task { await self.rescheduleReminder(reminder, due: target, allDay: !timed) }
            } else {
                // The server can't change a live reminder's date, so offer to block time for it.
                let start = timed ? date : Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: date)!
                editor = .capture(.event, title: reminder.title ?? "", start: start)
            }
        }
    }

    // MARK: Rescheduling

    /// Reminders can only be moved through Apple Reminders on this device.
    func canReschedule(_ task: TaskItem) -> Bool {
        if case .reminder = task { return usingEventKit }
        return true
    }

    /// The task's time of day on another date. A card without a time gets 5 PM.
    private func moment(for task: TaskItem, on day: Date) -> Date {
        let cal = Calendar.current
        let old = task.allDay ? nil : task.due
        let hour = old.map { cal.component(.hour, from: $0) } ?? (task.allDay ? 9 : 17)
        return cal.date(bySettingHour: hour, minute: old.map { cal.component(.minute, from: $0) } ?? 0, second: 0, of: day)!
    }

    /// Moves a reminder or card to a day that many from today.
    func push(_ task: TaskItem, daysFromToday days: Int) async {
        let day = Calendar.current.date(byAdding: .day, value: days, to: .now)!
        let when = moment(for: task, on: day)
        switch task {
        case .reminder(let r):
            await rescheduleReminder(r, due: when, allDay: r.allDay == true)
        case .card(let c):
            let path = "/trello/cards/\(API.escape(c.id))"
            let old: Any = c.due ?? NSNull()
            await write("PATCH", path, ["due": when.ISO8601Format()],
                        success: "Due \(when.formatted(.dateTime.weekday(.wide))): “\(c.name ?? "card")”") {
                await self.write("PATCH", path, ["due": old])
            }
        }
    }

    /// The queue: open reminders and cards for the picked source, list or board, filtered by what was typed.
    func queue(matching search: String) -> [TaskItem] {
        let q = search.lowercased()
        func matches(_ parts: String?...) -> Bool { q.isEmpty || parts.compactMap { $0 }.joined(separator: " ").lowercased().contains(q) }
        var out: [TaskItem] = []
        if railSource != .trello && !scope.hasPrefix("board:") && !scope.hasPrefix("list:") {
            out += reminders.filter {
                (!scope.hasPrefix("rem:") || scope == "rem:" + ($0.listId ?? "")) && matches($0.title, $0.listTitle, $0.notes)
            }.map(TaskItem.reminder)
        }
        if railSource != .reminders && !scope.hasPrefix("rem:") {
            out += cards.filter { c in
                if scope.hasPrefix("board:") && scope != "board:" + (c.boardId ?? "") { return false }
                if scope.hasPrefix("list:") && scope != "list:" + (c.listId ?? "") { return false }
                // Reference and template lists only show when picked or when showing done.
                if !scope.hasPrefix("list:") && !showDone && c.due == nil
                    && (c.listName ?? "").range(of: referenceList, options: [.regularExpression, .caseInsensitive]) != nil { return false }
                return matches(c.name, c.boardName, c.listName, c.desc)
            }.map(TaskItem.card)
        }
        return showDone ? out : out.filter { !$0.done }
    }

    func moveToToday(_ tasks: [TaskItem]) async {
        var moved: [TaskItem] = []
        var failure: Error?
        for task in tasks {
            do {
                try await setDue(task, to: moment(for: task, on: .now))
                moved.append(task)
            } catch {
                failure = error
            }
        }
        await reloadAfterBatch()
        if let failure {
            if failure is NeedsSignIn { needsSignIn = true }
        }
        guard !moved.isEmpty else {
            if let failure { show(failure.localizedDescription, isError: true) }
            return
        }
        let count = "\(moved.count) task\(moved.count == 1 ? "" : "s")"
        let missed = tasks.count - moved.count
        show("Moved \(count) to today" + (missed > 0 ? " · \(missed) failed" : ""), isError: missed > 0) {
            var stuck = 0
            for task in moved {
                do { try await self.setDue(task, to: task.due) } catch { stuck += 1 }
            }
            await self.reloadAfterBatch()
            if stuck > 0 { self.show("Couldn’t move back \(stuck) of \(count)", isError: true) }
        }
    }

    /// One change without a reload or a toast, for moving many at once.
    private func setDue(_ task: TaskItem, to date: Date?) async throws {
        switch task {
        case .reminder(let r):
            if isDemoMode {
                demoDataSource.rescheduleReminder(id: r.id, due: date, allDay: r.allDay == true)
            } else {
                try eventKit.reschedule(id: r.id, due: date, allDay: r.allDay == true)
            }
        case .card(let c):
            if isLocalMode {
                try await dataSource.updateTrelloCard(id: c.id, fields: ["due": date?.ISO8601Format() ?? NSNull()])
            } else {
                lastWrite = .now
                _ = try await deliver("PATCH", "/trello/cards/\(API.escape(c.id))",
                                      ["due": date?.ISO8601Format() ?? NSNull()])
            }
        }
    }

    private func reloadAfterBatch() async {
        overviewETag = nil
        if usingEventKit { await reloadEventKit() }
        await refresh()
    }

    // MARK: Deleting

    @discardableResult
    func deleteEvent(_ event: Event, scope: EventDeleteScope = .thisEvent) async -> Bool {
        let successMsg = scope == .allEvents ? "Series deleted" : "Event deleted"
        if isLocalMode {
            do {
                try await dataSource.deleteEvent(
                    account: event.account ?? "local",
                    calendarId: event.calendarId ?? "primary",
                    id: event.id,
                    scope: scope,
                    seriesEventId: event.seriesEventID
                )
                show(successMsg)
                await refresh()
                return true
            } catch {
                show(error.localizedDescription, isError: true)
                return false
            }
        }
        if event.account == ICloudCalendars.account {
            do {
                try iCloud.delete(event.id, scope: scope)
                reloadICloud()
                show(successMsg)
                return true
            } catch {
                show(error.localizedDescription, isError: true)
                reloadICloud()
                return false
            }
        }
        let targetId = scope == .allEvents ? (event.seriesEventID ?? event.id) : event.id
        let path = "/calendar/events/\(API.escape(event.account ?? "personal"))/\(API.escape(event.calendarId ?? "primary"))/\(API.escape(targetId))"
        return await write("DELETE", path, success: successMsg)
    }

    func confirmDelete(_ pending: PendingDelete) async {
        switch pending {
        case .event(let e): _ = await deleteEvent(e, scope: .thisEvent)
        case .task(.reminder(let r)): await deleteReminder(r)
        case .task(.card(let c)): await write("PATCH", "/trello/cards/\(API.escape(c.id))", ["closed": true], success: "Card archived")
        }
    }
}
