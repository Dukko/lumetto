import SwiftUI

extension AppTheme {
    /// Nil follows the phone.
    var scheme: ColorScheme? {
        switch self {
        case .dark, .midnight: .dark
        case .paper: .light
        case .system: nil
        }
    }
}

private func hourName(_ hour: Int) -> String {
    if hour < 0 { return "Current time" }
    if hour == 24 { return "Midnight" }
    return Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: .now)!
        .formatted(date: .omitted, time: .shortened)
}

struct SettingsSheet: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @Environment(\.dismiss) private var dismiss
    @AppStorage("theme") private var theme = AppTheme.dark
    @AppStorage("firstHour") private var firstHour = 6
    @AppStorage("lastHour") private var lastHour = 23
    @AppStorage("openHour") private var openHour = 7
    @AppStorage("defaultAccount") private var account = "personal"
    @AppStorage("defaultMinutes") private var minutes = 60
    @AppStorage("defaultReminderList") private var reminderList = ""
    @AppStorage("defaultWorkCalendar") private var workCalendar = ""
    @AppStorage("defaultPersonalCalendar") private var personalCalendar = ""
    @AppStorage("defaultTrelloList") private var trelloList = ""
    @AppStorage("autoFocusTime") private var autoFocusTime = true
    @State private var confirmSignOut = false
    @State private var showingOnboarding = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.lumettoTheme) private var activeTheme

    var body: some View {
        let _ = activeTheme
        NavigationStack {
            Form {
                Section("Appearance") {
                    Picker("Theme", selection: $theme) {
                        ForEach(AppTheme.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }
                Section("Day view hours") {
                    Picker("From", selection: $firstHour) {
                        ForEach(0..<lastHour, id: \.self) { Text(hourName($0)).tag($0) }
                    }
                    Picker("To", selection: $lastHour) {
                        ForEach((firstHour + 1)...24, id: \.self) { Text(hourName($0)).tag($0) }
                    }
                    Picker("Opens at", selection: $openHour) {
                        Text("Current time").tag(OpenHour.currentTime)
                        ForEach(0..<24, id: \.self) { Text(hourName($0)).tag($0) }
                    }
                }
                Section {
                    Picker("New events", selection: $account) {
                        if store.isLocalMode && !store.writableAccountGroups.isEmpty {
                            ForEach(store.writableAccountGroups) { group in
                                Text(group.title).tag(group.slug)
                            }
                        } else {
                            Text("Personal").tag("personal")
                            Text("Work").tag("work")
                        }
                    }
                    defaultCalendarPicker("Work calendar", selection: $workCalendar)
                    defaultCalendarPicker("Personal calendar", selection: $personalCalendar)
                    Picker("Event length", selection: $minutes) {
                        ForEach([15, 30, 45, 60, 90, 120], id: \.self) { Text("\($0) minutes").tag($0) }
                    }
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
                    Toggle("Auto “Focus Time” on work days", isOn: $autoFocusTime)
                } header: {
                    Text("New items & defaults")
                } footer: {
                    Text("When Organize schedules several time-consuming tasks on a work day, Lumetto adds a Focus Time block to your default Work calendar.")
                }
                AlertChoices()
                Section("Show") {
                    NavigationLink("Calendars") { CalendarChoices() }
                    NavigationLink { ListChoices() } label: { LabeledContent("Task lists", value: store.trelloListSummary ?? "") }
                    if !store.hiddenEvents.isEmpty {
                        NavigationLink("Hidden events") {
                            Form { HiddenEventRows() }.navigationTitle("Hidden events")
                        }
                    }
                    if !store.unplannableTasks.isEmpty {
                        NavigationLink("Excluded from auto-planning") {
                            Form { UnplannableTaskRows() }.navigationTitle("Excluded from auto-planning")
                        }
                    }
                    Toggle("Hide working locations", isOn: $store.hideWorkLocations)
                    Toggle("Completed tasks", isOn: $store.showDone)
                }
                Section {
                    Toggle("Show meeting titles when locked", isOn: $store.showTitlesWhenLocked)
                        .onChange(of: store.showTitlesWhenLocked) { _, enabled in
                            Task { await LiveMeeting.updatePrivacy(showTitles: enabled) }
                        }
                } header: {
                    Text("CarPlay & Lock Screen")
                } footer: {
                    Text("Displays meeting titles on CarPlay and Lock Screen widgets and Live Activities without unlocking your device.")
                }
                Section {
                    NavigationLink("Sync") { SyncChoices() }
                    NavigationLink("Connections & Pro") { ConnectionsForm().navigationTitle("Connections") }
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
                }
                #endif
                if !store.isLocalMode {
                    ServerSettings {
                        store.overviewETag = nil
                        Task { await mobile.reload(force: true) }
                    }
                    Section {
                        Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { confirmSignOut = true }
                    }
                }
                Section("About") {
                    Button("Run Setup Assistant", systemImage: "sparkles.rectangle.stack") {
                        showingOnboarding = true
                    }
                    Link("Support", destination: EntitlementStore.supportURL)
                    Link("Privacy Policy", destination: EntitlementStore.privacyPolicyURL)
                    Link("Terms of Use", destination: EntitlementStore.termsOfUseURL)
                    NavigationLink {
                        ChangelogView(onShowWhatsNew: { release in
                            dismiss()
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(250))
                                mobile.route = .whatsNew(release)
                            }
                        })
                        .navigationTitle("Changelog")
                        .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        LabeledContent("Version", value: Bundle.main.lumettoVersionDisplay)
                    }
                }
            }
            // An open sheet doesn't pick up the new accent from the view under it.
            .tint(theme.palette(dark: scheme == .dark).brass)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
            .sheet(isPresented: $showingOnboarding) {
                OnboardingView(isInitialSetup: false) { showingOnboarding = false }
            }
            .confirmationDialog("Sign out of Lumetto on this phone?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) {
                    dismiss()
                    Task { await mobile.signOut() }
                }
            } message: {
                if !store.pending.isEmpty { Text("Changes still waiting to send will be lost.") }
            }
        }
    }

    private func defaultCalendarPicker(_ label: String, selection: Binding<String>) -> some View {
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

private struct SyncChoices: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var sync = SettingsSync.shared
    @ObservedObject private var cloud = CloudKitSyncManager.shared

    var body: some View {
        Form {
            if store.isLocalMode {
                Section("iCloud Private Sync") {
                    LabeledContent("Container", value: CloudKitSyncManager.containerIdentifier)
                    LabeledContent("Status", value: cloudStatusText)
                    Button("Sync now") { Task { await sync.sync() } }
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
                     ? "Synced privately through your iCloud account. Switched off, this device keeps its own."
                     : "Switched off, this device keeps its own. The switches apply to this device only.")
            }
        }
        .navigationTitle("Sync")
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

/// A switch for a whole account or service.
private struct SourceToggle: View {
    let name: String, source: Source
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile

    var body: some View {
        Toggle(name, isOn: Binding(get: { !store.hidden.contains(source) }, set: { mobile.show(source, $0) }))
            .fontWeight(.semibold)
    }
}

/// A switch for one calendar or list inside it, greyed out while the whole source is off.
private struct ShownToggle: View {
    let key: String, name: String
    var source: Source?
    @EnvironmentObject var store: Store

    var body: some View {
        Toggle(name, isOn: Binding(get: { store.isShown(key) }, set: { store.setShown(key, $0) }))
            .padding(.leading)
            .disabled(source.map(store.hidden.contains) ?? false)
    }
}

private struct CalendarChoices: View {
    enum ActiveSheet: Identifiable {
        case subscribe
        case newCalendar
        case edit(CalendarInfo)

        var id: String {
            switch self {
            case .subscribe: "subscribe"
            case .newCalendar: "newCalendar"
            case .edit(let cal): "edit:\(cal.account):\(cal.id)"
            }
        }
    }

    @EnvironmentObject var store: Store
    @State private var activeSheet: ActiveSheet?
    @State private var pendingDelete: CalendarInfo?
    @State private var errorMessage: String?

    var body: some View {
        Form {
            if store.isLocalMode {
                let groups = store.accountGroups.filter { $0.slug != SubscribedCalendar.accountSlug }
                if groups.isEmpty {
                    Section {
                        Text("No calendars loaded yet.").foregroundStyle(.secondary)
                        Button("Connect Apple Calendars") {
                            Task { await store.startLocalCalendars(requestIfUndetermined: true) }
                        }
                    }
                } else {
                    ForEach(groups) { group in
                        Section(group.title) {
                            Toggle(group.title, isOn: Binding(
                                get: { !store.hiddenAccounts.contains(group.slug) },
                                set: { on in
                                    if on { store.hiddenAccounts.remove(group.slug) } else { store.hiddenAccounts.insert(group.slug) }
                                }
                            ))
                            .fontWeight(.semibold)
                            ForEach(group.calendars) { calendar in
                                localCalendarRow(calendar, groupSlug: group.slug)
                            }
                        }
                    }
                }
            } else {
                account("Work", "work", .work)
                account("Personal", "personal", .personal)
                iCloud
            }

            subscribedSection

            if let errorMessage {
                Section {
                    Text(errorMessage).foregroundStyle(Color.danger)
                }
            }
        }
        .navigationTitle("Calendars")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Subscribe to iCal…", systemImage: "link.badge.plus") {
                        activeSheet = .subscribe
                    }
                    if !store.writableCalendarSources().isEmpty || !store.manageableGoogleAccounts().isEmpty {
                        Button("New Calendar…", systemImage: "calendar.badge.plus") {
                            activeSheet = .newCalendar
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add calendar")
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .subscribe: SubscribeCalendarSheet()
            case .newCalendar: NewCalendarSheet()
            case .edit(let cal): EditCalendarSheet(calendar: cal)
            }
        }
        .confirmationDialog(
            pendingDelete.map {
                if $0.isLumettoSubscription { return "Remove “\($0.name)”?" }
                if $0.isGoogleManaged { return "Unsubscribe from “\($0.name)”?" }
                return "Delete “\($0.name)”?"
            } ?? "",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: pendingDelete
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
                        errorMessage = error.localizedDescription
                    }
                }
            }
        } message: { cal in
            Text(cal.isLumettoSubscription
                 ? "Lumetto will stop syncing this feed and remove its cached events from this device."
                 : (cal.isGoogleManaged
                    ? "Removes this calendar from your Google Calendar list. To permanently delete an owned calendar, open Edit Calendar."
                    : "All events in this calendar will be permanently deleted from its account."))
        }
        .task { await store.loadCalendars() }
    }

    @ViewBuilder private func mutedBadge(for calendar: CalendarInfo) -> some View {
        if store.isCalendarVisible(calendar) && store.isCalendarMuted(calendar) {
            Image(systemName: "bell.slash")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Notifications muted")
        }
    }

    private func muteMenuButton(for calendar: CalendarInfo) -> some View {
        let muted = store.isCalendarMuted(calendar)
        return Button(
            muted ? "Enable Notifications" : "Mute Notifications",
            systemImage: muted ? "bell" : "bell.slash"
        ) {
            store.setNotificationsEnabled(muted, for: calendar)
            Task { await Alerts.shared.plan() }
        }
    }

    @ViewBuilder private func localCalendarRow(_ calendar: CalendarInfo, groupSlug: String) -> some View {
        let row = HStack {
            VStack(alignment: .leading, spacing: 2) {
                ShownToggle(key: Store.calendarKey(calendar.account, calendar.id), name: calendar.name)
                    .tint(store.color(account: calendar.account, calendar: calendar.id))
                    .disabled(store.hiddenAccounts.contains(groupSlug))
                if calendar.isImmutable == true || calendar.writable == false {
                    Text(calendar.isSubscribed == true ? "Subscribed · Read-only" : "Read-only")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.leading)
                }
            }
            mutedBadge(for: calendar)
            CalendarColorPicker(account: calendar.account, calendar: calendar)
        }
        if calendar.canManageInLumetto {
            row
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button("Delete", role: .destructive) { pendingDelete = calendar }
                    Button("Edit") { activeSheet = .edit(calendar) }.tint(.blue)
                }
                .contextMenu {
                    if store.isCalendarVisible(calendar) {
                        muteMenuButton(for: calendar)
                        Divider()
                    }
                    Button("Edit Calendar…", systemImage: "pencil") { activeSheet = .edit(calendar) }
                    Button("Delete Calendar…", systemImage: "trash", role: .destructive) { pendingDelete = calendar }
                }
        } else {
            row
                .contextMenu {
                    if store.isCalendarVisible(calendar) {
                        muteMenuButton(for: calendar)
                    }
                }
        }
    }

    private var subscribedSection: some View {
        let subs = store.allSubscribedCalendars
        return Section {
            if !subs.isEmpty {
                ForEach(subs) { cal in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            ShownToggle(key: Store.calendarKey(cal.account, cal.id), name: cal.name)
                                .tint(store.color(account: cal.account, calendar: cal.id))
                            if let err = cal.lastError, !err.isEmpty {
                                Text(err)
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                                    .padding(.leading)
                                    .lineLimit(2)
                            } else if let host = cal.subscriptionURL.flatMap({ URL(string: $0)?.host }) {
                                Text(host)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .padding(.leading)
                            }
                        }
                        mutedBadge(for: cal)
                        CalendarColorPicker(account: cal.account, calendar: cal)
                        Button {
                            activeSheet = .edit(cal)
                        } label: {
                            Image(systemName: "info.circle")
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Edit \(cal.name)")
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("Delete", role: .destructive) { pendingDelete = cal }
                        Button("Edit") { activeSheet = .edit(cal) }.tint(.blue)
                    }
                    .contextMenu {
                        if store.isCalendarVisible(cal) {
                            muteMenuButton(for: cal)
                            Divider()
                        }
                        Button("Edit Subscription…", systemImage: "pencil") { activeSheet = .edit(cal) }
                        Button("Refresh Subscriptions", systemImage: "arrow.triangle.2.circlepath") {
                            Task { await store.refreshSubscribedCalendars() }
                        }
                        Button("Delete Subscription…", systemImage: "trash", role: .destructive) { pendingDelete = cal }
                    }
                }
                Button("Refresh Subscriptions", systemImage: "arrow.triangle.2.circlepath") {
                    Task { await store.refreshSubscribedCalendars() }
                }
            }
            Button("Subscribe to iCal URL…", systemImage: "link.badge.plus") {
                activeSheet = .subscribe
            }
        } header: {
            Text("Subscribed Calendars")
        } footer: {
            if subs.isEmpty {
                Text("Subscribe to any public or private https:// or webcal:// (.ics) feed.")
            }
        }
    }

    private var iCloud: some View {
        Section {
            Toggle("iCloud", isOn: Binding(get: { store.useICloud },
                                           set: { on in Task { await store.setUseICloud(on) } }))
                .fontWeight(.semibold)
            ForEach(store.iCloudCalendars) { calendar in
                HStack {
                    ShownToggle(key: Store.calendarKey(calendar.account, calendar.id), name: calendar.name)
                        .tint(store.color(account: calendar.account, calendar: calendar.id))
                    mutedBadge(for: calendar)
                    CalendarColorPicker(account: calendar.account, calendar: calendar)
                }
                .contextMenu {
                    if store.isCalendarVisible(calendar) {
                        muteMenuButton(for: calendar)
                    }
                }
            }
        } footer: {
            Text(store.useICloud && store.iCloudCalendars.isEmpty
                 ? "No iCloud calendars found. Check Calendar access for Lumetto in the Settings app."
                 : "Read from this device. Each calendar starts off.")
        }
    }

    private func account(_ name: String, _ account: String, _ source: Source) -> some View {
        let mine = store.calendars.filter { $0.account == account }
        return Section {
            SourceToggle(name: name, source: source)
            ForEach(mine) { calendar in
                HStack {
                    ShownToggle(key: Store.calendarKey(account, calendar.id), name: calendar.name, source: source)
                        .tint(store.color(account: account, calendar: calendar.id))
                    mutedBadge(for: calendar)
                    CalendarColorPicker(account: account, calendar: calendar)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if calendar.canUnsubscribeInGoogle {
                        Button("Remove", role: .destructive) { pendingDelete = calendar }
                    }
                    Button("Edit") { activeSheet = .edit(calendar) }.tint(.blue)
                }
                .contextMenu {
                    if store.isCalendarVisible(calendar) {
                        muteMenuButton(for: calendar)
                        Divider()
                    }
                    Button("Edit Calendar…", systemImage: "pencil") { activeSheet = .edit(calendar) }
                    if calendar.canUnsubscribeInGoogle {
                        Button("Unsubscribe…", systemImage: "trash", role: .destructive) { pendingDelete = calendar }
                    }
                }
            }
        } footer: {
            if mine.isEmpty { Text("Calendars haven't loaded.") }
        }
    }
}

/// The calendar's color from Google, unless another was picked.
private struct CalendarColorPicker: View {
    let account: String, calendar: CalendarInfo
    @EnvironmentObject var store: Store

    var body: some View {
        let key = "\(account)/\(calendar.id)"
        ColorPicker("Color of \(calendar.name)", selection: Binding(
            get: { store.color(account: account, calendar: calendar.id) },
            set: { color in
                let rgb = color.resolve(in: EnvironmentValues())
                let byte = { (part: Float) in Int((min(max(part, 0), 1) * 255).rounded()) }
                let hex = String(format: "#%02x%02x%02x", byte(rgb.red), byte(rgb.green), byte(rgb.blue))
                let shown = store.calendarColors[key] ?? calendar.color?.lowercased()
                if hex != shown { store.calendarColors[key] = hex }
            }), supportsOpacity: false)
            .labelsHidden()
        if store.calendarColors[key] != nil {
            Button("Use original color", systemImage: "arrow.uturn.backward") { store.calendarColors[key] = nil }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
    }
}

private struct ListChoices: View {
    @EnvironmentObject var store: Store

    var body: some View {
        Form {
            Section {
                SourceToggle(name: "Reminders", source: .reminders)
                ForEach(store.lists) { ShownToggle(key: Store.reminderKey($0.id), name: $0.title, source: .reminders) }
            }
            Section { SourceToggle(name: "Trello", source: .trello) }
            ForEach(store.boards) { board in
                Section {
                    ForEach(board.lists ?? []) { ShownToggle(key: Store.trelloKey($0.id), name: $0.name, source: .trello) }
                } header: {
                    HStack {
                        Text(board.name)
                        Spacer()
                        Button(store.allShown(board) ? "None" : "All") { store.setShown(board, !store.allShown(board)) }
                            .font(.subheadline)
                            .disabled(store.hidden.contains(.trello))
                    }
                }
            }
        }
        .navigationTitle("Task lists")
    }
}
