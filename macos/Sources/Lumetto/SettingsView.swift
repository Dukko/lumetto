import SwiftUI

extension AppTheme {
    /// Nil follows macOS.
    var appearance: NSAppearance? {
        switch self {
        case .dark, .midnight: NSAppearance(named: .darkAqua)
        case .paper: NSAppearance(named: .aqua)
        case .system: nil
        }
    }
}

/// Stored settings and what they are before anyone changes them.
enum Prefs {
    typealias Number = (key: String, value: Int)
    static let theme = (key: "theme", value: AppTheme.dark)
    static let firstHour: Number = ("firstHour", 0)
    static let lastHour: Number = ("lastHour", 24)
    static let openHour: Number = ("openHour", 7)
    static let hourHeight: Number = ("hourHeight", 60)

    static func int(_ setting: Number) -> Int {
        UserDefaults.standard.object(forKey: setting.key) as? Int ?? setting.value
    }
}

private func hourName(_ hour: Int) -> String {
    if hour < 0 { return "Current time" }
    let midnight = Calendar.current.startOfDay(for: .now)
    if hour == 24 { return "Midnight (end of day)" }
    return Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: midnight)!
        .formatted(date: .omitted, time: .shortened)
}

/// Opens Settings on the Connections tab.
struct ConnectionsButton: View {
    let title: String
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button(title, systemImage: "link") {
            UserDefaults.standard.set("connections", forKey: "settingsTab")
            openSettings()
        }
    }
}

private enum SettingsTab: String, CaseIterable {
    // The raw values are stored in "settingsTab".
    case calendar, lists, appearance, new, alerts, sync, connections

    var title: String { self == .new ? "New Items" : rawValue.capitalized }

    var icon: String {
        switch self {
        case .calendar: "calendar"
        case .lists: "checklist"
        case .appearance: "paintpalette"
        case .new: "plus.circle"
        case .alerts: "bell"
        case .sync: "arrow.triangle.2.circlepath"
        case .connections: "link"
        }
    }
}

struct SettingsView: View {
    @AppStorage("settingsTab") private var tab = SettingsTab.calendar.rawValue

    var body: some View {
        TabView(selection: $tab) {
            ForEach(SettingsTab.allCases, id: \.rawValue) { item in
                Tab(item.title, systemImage: item.icon, value: item.rawValue) { page(item) }
            }
        }
        // Tabs that don't fit go into a ">>" menu that can't be clicked here, so the window
        // grows with the number of tabs.
        .frame(width: CGFloat(SettingsTab.allCases.count) * 90)
    }

    @ViewBuilder private func page(_ item: SettingsTab) -> some View {
        switch item {
        case .calendar: CalendarSettings()
        case .lists: ListSettings()
        case .appearance: AppearanceSettings()
        case .new: NewItemSettings()
        case .alerts: Form { AlertChoices() }.formStyle(.grouped).frame(height: 500)
        case .sync: SyncSettings()
        case .connections: ConnectionsForm().formStyle(.grouped).frame(height: 520)
        }
    }
}

private struct CalendarSettings: View {
    @EnvironmentObject var store: Store
    @AppStorage(Prefs.firstHour.key) private var firstHour = Prefs.firstHour.value
    @AppStorage(Prefs.lastHour.key) private var lastHour = Prefs.lastHour.value
    @AppStorage(Prefs.openHour.key) private var openHour = Prefs.openHour.value
    @StateObject private var showingNotes = Box<Int>(0)
    @StateObject private var replayRelease = Box<ReleaseEntry?>(nil)

    var body: some View {
        Form {
            Section("Hours shown") {
                Picker("From", selection: $firstHour) {
                    ForEach(0..<lastHour, id: \.self) { Text(hourName($0)).tag($0) }
                }
                Picker("To", selection: $lastHour) {
                    ForEach((firstHour + 1)...24, id: \.self) { Text(hourName($0)).tag($0) }
                }
                Picker("Scrolled to when opened", selection: $openHour) {
                    Text("Current time").tag(OpenHour.currentTime)
                    ForEach(0..<24, id: \.self) { Text(hourName($0)).tag($0) }
                }
            }
            Picker("Days shown", selection: Binding(get: { store.dayCount }, set: { store.setDayCount($0) })) {
                ForEach(1...14, id: \.self) { Text("\($0)").tag($0) }
            }
            Toggle("Hide working locations", isOn: $store.hideWorkLocations)
            Toggle("Show completed tasks", isOn: $store.showDone)
            Section("About") {
                Button("Run Setup Assistant…", systemImage: "sparkles.rectangle.stack") {
                    store.editor = .setupAssistant
                }
                Button {
                    showingNotes.value = 1
                } label: {
                    HStack {
                        Text("Version")
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(Bundle.main.lumettoVersionDisplay)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)
                .help("View Changelog")
            }
            #if DEBUG
            Section {
                Toggle("Screenshot Demo Mode", isOn: Binding(
                    get: { store.isDemoMode },
                    set: { store.setDemoMode($0) }
                ))
            } header: {
                Text("Developer")
            } footer: {
                Text("Shows sample calendars, tasks, and vault notes in memory without touching your real data.")
                    .foregroundStyle(.secondary)
            }
            #endif
        }
        .formStyle(.grouped)
        .sheet(isPresented: Binding(
            get: { showingNotes.value != 0 },
            set: { if !$0 { showingNotes.value = 0 } }
        )) {
            if showingNotes.value == 2, let rel = replayRelease.value {
                WhatsNewView(
                    release: rel,
                    onTryAction: { action in
                        WhatsNewState.markSeen(build: rel.build)
                        showingNotes.value = 0
                        if action == "lampFocus" && !store.lampFocus {
                            withAnimation(.snappy) { store.toggleLampFocus() }
                        }
                    },
                    onOpenChangelog: {
                        showingNotes.value = 1
                    },
                    onDismiss: {
                        WhatsNewState.markSeen(build: rel.build)
                        showingNotes.value = 0
                    }
                )
                .environmentObject(store)
                .frame(width: 480)
                .frame(minHeight: 360, maxHeight: 620)
            } else {
                ChangelogView(
                    onShowWhatsNew: { rel in
                        replayRelease.value = rel
                        showingNotes.value = 2
                    },
                    onClose: { showingNotes.value = 0 }
                )
                .environmentObject(store)
                .frame(width: 500, height: 540)
            }
        }
    }
}

private struct ListSettings: View {
    @EnvironmentObject var store: Store
    @StateObject private var sheet = Box<CalendarManagerView.ActiveSheet?>(nil)
    @StateObject private var pendingDelete = Box<CalendarInfo?>(nil)

    var body: some View {
        let subs = store.allSubscribedCalendars
        return Form {
            if store.isLocalMode {
                ForEach(store.accountGroups.filter { $0.slug != SubscribedCalendar.accountSlug }) { group in
                    Section(group.title) {
                        CalendarChoices(
                            account: group.slug,
                            pendingDelete: $pendingDelete.value,
                            onEdit: { sheet.value = .edit($0) }
                        )
                    }
                }
            } else {
                Section("Work calendars") {
                    CalendarChoices(
                        account: "work",
                        pendingDelete: $pendingDelete.value,
                        onEdit: { sheet.value = .edit($0) }
                    )
                }
                Section("Personal calendars") {
                    CalendarChoices(
                        account: "personal",
                        pendingDelete: $pendingDelete.value,
                        onEdit: { sheet.value = .edit($0) }
                    )
                }
                Section("iCloud calendars") {
                    ICloudToggle()
                    if store.useICloud { CalendarChoices(account: ICloudCalendars.account) }
                }
            }
            Section("Subscribed calendars (iCal)") {
                if !subs.isEmpty {
                    CalendarChoices(
                        account: SubscribedCalendar.accountSlug,
                        pendingDelete: $pendingDelete.value,
                        onEdit: { sheet.value = .edit($0) }
                    )
                }
                HStack {
                    Button("Subscribe to iCal / Google…", systemImage: "link.badge.plus") {
                        sheet.value = .subscribe
                    }
                    if !store.writableCalendarSources().isEmpty || !store.manageableGoogleAccounts().isEmpty {
                        Button("New Calendar…", systemImage: "calendar.badge.plus") {
                            sheet.value = .newCalendar
                        }
                    }
                    if !subs.isEmpty {
                        Button("Refresh", systemImage: "arrow.triangle.2.circlepath") {
                            Task { await store.refreshSubscribedCalendars() }
                        }
                    }
                }
            }
            Section("Apple Reminders") { ReminderChoices() }
            Section("Trello") { TrelloChoices() }
        }
        .formStyle(.grouped)
        .frame(height: 500)
        .sheet(item: $sheet.value) { item in
            switch item {
            case .subscribe: SubscribeCalendarView().environmentObject(store)
            case .newCalendar: NewCalendarView().environmentObject(store)
            case .edit(let cal): EditCalendarView(calendar: cal).environmentObject(store)
            }
        }
        .confirmationDialog(
            pendingDelete.value.map {
                if $0.isLumettoSubscription { return "Remove “\($0.name)”?" }
                if $0.isGoogleManaged { return "Unsubscribe from “\($0.name)”?" }
                return "Delete “\($0.name)”?"
            } ?? "",
            isPresented: Binding(get: { pendingDelete.value != nil }, set: { if !$0 { pendingDelete.value = nil } }),
            presenting: pendingDelete.value
        ) { cal in
            Button(cal.isLumettoSubscription ? "Delete Subscription" : (cal.isGoogleManaged ? "Unsubscribe" : "Delete Calendar"), role: .destructive) {
                Task {
                    do {
                        if cal.isLumettoSubscription {
                            await store.deleteSubscribedCalendar(id: cal.id)
                        } else if cal.isGoogleManaged {
                            try await store.deleteGoogleCalendar(calendar: cal, permanent: false)
                        } else {
                            try await store.deleteLocalCalendar(id: cal.id)
                        }
                    } catch {
                        store.show(error.localizedDescription, isError: true)
                    }
                }
            }
        } message: { cal in
            Text(cal.isLumettoSubscription
                 ? "Lumetto will stop syncing this feed and remove its cached events from this Mac."
                 : (cal.isGoogleManaged
                    ? "Removes this calendar from your Google Calendar list. To permanently delete an owned calendar, open Edit Calendar."
                    : "All events in this calendar will be permanently deleted from its account."))
        }
    }
}

private struct SyncSettings: View {
    @ObservedObject private var sync = SettingsSync.shared
    @ObservedObject private var cloud = CloudKitSyncManager.shared
    @EnvironmentObject var store: Store
    @StateObject private var confirmSignOut = Box(false)

    var body: some View {
        Form {
            if store.isLocalMode {
                Section("iCloud Private Sync") {
                    LabeledContent("Container", value: CloudKitSyncManager.containerIdentifier)
                    LabeledContent("Status", value: cloudStatusText)
                    Button("Sync Now") { Task { await sync.sync() } }
                }
            }
            Section {
                ForEach(SyncGroup.allCases) { group in
                    Toggle(group.title, isOn: Binding(get: { group.isOn }, set: { sync.setOn(group, $0) }))
                }
            } header: {
                Text("Keep the same on every device")
            } footer: {
                Text(store.isLocalMode
                     ? "Synced privately through your iCloud account. Switched off, this Mac keeps its own."
                     : "Switched off, this Mac keeps its own. The switches apply to this Mac only.")
                    .foregroundStyle(.secondary)
            }
            if !store.isLocalMode {
                Section {
                    Button("Sign Out & Clear Cache…", role: .destructive) { confirmSignOut.value = true }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Sign out of Lumetto on this Mac?", isPresented: $confirmSignOut.value) {
            Button("Sign Out", role: .destructive) { Task { await store.signOut() } }
        } message: {
            if !store.pending.isEmpty { Text("Changes still waiting to send will be lost.") }
        }
    }

    private var cloudStatusText: String {
        switch cloud.status {
        case .idle: "Ready"
        case .syncing: "Syncing…"
        case .synced(let date): "Synced \(date.formatted(date: .omitted, time: .shortened))"
        case .unavailable(let reason): reason
        case .error(let msg): msg
        }
    }
}

private struct AppearanceSettings: View {
    @AppStorage(Prefs.theme.key) private var theme = Prefs.theme.value
    @AppStorage(Prefs.hourHeight.key) private var hourHeight = Prefs.hourHeight.value
    @AppStorage("menuBarExtra") private var inMenuBar = true

    var body: some View {
        Form {
            Picker("Theme", selection: $theme) {
                ForEach(AppTheme.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("Hour height", selection: $hourHeight) {
                Text("Compact").tag(44)
                Text("Regular").tag(60)
                Text("Roomy").tag(84)
            }
            .pickerStyle(.segmented)
            Toggle("Show in the menu bar", isOn: $inMenuBar)
        }
        .formStyle(.grouped)
    }
}

private struct NewItemSettings: View {
    @EnvironmentObject var store: Store
    @AppStorage("defaultAccount") private var account = "personal"
    @AppStorage("defaultMinutes") private var minutes = 60
    @AppStorage("defaultReminderList") private var reminderList = ""
    @AppStorage("defaultWorkCalendar") private var workCalendar = ""
    @AppStorage("defaultPersonalCalendar") private var personalCalendar = ""
    @AppStorage("defaultTrelloList") private var trelloList = ""
    @AppStorage("autoFocusTime") private var autoFocusTime = true

    var body: some View {
        Form {
            Section {
                Picker("Calendar for new events", selection: $account) {
                    if store.isLocalMode && !store.writableAccountGroups.isEmpty {
                        ForEach(store.writableAccountGroups) { group in
                            Text(group.title).tag(group.slug)
                        }
                    } else {
                        Text("Personal").tag("personal")
                        Text("Work").tag("work")
                    }
                }
                calendarDefaultPicker("Default Work calendar", selection: $workCalendar)
                calendarDefaultPicker("Default Personal calendar", selection: $personalCalendar)
                Picker("Event length", selection: $minutes) {
                    ForEach([15, 30, 45, 60, 90, 120], id: \.self) { Text("\($0) minutes").tag($0) }
                }
            }
            Section {
                Picker("Reminder list", selection: $reminderList) {
                    Text("Default list").tag("")
                    ForEach(store.lists) { Text($0.title).tag($0.id) }
                }
                Picker("Trello list", selection: $trelloList) {
                    Text("First available list").tag("")
                    ForEach(store.boards) { board in
                        ForEach(board.lists ?? []) {
                            Text("\(board.name) — \($0.name)").tag($0.id)
                        }
                    }
                }
            }
            Section {
                Toggle("Auto-add “Focus Time” on work days", isOn: $autoFocusTime)
            } footer: {
                Text("When Organize schedules several time-consuming tasks on a work day, Lumetto adds a protected Focus Time block to your default Work calendar.")
                    .foregroundStyle(.secondary)
            }
            if !store.unplannableTasks.isEmpty {
                Section("Excluded from auto-planning") {
                    UnplannableTaskRows()
                }
            }
        }
        .formStyle(.grouped)
        .frame(height: 440)
    }

    private func calendarDefaultPicker(_ label: String, selection: Binding<String>) -> some View {
        let groups = Dictionary(grouping: store.writableCalendars) { $0.sourceTitle ?? $0.account.capitalized }
        let orderedKeys = groups.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        return Picker(label, selection: selection) {
            Text("Automatic").tag("")
            ForEach(orderedKeys, id: \.self) { groupName in
                if let mine = groups[groupName], !mine.isEmpty {
                    Section(groupName) {
                        ForEach(mine, id: \.self) { Text($0.name).tag("\($0.account)::\($0.id)") }
                    }
                }
            }
        }
    }
}

/// First-run / re-runnable macOS Setup Assistant (uses Box/@StateObject — no @State in SPM targets).
struct MacSetupAssistantView: View {
    static let completedKey = "lumetto.macOnboardingCompleted"

    let onClose: () -> Void
    @EnvironmentObject var store: Store
    @StateObject private var step = Box(0)
    @StateObject private var mode = Box(LumettoMode.current)
    @AppStorage("defaultWorkCalendar") private var workCalendar = ""
    @AppStorage("defaultPersonalCalendar") private var personalCalendar = ""
    @AppStorage("defaultReminderList") private var reminderList = ""
    @AppStorage("defaultTrelloList") private var trelloList = ""
    @AppStorage("autoFocusTime") private var autoFocusTime = true

    private let titles = ["Welcome", "Connections", "Defaults", "Ready"]

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    ForEach(0..<titles.count, id: \.self) { idx in
                        Capsule()
                            .fill(idx <= step.value ? Color.brass : Color.hairline)
                            .frame(height: 4)
                    }
                }
                Text(titles[step.value]).font(.title3.weight(.semibold))
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 10)

            Divider()

            Form {
                switch step.value {
                case 0: welcomeSection
                case 1: ConnectionsForm()
                case 2: defaultsSection
                default: readySection
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                if step.value > 0 {
                    Button("Back") { step.value -= 1 }
                } else {
                    Button("Skip") { finish() }
                }
                Spacer()
                if step.value < titles.count - 1 {
                    Button("Continue") {
                        if step.value == 0 {
                            store.dataMode = mode.value
                            Task { await store.refresh(force: true) }
                        } else if step.value == 1 {
                            Task { await store.refresh(force: true) }
                        }
                        step.value += 1
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Done") { finish() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
        }
        .frame(width: 540, height: 540)
        .onAppear { mode.value = store.dataMode }
    }

    @ViewBuilder private var welcomeSection: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "sun.horizon.fill").font(.largeTitle).foregroundStyle(Color.brass)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Welcome to Lumetto").font(.headline)
                    Text("Choose how Lumetto connects to your calendars, tasks, and notes.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
        Section("Mode") {
            Picker("Data source", selection: $mode.value) {
                Text("On-Device (Apple Calendar & Reminders)").tag(LumettoMode.local)
                Text("Self-Hosted Server").tag(LumettoMode.selfHosted)
            }
            .pickerStyle(.radioGroup)
        }
    }

    @ViewBuilder private var defaultsSection: some View {
        let groups = Dictionary(grouping: store.writableCalendars) { $0.sourceTitle ?? $0.account.capitalized }
        let orderedKeys = groups.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        Section("Default Calendars") {
            Picker("Work calendar", selection: $workCalendar) {
                Text("Automatic").tag("")
                ForEach(orderedKeys, id: \.self) { groupName in
                    if let mine = groups[groupName], !mine.isEmpty {
                        Section(groupName) {
                            ForEach(mine, id: \.self) { Text($0.name).tag("\($0.account)::\($0.id)") }
                        }
                    }
                }
            }
            Picker("Personal calendar", selection: $personalCalendar) {
                Text("Automatic").tag("")
                ForEach(orderedKeys, id: \.self) { groupName in
                    if let mine = groups[groupName], !mine.isEmpty {
                        Section(groupName) {
                            ForEach(mine, id: \.self) { Text($0.name).tag("\($0.account)::\($0.id)") }
                        }
                    }
                }
            }
        }
        Section("Default Task Lists") {
            Picker("Reminders list", selection: $reminderList) {
                Text("Default list").tag("")
                ForEach(store.lists) { Text($0.title).tag($0.id) }
            }
            Picker("Trello list", selection: $trelloList) {
                Text("First available list").tag("")
                ForEach(store.boards) { board in
                    ForEach(board.lists ?? []) {
                        Text("\(board.name) — \($0.name)").tag($0.id)
                    }
                }
            }
        }
        Section {
            Toggle("Auto-add “Focus Time” on work days", isOn: $autoFocusTime)
        } footer: {
            Text("When Organize schedules several time-consuming tasks on a work day, Lumetto protects that time with a Focus Time block on your default Work calendar.")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var readySection: some View {
        Section("Setup Summary") {
            LabeledContent("Mode", value: mode.value.title)
            LabeledContent("Work calendar", value: store.calendar(forKey: workCalendar)?.name ?? store.defaultCalendar(for: .work)?.name ?? "Automatic")
            LabeledContent("Personal calendar", value: store.calendar(forKey: personalCalendar)?.name ?? store.defaultCalendar(for: .personal)?.name ?? "Automatic")
            LabeledContent("Reminders list", value: store.lists.first(where: { $0.id == reminderList })?.title ?? "Default list")
            LabeledContent("Trello list", value: store.trelloListLabel(for: trelloList) ?? "First available")
            LabeledContent("Auto Focus Time", value: autoFocusTime ? "On" : "Off")
        }
    }

    private func finish() {
        store.dataMode = mode.value
        UserDefaults.standard.set(true, forKey: Self.completedKey)
        Task { await store.refresh(force: true) }
        onClose()
    }
}
