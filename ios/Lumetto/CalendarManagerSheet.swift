import SwiftUI

private func hexString(from color: Color) -> String {
    let rgb = color.resolve(in: EnvironmentValues())
    let byte = { (part: Float) in Int((min(max(part, 0), 1) * 255).rounded()) }
    return String(format: "#%02x%02x%02x", byte(rgb.red), byte(rgb.green), byte(rgb.blue))
}

struct SubscribeCalendarSheet: View {
    enum Mode: String, CaseIterable, Identifiable {
        case ical = "iCal URL"
        case google = "Google Calendar"
        var id: String { rawValue }
    }

    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss

    @State private var mode: Mode = .ical
    @State private var url = ""
    @State private var googleAccount = ""
    @State private var googleCalendarId = ""
    @State private var name = ""
    @State private var color = Color.personal
    @State private var errorMessage: String?
    @State private var busy = false

    private var googleAccounts: [(slug: String, title: String)] {
        store.manageableGoogleAccounts()
    }

    var body: some View {
        NavigationStack {
            Form {
                if !googleAccounts.isEmpty {
                    Section {
                        Picker("Type", selection: $mode) {
                            ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                }

                if mode == .ical {
                    Section {
                        TextField("https:// or webcal:// URL", text: $url)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("Name (optional — auto-detected)", text: $name)
                        ColorPicker("Color", selection: $color, supportsOpacity: false)
                    } footer: {
                        Text("Lumetto fetches and caches the iCal (.ics) feed on this device and refreshes it automatically.")
                    }
                } else {
                    Section {
                        if googleAccounts.count > 1 {
                            Picker("Google Account", selection: $googleAccount) {
                                ForEach(googleAccounts, id: \.slug) { acct in
                                    Text(acct.title).tag(acct.slug)
                                }
                            }
                        } else if let only = googleAccounts.first {
                            LabeledContent("Account", value: only.title)
                        }
                        TextField("Calendar ID or email", text: $googleCalendarId)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("Display name (optional)", text: $name)
                        ColorPicker("Color", selection: $color, supportsOpacity: false)
                    } footer: {
                        Text("Enter a shared Google calendar's email or ID (for example, en.usa#holiday@group.v.calendar.google.com).")
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(Color.danger)
                    }
                }
            }
            .disabled(busy)
            .navigationTitle(mode == .ical ? "Subscribe to iCal" : "Add Google Calendar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button(mode == .ical ? "Subscribe" : "Add", action: submit)
                            .disabled(submitDisabled)
                    }
                }
            }
            .onAppear {
                let suggested = store.localDataSource.subscriptions.nextSuggestedColor()
                color = Color(hexString: suggested) ?? .personal
                if googleAccount.isEmpty, let first = googleAccounts.first {
                    googleAccount = first.slug
                }
            }
        }
    }

    private var submitDisabled: Bool {
        if mode == .ical {
            return url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return googleCalendarId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || googleAccounts.isEmpty
    }

    private func submit() {
        busy = true
        errorMessage = nil
        let chosenColor = hexString(from: color)
        Task {
            do {
                if mode == .ical {
                    _ = try await store.subscribeToCalendar(
                        url: url,
                        name: name.isEmpty ? nil : name,
                        colorHex: chosenColor
                    )
                } else {
                    let acct = googleAccount.isEmpty ? (googleAccounts.first?.slug ?? "") : googleAccount
                    _ = try await store.subscribeGoogleCalendar(
                        account: acct,
                        calendarId: googleCalendarId,
                        title: name.isEmpty ? nil : name,
                        colorHex: chosenColor
                    )
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                busy = false
            }
        }
    }
}

struct NewCalendarSheet: View {
    private struct TargetAccount: Identifiable, Hashable {
        let id: String
        let title: String
        let isGoogle: Bool
        let rawId: String
    }

    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var selectedTargetId = ""
    @State private var color = Color.reminder
    @State private var errorMessage: String?
    @State private var busy = false

    private var targets: [TargetAccount] {
        var list = store.writableCalendarSources().map {
            TargetAccount(id: "ek:\($0.id)", title: $0.title, isGoogle: false, rawId: $0.id)
        }
        list += store.manageableGoogleAccounts().map {
            TargetAccount(id: "google:\($0.slug)", title: $0.title, isGoogle: true, rawId: $0.slug)
        }
        return list
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Calendar name", text: $title)
                    if targets.count > 1 {
                        Picker("Account", selection: $selectedTargetId) {
                            ForEach(targets) { target in
                                Text(target.title).tag(target.id)
                            }
                        }
                    } else if let only = targets.first {
                        LabeledContent("Account", value: only.title)
                    }
                    ColorPicker("Color", selection: $color, supportsOpacity: false)
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(Color.danger)
                    }
                }
            }
            .disabled(busy)
            .navigationTitle("New Calendar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button("Create", action: submit)
                            .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || targets.isEmpty)
                    }
                }
            }
            .onAppear {
                if selectedTargetId.isEmpty, let first = targets.first {
                    selectedTargetId = first.id
                }
                color = Color(hexString: ICalSubscriptionService.defaultColors[1]) ?? .reminder
            }
        }
    }

    private func submit() {
        guard let target = targets.first(where: { $0.id == selectedTargetId }) ?? targets.first else { return }
        busy = true
        errorMessage = nil
        let chosenColor = hexString(from: color)
        Task {
            do {
                if target.isGoogle {
                    _ = try await store.createGoogleCalendar(
                        account: target.rawId,
                        title: title,
                        colorHex: chosenColor
                    )
                } else {
                    _ = try await store.createLocalCalendar(
                        title: title,
                        sourceId: target.rawId,
                        colorHex: chosenColor
                    )
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                busy = false
            }
        }
    }
}

struct EditCalendarSheet: View {
    let calendar: CalendarInfo
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var url = ""
    @State private var color = Color.personal
    @State private var errorMessage: String?
    @State private var busy = false
    @State private var confirmDelete = false
    @State private var deletePermanent = false

    private var roleLabel: String? {
        guard calendar.isGoogleManaged else { return nil }
        if calendar.isPrimary == true { return "Primary" }
        if let role = calendar.accessRole, !role.isEmpty { return role.capitalized }
        return nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    if calendar.isLumettoSubscription {
                        TextField("iCal URL", text: $url)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else if let source = calendar.sourceTitle {
                        LabeledContent("Account", value: source)
                    } else if calendar.isGoogleManaged {
                        LabeledContent("Account", value: calendar.account == "work" ? "Google · Work" : "Google · Personal")
                    }
                    if let roleLabel {
                        LabeledContent("Access", value: roleLabel)
                    }
                    ColorPicker("Color", selection: $color, supportsOpacity: false)
                } footer: {
                    if calendar.isLumettoSubscription {
                        if let err = calendar.lastError, !err.isEmpty {
                            Text("Last refresh failed: \(err)").foregroundStyle(.orange)
                        } else if let synced = calendar.lastSyncedAt {
                            Text("Last synced \(synced.formatted(date: .abbreviated, time: .shortened)).")
                        }
                    } else if calendar.isGoogleManaged && calendar.isPrimary == true {
                        Text("Your primary Google calendar can be renamed and recolored, but cannot be deleted.")
                    }
                }

                if calendar.isLumettoSubscription {
                    Section {
                        Button("Refresh Now", systemImage: "arrow.triangle.2.circlepath") {
                            busy = true
                            Task {
                                await store.refreshSubscribedCalendars()
                                busy = false
                                dismiss()
                            }
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(Color.danger)
                    }
                }

                if calendar.isGoogleManaged {
                    if calendar.canUnsubscribeInGoogle {
                        Section {
                            Button("Unsubscribe from Google Calendar", role: .destructive) {
                                deletePermanent = false
                                confirmDelete = true
                            }
                            if calendar.canDeletePermanentlyInGoogle {
                                Button("Delete Calendar Permanently", role: .destructive) {
                                    deletePermanent = true
                                    confirmDelete = true
                                }
                            }
                        }
                    }
                } else {
                    Section {
                        Button(
                            calendar.isLumettoSubscription ? "Delete Subscription" : "Delete Calendar",
                            role: .destructive
                        ) {
                            deletePermanent = true
                            confirmDelete = true
                        }
                    }
                }
            }
            .disabled(busy)
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button("Save", action: save)
                            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (calendar.isLumettoSubscription && url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                    }
                }
            }
            .confirmationDialog(
                confirmTitle,
                isPresented: $confirmDelete,
                titleVisibility: .visible
            ) {
                Button(confirmButtonTitle, role: .destructive) {
                    deleteCalendar()
                }
            } message: {
                Text(confirmMessage)
            }
            .onAppear {
                name = calendar.name
                url = calendar.subscriptionURL ?? ""
                color = store.color(account: calendar.account, calendar: calendar.id)
            }
        }
    }

    private var navigationTitle: String {
        if calendar.isLumettoSubscription { return "Edit Subscription" }
        if calendar.isGoogleManaged { return "Edit Google Calendar" }
        return "Edit Calendar"
    }

    private var confirmTitle: String {
        if calendar.isLumettoSubscription { return "Remove “\(calendar.name)”?" }
        if calendar.isGoogleManaged && !deletePermanent { return "Unsubscribe from “\(calendar.name)”?" }
        return "Delete “\(calendar.name)”?"
    }

    private var confirmButtonTitle: String {
        if calendar.isLumettoSubscription { return "Delete Subscription" }
        if calendar.isGoogleManaged && !deletePermanent { return "Unsubscribe" }
        return "Delete Permanently"
    }

    private var confirmMessage: String {
        if calendar.isLumettoSubscription {
            return "Lumetto will stop syncing this feed and remove its cached events from this device."
        }
        if calendar.isGoogleManaged && !deletePermanent {
            return "Removes this calendar from your Google Calendar list without deleting it for other users."
        }
        return "All events in this calendar will be permanently deleted from its account."
    }

    private func save() {
        busy = true
        errorMessage = nil
        let chosenColor = hexString(from: color)
        Task {
            do {
                if calendar.isLumettoSubscription {
                    try await store.updateSubscribedCalendar(
                        id: calendar.id,
                        name: name,
                        url: url,
                        colorHex: chosenColor
                    )
                } else if calendar.isGoogleManaged {
                    try await store.updateGoogleCalendar(
                        calendar: calendar,
                        title: name,
                        colorHex: chosenColor
                    )
                } else {
                    try await store.updateLocalCalendar(
                        id: calendar.id,
                        title: name,
                        colorHex: chosenColor
                    )
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                busy = false
            }
        }
    }

    private func deleteCalendar() {
        busy = true
        errorMessage = nil
        Task {
            do {
                if calendar.isLumettoSubscription {
                    await store.deleteSubscribedCalendar(id: calendar.id)
                } else if calendar.isGoogleManaged {
                    try await store.deleteGoogleCalendar(calendar: calendar, permanent: deletePermanent)
                } else {
                    try await store.deleteLocalCalendar(id: calendar.id)
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                busy = false
            }
        }
    }
}
