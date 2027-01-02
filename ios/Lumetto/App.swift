import AppIntents
import BackgroundTasks
import Combine
import SwiftUI

@main
struct LumettoApp: App {
    @StateObject private var store: Store
    @StateObject private var mobile: Mobile
    @Environment(\.scenePhase) private var scenePhase
    private let shared: Store
    /// Also listed in support/App-Info.plist.
    private static let refreshTask = "app.lumetto.client.refresh"

    init() {
        let store = Store()
        _store = StateObject(wrappedValue: store)
        _mobile = StateObject(wrappedValue: Mobile(store: store))
        shared = store
        Alerts.shared.openLink = { UIApplication.shared.open($0) }
        Alerts.shared.attach(store, requestAuthorization: false)
        // Shortcuts work with the same Store, so there is only ever one queue of waiting changes.
        AppDependencyManager.shared.add(dependency: store)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(mobile)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Quick Capture…") {
                    mobile.route = .capture(.quick, day: mobile.day)
                }
                .keyboardShortcut("n", modifiers: [.command])
            }
            CommandMenu("Calendar") {
                Button("Today") {
                    mobile.select(.now)
                }
                .keyboardShortcut("t", modifiers: [.command])
                Button("Previous Day") {
                    mobile.step(days: -1)
                }
                .keyboardShortcut("[", modifiers: [.command])
                Button("Next Day") {
                    mobile.step(days: 1)
                }
                .keyboardShortcut("]", modifiers: [.command])
                Divider()
                Button("Today Tab") { mobile.page = .today }.keyboardShortcut("1", modifiers: [.command])
                Button("Week Tab") { mobile.page = .week }.keyboardShortcut("2", modifiers: [.command])
                Button("Tasks Tab") { mobile.page = .tasks }.keyboardShortcut("3", modifiers: [.command])
                Button("Vault Tab") { mobile.page = .vault }.keyboardShortcut("4", modifiers: [.command])
                Button("Search") { mobile.page = .search }.keyboardShortcut("k", modifiers: [.command])
                Divider()
                Button(store.lampFocus ? "Turn Off Lamp Focus" : "Lamp Focus") {
                    withAnimation(.snappy) {
                        store.toggleLampFocus()
                        if store.lampFocus && !Calendar.current.isDateInToday(mobile.day) {
                            mobile.page = .today
                            mobile.select(.now)
                        }
                    }
                }
                .keyboardShortcut("l", modifiers: [.command])
                Button("Got Time?…") { mobile.route = .gotTime }.keyboardShortcut("g", modifiers: [.command, .shift])
                Button("Assistant") { mobile.route = .agent }.keyboardShortcut("j", modifiers: [.command])
                Button("Settings…") { mobile.route = .settings }.keyboardShortcut(",", modifiers: [.command])
                Divider()
                Button("Refresh") {
                    Task { await store.forceRefresh(showFeedback: true) }
                }
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(store.isRefreshing)

                Button("Force Refresh") {
                    Task { await store.forceRefresh(showFeedback: true) }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(store.isRefreshing)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { Self.askForRefresh() }
        }
        // Without push, this is how the phone hears of dismissals and changes while closed. iOS
        // decides when it runs.
        .backgroundTask(.appRefresh(Self.refreshTask)) { await refreshInBackground() }
    }

    private static func askForRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTask)
        request.earliestBeginDate = .now + 15 * 60
        try? BGTaskScheduler.shared.submit(request)
    }

    @MainActor private func refreshInBackground() async {
        Self.askForRefresh()
        await shared.refresh()
        await shared.enableEventKit(requestIfUndetermined: false)
        await shared.runScheduledMirrorIfEnabled()
        await Alerts.shared.sync()
        await LiveMeeting.sync(shared, canStart: false)
    }
}

enum Page: Hashable { case today, week, tasks, vault, search }

/// Everything that can be shown in a sheet.
enum Route: Identifiable {
    case event(Event)
    case reminder(Reminder)
    case card(Card)
    case capture(CaptureKind, day: Date?)
    case mirror
    case settings
    case newEvent(Date)
    case findTime(TaskItem)
    case plan(PlanRequest)
    case gotTime
    case agent
    case paywall(ProFeature?)
    case changelog
    case whatsNew(ReleaseEntry)
    case importICS(ICSImportResult)

    var id: String {
        switch self {
        case .event(let e): "e" + e.key
        case .reminder(let r): "r" + r.id
        case .card(let c): "c" + c.id
        case .capture(let k, _): "new" + k.rawValue
        case .mirror: "mirror"
        case .settings: "settings"
        case .newEvent(let d): "at" + d.ISO8601Format()
        case .findTime(let t): "time" + t.id
        case .plan(let request): "plan" + request.title
        case .gotTime: "gotTime"
        case .agent: "agent"
        case .paywall(let f): "paywall:" + (f?.rawValue ?? "all")
        case .changelog: "changelog"
        case .whatsNew(let r): "whatsNew:\(r.build)"
        case .importICS(let result): "importICS:\(result.id.uuidString)"
        }
    }

    init(_ task: TaskItem) {
        switch task {
        case .reminder(let r): self = .reminder(r)
        case .card(let c): self = .card(c)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @ObservedObject private var entitlements = EntitlementStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var scheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.openURL) private var openURL
    @AppStorage("theme") private var theme = AppTheme.dark
    @AppStorage(OnboardingState.completedKey) private var onboardingCompleted = OnboardingState.initialCompleted()
    /// Whether there is another meeting today to show above the tab bar.
    @State private var hasNext = false
    private let minute = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    private var readyToLaunch: Bool { onboardingCompleted || store.isDemoMode }

    private var toastLift: CGFloat {
        if horizontalSizeClass == .regular { return hasNext ? 76 : 28 }
        if verticalSizeClass == .compact { return 72 }
        return hasNext ? 132 : 78
    }

    var body: some View {
        // Update thread-safe ThemeStore before drawing; dynamic UIColor resolves changes in place without .id(theme) teardown.
        ThemeStore.set(theme)
        return Group {
            if readyToLaunch {
                mainTabs
            } else {
                OnboardingView(isInitialSetup: true) {
                    WhatsNewState.markSeen()
                    onboardingCompleted = true
                }
            }
        }
        .environment(\.lumettoTheme, theme)
        .sheet(item: $entitlements.paywallFeature) { feature in
            PaywallSheet(highlightedFeature: feature)
        }
        // On the window rather than preferredColorScheme, which leaves an open sheet in the old
        // look and doesn't go back when the theme returns to Match System.
        .onChange(of: theme, initial: true) { _, theme in
            let style: UIUserInterfaceStyle = switch theme.scheme {
            case .dark: .dark
            case .light: .light
            default: .unspecified
            }
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                for window in scene.windows { window.overrideUserInterfaceStyle = style }
            }
        }
        .tint(theme.palette(dark: scheme == .dark).brass)
    }

    private var mainTabs: some View {
        nextUp(TabView(selection: $mobile.page) {
            Tab("Today", systemImage: "calendar.day.timeline.left", value: Page.today) { TodayView() }
            Tab("Week", systemImage: "calendar", value: Page.week) { WeekView() }
            Tab("Tasks", systemImage: "checklist", value: Page.tasks) { TasksView() }
            Tab("Vault", systemImage: "book.closed", value: Page.vault) { VaultTab() }
            Tab("Search", systemImage: "magnifyingglass", value: Page.search, role: .search) { SearchTab() }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabBarMinimizeBehavior(.onScrollDown))
        .onChange(of: store.data.calendar, initial: true) { checkNext() }
        .onChange(of: store.hidden) { checkNext() }
        .onChange(of: store.hiddenLists) { checkNext() }
        .onChange(of: store.iCloudEvents) { checkNext() }
        .onChange(of: store.hiddenEvents) { checkNext() }
        .onChange(of: store.showHidden) { checkNext() }
        .onReceive(minute) { _ in checkNext() }
        .sheet(item: $mobile.route) { RouteSheet(route: $0).toastOverlay() }
        .sheet(isPresented: $store.needsSignIn) {
            NavigationStack {
                SignInSheetContent {
                    store.needsSignIn = false
                    Task { await mobile.reload(force: true) }
                }
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Sign in")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { store.needsSignIn = false } }
                    // The way out when the address or token in Settings is wrong.
                    if API.credentials.server != nil || API.credentials.token != nil || API.credentials.hasCFAccessServiceToken {
                        ToolbarItem(placement: .primaryAction) {
                            Button("Use usual server") {
                                API.update { $0 = Credentials() }
                                store.needsSignIn = false
                                Task { await mobile.reload(force: true) }
                            }
                        }
                    }
                }
            }
        }
        .toastOverlay(lift: toastLift)
        .task {
            await store.enableEventKit(requestIfUndetermined: false)
            await Alerts.shared.plan()
        }
        .task {
            try? await Task.sleep(for: .milliseconds(500))
            if !store.isDemoMode && mobile.route == nil,
               let release = WhatsNewState.pendingRelease(isFreshInstall: false) {
                mobile.route = .whatsNew(release)
            }
        }
        .task(id: store.dataMode) { await store.followChanges(requestIfUndetermined: false) }
        // Widgets, controls, and opened .ics files.
        .onOpenURL { url in
            if url.isFileURL || ICalParser.isICSURL(url) {
                openICS(url)
            } else if let link = DeepLink(url) {
                open(link)
            }
        }
        .onDrop(of: ICSFileDropHelper.dropTypes, isTargeted: nil) { providers in
            ICSFileDropHelper.loadICSFromDrop(providers: providers) { outcome in
                handleICSOutcome(outcome)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AppInbox.arrived)) { _ in takeInbox() }
        .onAppear(perform: takeInbox)
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { checkNext(); Task { await mobile.becameActive() } }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: store.refreshCount)
    }

    private func takeInbox() {
        guard let action = AppInbox.pending else { return }
        AppInbox.pending = nil
        if action == .capture { open(.capture) }
    }

    private func openICS(_ url: URL) {
        do {
            let parsed = try ICalParser.parseImport(from: url)
            if parsed.events.isEmpty {
                handleICSOutcome(.failure(ICSImportError.noEvents(parsed.fileName)))
            } else {
                handleICSOutcome(.success(parsed))
            }
        } catch {
            handleICSOutcome(.failure(error))
        }
    }

    private func handleICSOutcome(_ outcome: Result<ICSImportResult, Error>) {
        switch outcome {
        case .success(let result):
            mobile.route = .importICS(result)
        case .failure(let error):
            store.show(error.localizedDescription, isError: true)
        }
    }

    private func open(_ link: DeepLink) {
        if case .join(let url) = link { return openURL(url) }
        // Something being written stays on screen.
        switch mobile.route {
        case .capture, .newEvent: return
        default: break
        }
        switch link {
        case .today: mobile.route = nil; mobile.page = .today; mobile.select(.now)
        case .tasks: mobile.route = nil; mobile.page = .tasks
        case .capture: mobile.route = .capture(.quick, day: nil)
        case .day(let date): mobile.route = nil; mobile.page = .today; mobile.select(date)
        case .event(let key):
            mobile.page = .today
            if let event = store.event(key: key) {
                if let start = event.startDate { mobile.select(start) }
                mobile.route = .event(event)
            }
        case .task(let id):
            mobile.page = .tasks
            if let task = mobile.tasks.first(where: { $0.id == id }) { mobile.route = Route(task) }
        case .join: break
        }
    }

    private func checkNext() {
        hasNext = store.nextMeeting(after: .now) != nil
        Task { await LiveMeeting.sync(store, canStart: scenePhase == .active) }
    }

    /// The bar takes no room when there is nothing to put in it (iOS 26.1 and later).
    @ViewBuilder private func nextUp(_ tabs: some View) -> some View {
        if #available(iOS 26.1, *) {
            tabs.tabViewBottomAccessory(isEnabled: hasNext) { NextUp() }
        } else {
            tabs.tabViewBottomAccessory { NextUp() }
        }
    }
}

struct RouteSheet: View {
    let route: Route
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile

    var body: some View {
        switch route {
        case .event(let e): EventSheet(event: e)
        case .reminder(let r): ReminderSheet(reminder: r)
        case .card(let c): CardSheet(card: c)
        case .capture(let kind, let day): CaptureSheet(kind: kind, day: day)
        case .mirror: MirrorSheet()
        case .settings: SettingsSheet()
        case .newEvent(let start): CaptureSheet(kind: .event, day: start, at: start)
        case .findTime(let task): FindTimeSheet(task: task)
        case .plan(let request): PlanSheet(request: request)
        case .gotTime: GotTimeSheet()
        case .agent: AgentSheet()
        case .paywall(let f): PaywallSheet(highlightedFeature: f)
        case .changelog:
            NavigationStack {
                ChangelogView(onShowWhatsNew: { mobile.route = .whatsNew($0) })
                    .navigationTitle("Changelog")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(role: .close) { mobile.route = nil }
                        }
                    }
            }
        case .whatsNew(let release):
            NavigationStack {
                WhatsNewView(
                    release: release,
                    onTryAction: { action in
                        WhatsNewState.markSeen(build: release.build)
                        mobile.route = nil
                        if action == "lampFocus" {
                            mobile.page = .today
                            if !Calendar.current.isDateInToday(mobile.day) {
                                mobile.select(.now)
                            }
                            if !store.lampFocus {
                                withAnimation(.snappy) { store.toggleLampFocus() }
                            }
                        }
                    },
                    onOpenChangelog: {
                        WhatsNewState.markSeen(build: release.build)
                        mobile.route = .changelog
                    },
                    onDismiss: {
                        WhatsNewState.markSeen(build: release.build)
                        mobile.route = nil
                    }
                )
                .navigationTitle("What’s New")
                .navigationBarTitleDisplayMode(.inline)
            }
        case .importICS(let result):
            ICSImportSheet(result: result) { importedDate in
                mobile.select(importedDate)
                mobile.page = .today
            }
        }
    }
}

/// The agent, over whatever was on screen. Closing it keeps the conversation.
struct AgentSheet: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var agent = AgentModel.shared

    var body: some View {
        NavigationStack {
            AgentView()
                .background(Color.canvas)
                .navigationTitle("Assistant")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .close) { dismiss() }
                    }
                    ToolbarItem(placement: .principal) { AgentModelMenu() }
                    ToolbarItem(placement: .primaryAction) {
                        Button("New chat", systemImage: "square.and.pencil") { agent.clear() }
                            .disabled(agent.messages.isEmpty)
                    }
                }
        }
        .onAppear { agent.day = mobile.day }
    }
}

/// The current or next meeting, above the tab bar.
struct NextUp: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @Environment(\.openURL) private var openURL

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = context.date
            if let event = store.nextMeeting(after: now), let start = event.startDate, let end = event.endDate {
                HStack(spacing: 10) {
                    Circle().fill(event.tint).frame(width: 9, height: 9)
                    Button { mobile.openEvent(event, regularWidth: false) } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            GlyphTitle(title: event.summary ?? "Untitled").font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(start <= now ? "Now · until \(end.clock) · \(event.accountBadgeLabel)" : "\(start.clock) · in \(countdown(start.timeIntervalSince(now))) · \(event.accountBadgeLabel)")
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if let url = event.meetingURL {
                        Button { openURL(url) } label: {
                            Label(event.meetingShortJoinLabel, systemImage: "video.fill")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .frame(minHeight: 32)
                                .background(Color.brass, in: Capsule())
                                .foregroundStyle(Color.canvas)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(event.meetingJoinLabel)
                    }
                }
                .padding(.horizontal, 16)
            } else {
                Text(store.data.calendar == nil ? "Loading…" : "No more meetings today")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        // Native translucent Liquid Glass surface so scrolled hours softly show beneath NextUp.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func countdown(_ seconds: TimeInterval) -> String {
        let m = max(1, Int(seconds / 60))
        return m < 60 ? "\(m) min" : "\(m / 60)h \(m % 60)m"
    }
}
