import AppKit
import SwiftUI

private func hexString(from color: Color) -> String? {
    guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
    let byte = { (part: CGFloat) in Int((min(max(part, 0), 1) * 255).rounded()) }
    return String(format: "#%02x%02x%02x", byte(rgb.redComponent), byte(rgb.greenComponent), byte(rgb.blueComponent))
}

struct SubscribeCalendarView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case ical = "iCal URL (.ics)"
        case google = "Google Calendar"
        var id: String { rawValue }
    }

    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss

    @StateObject private var mode = Box<Mode>(.ical)
    @StateObject private var url = Box("")
    @StateObject private var googleAccount = Box("")
    @StateObject private var googleCalendarId = Box("")
    @StateObject private var name = Box("")
    @StateObject private var color = Box(Color.personal)
    @StateObject private var errorMessage = Box<String?>(nil)
    @StateObject private var busy = Box(false)

    private var googleAccounts: [(slug: String, title: String)] {
        store.manageableGoogleAccounts()
    }

    var body: some View {
        SheetShell(title: mode.value == .ical ? "Subscribe to iCal Calendar" : "Add Google Calendar") {
            if !googleAccounts.isEmpty {
                Picker("Type", selection: $mode.value) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            if mode.value == .ical {
                Section {
                    TextField("Calendar URL", text: $url.value, prompt: Text("https:// or webcal://"))
                        .disabled(busy.value)
                    TextField("Name (optional)", text: $name.value, prompt: Text("Auto-detected from feed"))
                        .disabled(busy.value)
                    ColorPicker("Color", selection: $color.value, supportsOpacity: false)
                        .disabled(busy.value)
                } footer: {
                    Text("Lumetto fetches and caches the iCal (.ics) feed on this Mac and refreshes it automatically.")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    if googleAccounts.count > 1 {
                        Picker("Google Account", selection: $googleAccount.value) {
                            ForEach(googleAccounts, id: \.slug) { acct in
                                Text(acct.title).tag(acct.slug)
                            }
                        }
                        .disabled(busy.value)
                    } else if let only = googleAccounts.first {
                        LabeledContent("Account", value: only.title)
                    }
                    TextField("Calendar ID or email", text: $googleCalendarId.value, prompt: Text("e.g. en.usa#holiday@group.v.calendar.google.com"))
                        .disabled(busy.value)
                    TextField("Display name (optional)", text: $name.value)
                        .disabled(busy.value)
                    ColorPicker("Color", selection: $color.value, supportsOpacity: false)
                        .disabled(busy.value)
                } footer: {
                    Text("Subscribes to a shared or public Google calendar inside your connected Google account.")
                        .foregroundStyle(.secondary)
                }
            }

            if let err = errorMessage.value {
                Text(err).foregroundStyle(Color.danger)
            }
        } actions: {
            if busy.value { ProgressView().controlSize(.small) }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(mode.value == .ical ? "Subscribe" : "Add Calendar", action: submit)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(busy.value || submitDisabled)
        }
        .onAppear {
            let suggested = store.localDataSource.subscriptions.nextSuggestedColor()
            color.value = Color(hexString: suggested) ?? .personal
            if googleAccount.value.isEmpty, let first = googleAccounts.first {
                googleAccount.value = first.slug
            }
        }
    }

    private var submitDisabled: Bool {
        if mode.value == .ical {
            return url.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return googleCalendarId.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || googleAccounts.isEmpty
    }

    private func submit() {
        busy.value = true
        errorMessage.value = nil
        let chosenColor = hexString(from: color.value)
        Task {
            do {
                if mode.value == .ical {
                    _ = try await store.subscribeToCalendar(
                        url: url.value,
                        name: name.value.isEmpty ? nil : name.value,
                        colorHex: chosenColor
                    )
                } else {
                    let acct = googleAccount.value.isEmpty ? (googleAccounts.first?.slug ?? "") : googleAccount.value
                    _ = try await store.subscribeGoogleCalendar(
                        account: acct,
                        calendarId: googleCalendarId.value,
                        title: name.value.isEmpty ? nil : name.value,
                        colorHex: chosenColor
                    )
                }
                dismiss()
            } catch {
                errorMessage.value = error.localizedDescription
                busy.value = false
            }
        }
    }
}

struct NewCalendarView: View {
    private struct TargetAccount: Identifiable, Hashable {
        let id: String
        let title: String
        let isGoogle: Bool
        let rawId: String
    }

    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss

    @StateObject private var title = Box("")
    @StateObject private var selectedTargetId = Box("")
    @StateObject private var color = Box(Color.reminder)
    @StateObject private var errorMessage = Box<String?>(nil)
    @StateObject private var busy = Box(false)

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
        SheetShell(title: "New Calendar") {
            Section {
                TextField("Calendar name", text: $title.value)
                    .disabled(busy.value)
                if targets.count > 1 {
                    Picker("Account", selection: $selectedTargetId.value) {
                        ForEach(targets) { target in
                            Text(target.title).tag(target.id)
                        }
                    }
                    .disabled(busy.value)
                } else if let only = targets.first {
                    LabeledContent("Account", value: only.title)
                }
                ColorPicker("Color", selection: $color.value, supportsOpacity: false)
                    .disabled(busy.value)
            }
            if let err = errorMessage.value {
                Text(err).foregroundStyle(Color.danger)
            }
        } actions: {
            if busy.value { ProgressView().controlSize(.small) }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Create", action: submit)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(busy.value || title.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || targets.isEmpty)
        }
        .onAppear {
            if selectedTargetId.value.isEmpty, let first = targets.first {
                selectedTargetId.value = first.id
            }
            color.value = Color(hexString: ICalSubscriptionService.defaultColors[1]) ?? .reminder
        }
    }

    private func submit() {
        guard let target = targets.first(where: { $0.id == selectedTargetId.value }) ?? targets.first else { return }
        busy.value = true
        errorMessage.value = nil
        let chosenColor = hexString(from: color.value)
        Task {
            do {
                if target.isGoogle {
                    _ = try await store.createGoogleCalendar(
                        account: target.rawId,
                        title: title.value,
                        colorHex: chosenColor
                    )
                } else {
                    _ = try await store.createLocalCalendar(
                        title: title.value,
                        sourceId: target.rawId,
                        colorHex: chosenColor
                    )
                }
                dismiss()
            } catch {
                errorMessage.value = error.localizedDescription
                busy.value = false
            }
        }
    }
}

struct EditCalendarView: View {
    let calendar: CalendarInfo
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss

    @StateObject private var name = Box("")
    @StateObject private var url = Box("")
    @StateObject private var color = Box(Color.personal)
    @StateObject private var errorMessage = Box<String?>(nil)
    @StateObject private var busy = Box(false)
    @StateObject private var confirmDelete = Box(false)
    @StateObject private var deletePermanent = Box(false)

    private var roleLabel: String? {
        guard calendar.isGoogleManaged else { return nil }
        if calendar.isPrimary == true { return "Primary" }
        if let role = calendar.accessRole, !role.isEmpty { return role.capitalized }
        return nil
    }

    var body: some View {
        SheetShell(title: sheetTitle) {
            Section {
                TextField("Name", text: $name.value)
                    .disabled(busy.value)
                if calendar.isLumettoSubscription {
                    TextField("iCal URL", text: $url.value)
                        .disabled(busy.value)
                } else if let source = calendar.sourceTitle {
                    LabeledContent("Account", value: source)
                } else if calendar.isGoogleManaged {
                    LabeledContent("Account", value: calendar.account == "work" ? "Google · Work" : "Google · Personal")
                }
                if let roleLabel {
                    LabeledContent("Access", value: roleLabel)
                }
                ColorPicker("Color", selection: $color.value, supportsOpacity: false)
                    .disabled(busy.value)
            } footer: {
                if calendar.isLumettoSubscription {
                    if let err = calendar.lastError, !err.isEmpty {
                        Text("Last refresh failed: \(err)").foregroundStyle(.orange)
                    } else if let synced = calendar.lastSyncedAt {
                        Text("Last synced \(synced.formatted(date: .abbreviated, time: .shortened)).")
                            .foregroundStyle(.secondary)
                    }
                } else if calendar.isGoogleManaged && calendar.isPrimary == true {
                    Text("Your primary Google calendar can be renamed and recolored, but cannot be deleted.")
                        .foregroundStyle(.secondary)
                }
            }
            if calendar.isLumettoSubscription {
                Button("Refresh Now", systemImage: "arrow.triangle.2.circlepath") {
                    busy.value = true
                    Task {
                        await store.refreshSubscribedCalendars()
                        busy.value = false
                        dismiss()
                    }
                }
                .disabled(busy.value)
            }
            if let err = errorMessage.value {
                Text(err).foregroundStyle(Color.danger)
            }
        } actions: {
            if calendar.isGoogleManaged {
                if calendar.canUnsubscribeInGoogle {
                    Button("Unsubscribe…", role: .destructive) {
                        deletePermanent.value = false
                        confirmDelete.value = true
                    }
                    .disabled(busy.value)
                    if calendar.canDeletePermanentlyInGoogle {
                        Button("Delete…", role: .destructive) {
                            deletePermanent.value = true
                            confirmDelete.value = true
                        }
                        .disabled(busy.value)
                    }
                }
            } else {
                Button(calendar.isLumettoSubscription ? "Delete Subscription…" : "Delete Calendar…", role: .destructive) {
                    deletePermanent.value = true
                    confirmDelete.value = true
                }
                .disabled(busy.value)
            }
            Spacer()
            if busy.value { ProgressView().controlSize(.small) }
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Save", action: save)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(busy.value || name.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (calendar.isLumettoSubscription && url.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
        }
        .confirmationDialog(confirmTitle, isPresented: $confirmDelete.value) {
            Button(confirmButtonTitle, role: .destructive) { deleteCalendar() }
        } message: {
            Text(confirmMessage)
        }
        .onAppear {
            name.value = calendar.name
            url.value = calendar.subscriptionURL ?? ""
            color.value = store.color(account: calendar.account, calendar: calendar.id)
        }
    }

    private var sheetTitle: String {
        if calendar.isLumettoSubscription { return "Edit Subscription" }
        if calendar.isGoogleManaged { return "Edit Google Calendar" }
        return "Edit Calendar"
    }

    private var confirmTitle: String {
        if calendar.isLumettoSubscription { return "Remove “\(calendar.name)”?" }
        if calendar.isGoogleManaged && !deletePermanent.value { return "Unsubscribe from “\(calendar.name)”?" }
        return "Delete “\(calendar.name)”?"
    }

    private var confirmButtonTitle: String {
        if calendar.isLumettoSubscription { return "Delete Subscription" }
        if calendar.isGoogleManaged && !deletePermanent.value { return "Unsubscribe" }
        return "Delete Permanently"
    }

    private var confirmMessage: String {
        if calendar.isLumettoSubscription {
            return "Lumetto will stop syncing this feed and remove its cached events from this Mac."
        }
        if calendar.isGoogleManaged && !deletePermanent.value {
            return "Removes this calendar from your Google Calendar list without deleting it for other users."
        }
        return "All events in this calendar will be permanently deleted from its account."
    }

    private func save() {
        busy.value = true
        errorMessage.value = nil
        let chosenColor = hexString(from: color.value) ?? "#6ba07d"
        Task {
            do {
                if calendar.isLumettoSubscription {
                    try await store.updateSubscribedCalendar(
                        id: calendar.id,
                        name: name.value,
                        url: url.value,
                        colorHex: chosenColor
                    )
                } else if calendar.isGoogleManaged {
                    try await store.updateGoogleCalendar(
                        calendar: calendar,
                        title: name.value,
                        colorHex: chosenColor
                    )
                } else {
                    try await store.updateLocalCalendar(
                        id: calendar.id,
                        title: name.value,
                        colorHex: chosenColor
                    )
                }
                dismiss()
            } catch {
                errorMessage.value = error.localizedDescription
                busy.value = false
            }
        }
    }

    private func deleteCalendar() {
        busy.value = true
        errorMessage.value = nil
        Task {
            do {
                if calendar.isLumettoSubscription {
                    await store.deleteSubscribedCalendar(id: calendar.id)
                } else if calendar.isGoogleManaged {
                    try await store.deleteGoogleCalendar(calendar: calendar, permanent: deletePermanent.value)
                } else {
                    try await store.deleteLocalCalendar(id: calendar.id)
                }
                dismiss()
            } catch {
                errorMessage.value = error.localizedDescription
                busy.value = false
            }
        }
    }
}

struct CalendarManagerView: View {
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
    @Environment(\.dismiss) private var dismiss

    @StateObject private var activeSheet = Box<ActiveSheet?>(nil)
    @StateObject private var pendingDelete = Box<CalendarInfo?>(nil)
    @StateObject private var errorMessage = Box<String?>(nil)

    var body: some View {
        let subs = store.allSubscribedCalendars
        let accountGroups = store.accountGroups.filter { $0.slug != SubscribedCalendar.accountSlug }

        return SheetShell(title: "Manage Calendars") {
            Section("Subscribed Calendars (iCal)") {
                if subs.isEmpty {
                    Text("No subscribed iCal calendars yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(subs) { cal in
                        HStack(spacing: 8) {
                            Circle()
                                .fill(store.color(account: cal.account, calendar: cal.id))
                                .frame(width: 10, height: 10)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(cal.name)
                                if let err = cal.lastError, !err.isEmpty {
                                    Text(err).font(.caption).foregroundStyle(.orange).lineLimit(1)
                                } else if let host = cal.subscriptionURL.flatMap({ URL(string: $0)?.host }) {
                                    Text(host).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button("Edit") { activeSheet.value = .edit(cal) }
                                .controlSize(.small)
                            Button {
                                pendingDelete.value = cal
                            } label: {
                                Image(systemName: "trash").foregroundStyle(Color.danger)
                            }
                            .buttonStyle(.borderless)
                            .help("Delete subscription")
                        }
                    }
                }
                HStack {
                    Button("Subscribe to iCal / Google…", systemImage: "link.badge.plus") {
                        activeSheet.value = .subscribe
                    }
                    if !subs.isEmpty {
                        Button("Refresh All", systemImage: "arrow.triangle.2.circlepath") {
                            Task { await store.refreshSubscribedCalendars() }
                        }
                    }
                }
            }

            ForEach(accountGroups) { group in
                if !group.calendars.isEmpty {
                    Section(group.title) {
                        ForEach(group.calendars) { cal in
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(store.color(account: cal.account, calendar: cal.id))
                                    .frame(width: 10, height: 10)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(cal.name)
                                    if cal.isGoogleManaged && cal.isPrimary == true {
                                        Text("Primary").font(.caption).foregroundStyle(.secondary)
                                    } else if cal.isImmutable == true || (!cal.isGoogleManaged && cal.writable == false) {
                                        Text(cal.isSubscribed == true ? "Subscribed · Read-only" : "Read-only")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if cal.canManageInLumetto {
                                    Button("Edit") { activeSheet.value = .edit(cal) }
                                        .controlSize(.small)
                                    if !cal.isGoogleManaged || cal.canUnsubscribeInGoogle {
                                        Button {
                                            pendingDelete.value = cal
                                        } label: {
                                            Image(systemName: "trash").foregroundStyle(Color.danger)
                                        }
                                        .buttonStyle(.borderless)
                                        .help(cal.isGoogleManaged ? "Unsubscribe" : "Delete calendar")
                                    }
                                }
                            }
                        }
                    }
                }
            }

            if let err = errorMessage.value {
                Text(err).foregroundStyle(Color.danger)
            }
        } actions: {
            if !store.writableCalendarSources().isEmpty || !store.manageableGoogleAccounts().isEmpty {
                Button("New Calendar…", systemImage: "calendar.badge.plus") {
                    activeSheet.value = .newCalendar
                }
            }
            Spacer()
            Button("Done") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.cancelAction)
        }
        .sheet(item: $activeSheet.value) { sheet in
            switch sheet {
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
                        errorMessage.value = error.localizedDescription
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
        .task { await store.loadCalendars() }
    }
}
