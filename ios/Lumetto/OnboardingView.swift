import EventKit
import SwiftUI
import UserNotifications

enum OnboardingState {
    static let completedKey = "lumetto.onboardingCompleted"

    /// Returning upgraders and Demo Mode skip onboarding automatically; fresh installs see it.
    static func initialCompleted() -> Bool {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: completedKey) != nil {
            return defaults.bool(forKey: completedKey)
        }
        return EKEventStore.authorizationStatus(for: .event) != .notDetermined
            || EKEventStore.authorizationStatus(for: .reminder) != .notDetermined
            || API.credentials.cookie != nil
            || API.credentials.token != nil
            || API.credentials.hasCFAccessServiceToken
            || DemoMode.isEnabled
    }
}

struct OnboardingView: View {
    let isInitialSetup: Bool
    let onComplete: () -> Void

    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @ObservedObject private var entitlements = EntitlementStore.shared
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var scheme

    @AppStorage("theme") private var theme = AppTheme.dark
    @AppStorage("openHour") private var openHour = 7
    @AppStorage(AlertSetting.lead) private var alertLead = 10
    @AppStorage("defaultWorkCalendar") private var defaultWorkCalendar = ""
    @AppStorage("defaultPersonalCalendar") private var defaultPersonalCalendar = ""
    @AppStorage("defaultReminderList") private var defaultReminderList = ""
    @AppStorage("defaultTrelloList") private var defaultTrelloList = ""
    @AppStorage("autoFocusTime") private var autoFocusTime = true

    @State private var step = 0
    @State private var selectedMode: LumettoMode = LumettoMode.current

    // Live permission states
    @State private var calendarStatus = EKEventStore.authorizationStatus(for: .event)
    @State private var reminderStatus = EKEventStore.authorizationStatus(for: .reminder)
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var requestingPermissions = false

    // Self-hosted server inputs & test state
    @State private var serverAddress = API.credentials.server ?? ""
    @State private var serverToken = ""
    @State private var cfClientId = API.credentials.cfAccessClientId ?? ""
    @State private var cfClientSecret = ""
    @State private var cfExpanded = API.credentials.hasCFAccessServiceToken
    @State private var serverTesting = false
    @State private var serverState: ServerConnectionState = .idle
    @State private var showingSignIn = false

    // Optional Local-First Trello setup
    @State private var trelloExpanded = false
    @State private var trelloKey = ""
    @State private var trelloToken = ""
    @State private var trelloMessage: String?

    private enum ServerConnectionState: Equatable {
        case idle
        case connected
        case needsSignIn
        case failed(String)
    }

    private let totalSteps = 5

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                progressHeader
                Divider().overlay(Color.hairline)

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        switch step {
                        case 0: modeStep
                        case 1: setupStep
                        case 2: defaultsStep
                        case 3: customizeStep
                        default: readyStep
                        }
                    }
                    .frame(maxWidth: 540, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 24)
                    .frame(maxWidth: .infinity)
                }

                Divider().overlay(Color.hairline)
                bottomBar
            }
            .background(Color.canvas)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isInitialSetup {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Skip") {
                            store.dataMode = selectedMode
                            finish()
                        }
                    }
                } else {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .close) { onComplete() }
                    }
                }
            }
        }
        .sheet(isPresented: $showingSignIn) {
            NavigationStack {
                SignInView {
                    showingSignIn = false
                    serverState = .connected
                }
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Sign in")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showingSignIn = false }
                    }
                }
            }
        }
        .onAppear {
            selectedMode = store.dataMode
            Task { await refreshStatuses() }
        }
        .task(id: step) {
            if step == 2 {
                await store.refresh(force: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { await refreshStatuses() }
        }
    }

    // MARK: - Chrome

    private var progressHeader: some View {
        HStack(spacing: 8) {
            ForEach(0..<totalSteps, id: \.self) { index in
                Capsule()
                    .fill(index <= step ? Color.brass : Color.hairline)
                    .frame(height: 4)
            }
        }
        .frame(maxWidth: 540)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(Color.surface)
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            if step > 0 {
                Button("Back") {
                    withAnimation(.snappy) { step -= 1 }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            Button {
                if step < totalSteps - 1 {
                    if step == 0 {
                        store.dataMode = selectedMode
                    }
                    withAnimation(.snappy) { step += 1 }
                } else {
                    finish()
                }
            } label: {
                Text(primaryButtonLabel)
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.brass)
            .controlSize(.large)
        }
        .frame(maxWidth: 540)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(Color.surface)
    }

    private var primaryButtonLabel: String {
        switch step {
        case 0, 1, 2: "Continue"
        case 3: "Review Setup"
        default: isInitialSetup ? "Open Lumetto" : "Done"
        }
    }

    // MARK: - Step 0: Choose Mode

    private var modeStep: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: "sun.horizon.fill")
                    .font(.largeTitle)
                    .foregroundStyle(Color.brass)
                Text("Welcome to Lumetto")
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(Color.parchment)
                Text("Your calendar, tasks, and meeting notes on one desk. Choose how you want Lumetto to run.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 12) {
                modeCard(
                    mode: .local,
                    icon: "iphone.and.arrow.forward",
                    title: "On-Device (Local-First)",
                    badge: "Recommended",
                    detail: "Reads Apple Calendar and Reminders directly from this device via EventKit. Syncs preferences privately through your own iCloud. No server or account required."
                )
                modeCard(
                    mode: .selfHosted,
                    icon: "server.rack",
                    title: "Self-Hosted Server",
                    badge: nil,
                    detail: "Connects to your own Docker Lumetto server for Google Calendar, Reminders, Trello boards, Vault notes, and AI."
                )
            }

            Text("You can switch modes anytime in Settings → Connections & Pro.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func modeCard(mode: LumettoMode, icon: String, title: String, badge: String?, detail: String) -> some View {
        let selected = selectedMode == mode
        return Button {
            withAnimation(.snappy) { selectedMode = mode }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: icon)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(selected ? Color.brass : .secondary)
                        .frame(width: 28)
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(Color.parchment)
                    if let badge {
                        Text(badge)
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .foregroundStyle(Color.canvas)
                            .background(Color.brass, in: Capsule())
                    }
                    Spacer(minLength: 0)
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selected ? Color.brass : Color.muted)
                }
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.brass.opacity(0.12) : Color.surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(selected ? Color.brass : Color.hairline, lineWidth: selected ? 1.5 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Step 1: Path-Specific Setup

    @ViewBuilder
    private var setupStep: some View {
        if selectedMode == .local {
            localSetupStep
        } else {
            selfHostedSetupStep
        }
    }

    private var hasUndeterminedLocalPermission: Bool {
        calendarStatus == .notDetermined || reminderStatus == .notDetermined || notificationStatus == .notDetermined
    }

    private var localSetupStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Connect your device")
                    .font(.title.weight(.bold))
                    .foregroundStyle(Color.parchment)
                Text("Allow what you want Lumetto to show. Everything stays on your device and in your private iCloud.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 12) {
                permissionCard(
                    icon: "calendar",
                    title: "Apple Calendars",
                    detail: "Shows iCloud, Google, Outlook, and Exchange calendars already configured in iOS Settings.",
                    status: calendarStatusLabel,
                    isGranted: calendarStatus == .fullAccess,
                    isDenied: calendarStatus == .denied || calendarStatus == .restricted
                ) {
                    Task {
                        await store.startLocalCalendars(requestIfUndetermined: true)
                        await refreshStatuses()
                    }
                }

                permissionCard(
                    icon: "checklist",
                    title: "Apple Reminders",
                    detail: "View, edit, check off, and schedule reminders directly on the timeline.",
                    status: reminderStatusLabel,
                    isGranted: reminderStatus == .fullAccess,
                    isDenied: reminderStatus == .denied || reminderStatus == .restricted
                ) {
                    Task {
                        await store.enableEventKit(requestIfUndetermined: true)
                        await refreshStatuses()
                    }
                }

                permissionCard(
                    icon: "bell.badge",
                    title: "Meeting & Task Alerts",
                    detail: "Notifies you before meetings start and when due tasks need attention.",
                    status: notificationStatusLabel,
                    isGranted: notificationStatus == .authorized || notificationStatus == .provisional || notificationStatus == .ephemeral,
                    isDenied: notificationStatus == .denied
                ) {
                    Task {
                        await Alerts.shared.requestAuthorization()
                        await refreshStatuses()
                    }
                }
            }

            if hasUndeterminedLocalPermission {
                Button {
                    Task { await allowAllRecommended() }
                } label: {
                    HStack {
                        if requestingPermissions { ProgressView().controlSize(.small) }
                        Text(requestingPermissions ? "Requesting…" : "Allow All Recommended")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(requestingPermissions)
            }

            Text("You can skip any permission and enable it later in iOS Settings.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            DisclosureGroup("Connect Trello now (optional)", isExpanded: $trelloExpanded) {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("Trello API key", text: $trelloKey)
                        .textFieldStyle(.plain)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(10)
                        .background(Color.canvas, in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.hairline, lineWidth: 1))

                    SecureField("Trello token", text: $trelloToken)
                        .textFieldStyle(.plain)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(10)
                        .background(Color.canvas, in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.hairline, lineWidth: 1))

                    HStack {
                        Button("Save to Keychain") {
                            saveTrello()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.brass)
                        .controlSize(.small)
                        .disabled(trelloKey.trimmingCharacters(in: .whitespaces).isEmpty && trelloToken.trimmingCharacters(in: .whitespaces).isEmpty)

                        Spacer()
                        Link("Get key & token", destination: URL(string: "https://trello.com/power-ups/admin")!)
                            .font(.caption)
                            .foregroundStyle(Color.brass)
                    }
                    if let trelloMessage {
                        Text(trelloMessage)
                            .font(.caption)
                            .foregroundStyle(Color.personal)
                    }
                }
                .padding(.top, 10)
            }
            .padding(14)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.hairline, lineWidth: 1))
        }
    }

    private var selfHostedSetupStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Connect your server")
                    .font(.title.weight(.bold))
                    .foregroundStyle(Color.parchment)
                Text("Enter the URL of your self-hosted Lumetto Docker server, then sign in or paste an API token.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Server address")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    TextField("Address", text: $serverAddress, prompt: Text(ServerAddress.usual.host() ?? "https://lumetto.example.com"))
                        .textFieldStyle(.plain)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(12)
                        .background(Color.canvas, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.hairline, lineWidth: 1))
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("API token (optional)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    SecureField("Optional, starts lm_", text: $serverToken)
                        .textFieldStyle(.plain)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(12)
                        .background(Color.canvas, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.hairline, lineWidth: 1))
                }

                DisclosureGroup("Cloudflare Access Service Token (stay signed in)", isExpanded: $cfExpanded) {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("CF Client ID", text: $cfClientId, prompt: Text("Ends in .access"))
                            .textFieldStyle(.plain)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(10)
                            .background(Color.canvas, in: RoundedRectangle(cornerRadius: 9))
                            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.hairline, lineWidth: 1))
                        SecureField("CF Client Secret", text: $cfClientSecret, prompt: Text(API.credentials.cfAccessClientSecret != nil ? "Saved" : "Client secret"))
                            .textFieldStyle(.plain)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(10)
                            .background(Color.canvas, in: RoundedRectangle(cornerRadius: 9))
                            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.hairline, lineWidth: 1))
                        Text("Requires a Service Auth policy for this token in Cloudflare Zero Trust.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 8)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Button {
                        Task { await saveAndTestServer() }
                    } label: {
                        HStack {
                            if serverTesting { ProgressView().controlSize(.small) }
                            Text(serverTesting ? "Testing…" : "Save & Test")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.brass)
                    .disabled(serverTesting)

                    Button("Sign in") {
                        if saveServerCredentials() {
                            store.dataMode = .selfHosted
                            showingSignIn = true
                        }
                    }
                    .buttonStyle(.bordered)
                }

                serverStatusRow
            }
            .padding(16)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.hairline, lineWidth: 1))

            VStack(alignment: .leading, spacing: 10) {
                Text("Optional on-device access")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)

                permissionCard(
                    icon: "bell.badge",
                    title: "Meeting & Task Alerts",
                    detail: "Local reminders before events start and when tasks are due.",
                    status: notificationStatusLabel,
                    isGranted: notificationStatus == .authorized || notificationStatus == .provisional || notificationStatus == .ephemeral,
                    isDenied: notificationStatus == .denied
                ) {
                    Task {
                        await Alerts.shared.requestAuthorization()
                        await refreshStatuses()
                    }
                }

                permissionCard(
                    icon: "checklist",
                    title: "Apple Reminders",
                    detail: "Edit reminders directly on-device alongside your server.",
                    status: reminderStatusLabel,
                    isGranted: reminderStatus == .fullAccess,
                    isDenied: reminderStatus == .denied || reminderStatus == .restricted
                ) {
                    Task {
                        await store.enableEventKit(requestIfUndetermined: true)
                        await refreshStatuses()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var serverStatusRow: some View {
        switch serverState {
        case .idle:
            EmptyView()
        case .connected:
            Label("Connected to server", systemImage: "checkmark.circle.fill")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.personal)
        case .needsSignIn:
            Label("Server reached. Tap Sign in to complete authentication.", systemImage: "person.badge.key")
                .font(.footnote)
                .foregroundStyle(Color.brass)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(Color.danger)
        }
    }

    private func permissionCard(
        icon: String,
        title: String,
        detail: String,
        status: String,
        isGranted: Bool,
        isDenied: Bool,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(isGranted ? Color.personal : Color.brass)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(Color.parchment)
                    Text(status)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(isGranted ? Color.personal : (isDenied ? Color.danger : .secondary))
                }
                Spacer(minLength: 8)
                if isGranted {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color.personal)
                } else if isDenied {
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            openURL(url)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    Button("Allow", action: action)
                        .buttonStyle(.borderedProminent)
                        .tint(Color.brass)
                        .controlSize(.small)
                }
            }
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(isGranted ? Color.personal.opacity(0.45) : Color.hairline, lineWidth: 1)
        )
    }

    // MARK: - Step 2: Set Your Defaults

    private var defaultsStep: some View {
        let groups = Dictionary(grouping: store.writableCalendars) { $0.sourceTitle ?? $0.account.capitalized }
        let orderedKeys = groups.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        return VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Set your defaults")
                    .font(.title.weight(.bold))
                    .foregroundStyle(Color.parchment)
                Text("Pick where new events, tasks, and Focus Time blocks land. You can change any of these later in Settings.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Calendars")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)

                VStack(spacing: 0) {
                    HStack {
                        Text("Work calendar").foregroundStyle(Color.parchment)
                        Spacer()
                        Picker("Work calendar", selection: $defaultWorkCalendar) {
                            Text("Automatic").tag("")
                            ForEach(orderedKeys, id: \.self) { groupName in
                                if let mine = groups[groupName], !mine.isEmpty {
                                    Section(groupName) {
                                        ForEach(mine, id: \.self) { Text($0.name).tag("\($0.account)::\($0.id)") }
                                    }
                                }
                            }
                        }
                        .labelsHidden()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    Divider().overlay(Color.hairline)

                    HStack {
                        Text("Personal calendar").foregroundStyle(Color.parchment)
                        Spacer()
                        Picker("Personal calendar", selection: $defaultPersonalCalendar) {
                            Text("Automatic").tag("")
                            ForEach(orderedKeys, id: \.self) { groupName in
                                if let mine = groups[groupName], !mine.isEmpty {
                                    Section(groupName) {
                                        ForEach(mine, id: \.self) { Text($0.name).tag("\($0.account)::\($0.id)") }
                                    }
                                }
                            }
                        }
                        .labelsHidden()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
                .background(Color.surface, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.hairline, lineWidth: 1))
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Tasks & Lists")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)

                VStack(spacing: 0) {
                    HStack {
                        Text("Reminders list").foregroundStyle(Color.parchment)
                        Spacer()
                        Picker("Reminders list", selection: $defaultReminderList) {
                            Text("Default list").tag("")
                            ForEach(store.lists) { Text($0.title).tag($0.id) }
                        }
                        .labelsHidden()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    Divider().overlay(Color.hairline)

                    HStack {
                        Text("Trello list").foregroundStyle(Color.parchment)
                        Spacer()
                        Picker("Trello list", selection: $defaultTrelloList) {
                            Text("First available list").tag("")
                            ForEach(store.boards) { board in
                                ForEach(board.lists ?? []) {
                                    Text("\(board.name) — \($0.name)").tag($0.id)
                                }
                            }
                        }
                        .labelsHidden()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
                .background(Color.surface, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.hairline, lineWidth: 1))

                if store.boards.isEmpty {
                    Text("Connect Trello in the previous step or later in Settings to pick a default list.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Organize My Day")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)

                VStack(spacing: 0) {
                    Toggle("Auto-add “Focus Time” on work days", isOn: $autoFocusTime)
                        .foregroundStyle(Color.parchment)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                }
                .background(Color.surface, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.hairline, lineWidth: 1))

                Text("When Organize schedules several time-consuming tasks on a work day, Lumetto adds a protected Focus Time block to your default Work calendar.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Step 3: Customize Desk

    private var customizeStep: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Customize your desk")
                    .font(.title.weight(.bold))
                    .foregroundStyle(Color.parchment)
                Text("Pick a theme and defaults. Every option updates live and can be changed in Settings.")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Theme")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(AppTheme.allCases, id: \.self) { option in
                        themeCard(option)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 14) {
                Text("Schedule & Alerts")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)

                VStack(spacing: 0) {
                    HStack {
                        Text("Day opens at")
                            .foregroundStyle(Color.parchment)
                        Spacer()
                        Picker("Day opens at", selection: $openHour) {
                            Text("Current time").tag(OpenHour.currentTime)
                            ForEach([6, 7, 8, 9, 10], id: \.self) { hour in
                                Text(hourLabel(hour)).tag(hour)
                            }
                        }
                        .labelsHidden()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    Divider().overlay(Color.hairline)

                    HStack {
                        Text("Meeting alert")
                            .foregroundStyle(Color.parchment)
                        Spacer()
                        Picker("Meeting alert", selection: $alertLead) {
                            ForEach([0, 5, 10, 15, 30], id: \.self) { mins in
                                Text(mins == 0 ? "At start" : "\(mins) min before").tag(mins)
                            }
                        }
                        .labelsHidden()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    Divider().overlay(Color.hairline)

                    Toggle("Hide working locations", isOn: $store.hideWorkLocations)
                        .foregroundStyle(Color.parchment)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                }
                .background(Color.surface, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.hairline, lineWidth: 1))
            }

            if selectedMode == .local {
                Text("Markdown / Obsidian Vault folders and BYOK AI keys can be added anytime from the Vault tab or Settings → Connections & Pro.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func themeCard(_ option: AppTheme) -> some View {
        let selected = theme == option
        let preview = option.palette(dark: option == .system ? scheme == .dark : (option != .paper))
        return Button {
            withAnimation(.snappy) { theme = option }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(preview.canvas)
                        .frame(height: 36)
                        .overlay {
                            HStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: 3).fill(preview.surface).frame(maxWidth: .infinity)
                                RoundedRectangle(cornerRadius: 3).fill(preview.brass).frame(width: 14)
                            }
                            .padding(6)
                        }
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(preview.hairline, lineWidth: 1))
                }
                HStack {
                    Text(option.rawValue)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.parchment)
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.brass)
                    }
                }
            }
            .padding(12)
            .background(selected ? Color.brass.opacity(0.12) : Color.surface, in: RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(selected ? Color.brass : Color.hairline, lineWidth: selected ? 1.5 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Step 3: Ready Summary

    private var readyStep: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.largeTitle)
                    .foregroundStyle(Color.brass)
                Text("You're all set")
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(Color.parchment)
                Text("Here is your setup summary. You can revisit this anytime in Settings.")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 0) {
                summaryRow("Mode", value: selectedMode.title)
                Divider().overlay(Color.hairline)
                if selectedMode == .local {
                    summaryRow("Apple Calendars", value: calendarStatusLabel)
                } else {
                    summaryRow("Server", value: serverSummary)
                }
                Divider().overlay(Color.hairline)
                summaryRow("Apple Reminders", value: reminderStatusLabel)
                Divider().overlay(Color.hairline)
                summaryRow("Work calendar", value: store.calendar(forKey: defaultWorkCalendar)?.name ?? store.defaultCalendar(for: .work)?.name ?? "Automatic")
                Divider().overlay(Color.hairline)
                summaryRow("Personal calendar", value: store.calendar(forKey: defaultPersonalCalendar)?.name ?? store.defaultCalendar(for: .personal)?.name ?? "Automatic")
                Divider().overlay(Color.hairline)
                summaryRow("Reminders list", value: store.lists.first(where: { $0.id == defaultReminderList })?.title ?? "Default list")
                Divider().overlay(Color.hairline)
                summaryRow("Trello list", value: store.trelloListLabel(for: defaultTrelloList) ?? "First available")
                Divider().overlay(Color.hairline)
                summaryRow("Auto Focus Time", value: autoFocusTime ? "On" : "Off")
                Divider().overlay(Color.hairline)
                summaryRow("Alerts", value: "\(notificationStatusLabel) · \(alertLead == 0 ? "At start" : "\(alertLead)m before")")
                Divider().overlay(Color.hairline)
                summaryRow("Theme", value: theme.rawValue)
                if selectedMode == .local && KeychainSecrets.readString(.trelloAPIKey) != nil {
                    Divider().overlay(Color.hairline)
                    summaryRow("Trello", value: "Saved in Keychain")
                }
            }
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.hairline, lineWidth: 1))

            if !entitlements.isPro {
                Button {
                    entitlements.paywallFeature = .smartScheduling
                } label: {
                    HStack {
                        Image(systemName: "sun.horizon.fill")
                            .foregroundStyle(Color.brass)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Explore Lumetto Pro")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.parchment)
                            Text("Smart Scheduling, Busy Mirroring, Vault notes, and BYOK AI")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(14)
                    .background(Color.surface, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.hairline, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func summaryRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.parchment)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    // MARK: - Actions & Status Helpers

    private var calendarStatusLabel: String {
        switch calendarStatus {
        case .fullAccess: "Connected"
        case .writeOnly: "Write only"
        case .denied, .restricted: "Denied"
        case .notDetermined: "Not set"
        @unknown default: "Unknown"
        }
    }

    private var reminderStatusLabel: String {
        switch reminderStatus {
        case .fullAccess: "Connected"
        case .writeOnly: "Write only"
        case .denied, .restricted: "Denied"
        case .notDetermined: "Not set"
        @unknown default: "Unknown"
        }
    }

    private var notificationStatusLabel: String {
        switch notificationStatus {
        case .authorized, .provisional, .ephemeral: "Enabled"
        case .denied: "Off"
        case .notDetermined: "Not set"
        @unknown default: "Unknown"
        }
    }

    private var serverSummary: String {
        switch serverState {
        case .connected: API.credentials.server ?? ServerAddress.usual.host() ?? "Connected"
        case .needsSignIn: "Sign-in pending"
        case .failed: "Connection failed"
        case .idle: API.credentials.server ?? "Not tested yet"
        }
    }

    private func hourLabel(_ hour: Int) -> String {
        if hour < 0 { return "Current time" }
        return Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: .now)!
            .formatted(date: .omitted, time: .shortened)
    }

    private func refreshStatuses() async {
        calendarStatus = EKEventStore.authorizationStatus(for: .event)
        reminderStatus = EKEventStore.authorizationStatus(for: .reminder)
        notificationStatus = await Alerts.shared.authorizationStatus()
    }

    private func allowAllRecommended() async {
        requestingPermissions = true
        defer { requestingPermissions = false }
        if calendarStatus == .notDetermined {
            await store.startLocalCalendars(requestIfUndetermined: true)
            await refreshStatuses()
        }
        if reminderStatus == .notDetermined {
            await store.enableEventKit(requestIfUndetermined: true)
            await refreshStatuses()
        }
        if notificationStatus == .notDetermined {
            await Alerts.shared.requestAuthorization()
            await refreshStatuses()
        }
    }

    @discardableResult
    private func saveServerCredentials() -> Bool {
        let typed = serverAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = typed.isEmpty ? nil : ServerAddress.url(typed)
        guard typed.isEmpty || url != nil else {
            serverState = .failed("Use https, or http only for a local or Tailscale address.")
            return false
        }
        let normalized = url.flatMap { $0 == ServerAddress.usual ? nil : $0.absoluteString }
        let newToken = serverToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let typedId = cfClientId.trimmingCharacters(in: .whitespacesAndNewlines)
        let newSecret = cfClientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        let serverChanged = API.credentials.server != normalized
        let existingSecret = serverChanged ? nil : API.credentials.cfAccessClientSecret
        let willHaveId = !typedId.isEmpty
        let willHaveSecret = !newSecret.isEmpty || (willHaveId && existingSecret != nil)
        if willHaveId != willHaveSecret {
            serverState = .failed("Enter both CF Client ID and CF Client Secret.")
            return false
        }
        API.update {
            if serverChanged {
                $0.cookie = nil
                $0.token = nil
                $0.cfAccessClientId = nil
                $0.cfAccessClientSecret = nil
            }
            $0.server = normalized
            if !newToken.isEmpty { $0.token = newToken }
            if typedId.isEmpty {
                $0.cfAccessClientId = nil
                $0.cfAccessClientSecret = nil
            } else {
                $0.cfAccessClientId = typedId
                if !newSecret.isEmpty { $0.cfAccessClientSecret = newSecret }
                $0.cookie = nil
            }
        }
        serverAddress = normalized ?? ""
        serverToken = ""
        cfClientSecret = ""
        return true
    }

    private func saveAndTestServer() async {
        guard saveServerCredentials() else { return }
        store.dataMode = .selfHosted
        serverTesting = true
        defer { serverTesting = false }
        do {
            _ = try await API.send("GET", "/overview", query: ["days": "1"], timeout: 15)
            serverState = .connected
        } catch is NeedsSignIn {
            serverState = .needsSignIn
            showingSignIn = true
        } catch {
            serverState = .failed(error.localizedDescription)
        }
    }

    private func saveTrello() {
        let key = trelloKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = trelloToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty { KeychainSecrets.writeString(key, for: .trelloAPIKey) }
        if !token.isEmpty { KeychainSecrets.writeString(token, for: .trelloToken) }
        trelloKey = ""
        trelloToken = ""
        trelloMessage = "Saved to Apple Keychain."
    }

    private func finish() {
        store.dataMode = selectedMode
        Task {
            await mobile.reload(force: true)
            await Alerts.shared.plan()
        }
        onComplete()
    }
}
