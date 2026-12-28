import AppKit
import SwiftUI

private func hexString(from color: Color) -> String? {
    guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
    let byte = { (part: CGFloat) in Int((min(max(part, 0), 1) * 255).rounded()) }
    return String(format: "#%02x%02x%02x", byte(rgb.redComponent), byte(rgb.greenComponent), byte(rgb.blueComponent))
}

struct SubscribeCalendarView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss

    @StateObject private var url = Box("")
    @StateObject private var name = Box("")
    @StateObject private var color = Box(Color.personal)
    @StateObject private var errorMessage = Box<String?>(nil)
    @StateObject private var busy = Box(false)

    var body: some View {
        SheetShell(title: "Subscribe to iCal Calendar") {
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
            if let err = errorMessage.value {
                Text(err).foregroundStyle(Color.danger)
            }
        } actions: {
            if busy.value { ProgressView().controlSize(.small) }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Subscribe", action: submit)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(busy.value || url.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .onAppear {
            let suggested = store.localDataSource.subscriptions.nextSuggestedColor()
            color.value = Color(hexString: suggested) ?? .personal
        }
    }

    private func submit() {
        busy.value = true
        errorMessage.value = nil
        let chosenColor = hexString(from: color.value)
        Task {
            do {
                _ = try await store.subscribeToCalendar(
                    url: url.value,
                    name: name.value.isEmpty ? nil : name.value,
                    colorHex: chosenColor
                )
                dismiss()
            } catch {
                errorMessage.value = error.localizedDescription
                busy.value = false
            }
        }
    }
}

struct NewCalendarView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss

    @StateObject private var title = Box("")
    @StateObject private var sourceId = Box("")
    @StateObject private var color = Box(Color.reminder)
    @StateObject private var errorMessage = Box<String?>(nil)
    @StateObject private var busy = Box(false)

    private var sources: [CalendarSourceInfo] {
        store.writableCalendarSources()
    }

    var body: some View {
        SheetShell(title: "New Calendar") {
            Section {
                TextField("Calendar name", text: $title.value)
                    .disabled(busy.value)
                if sources.count > 1 {
                    Picker("Account", selection: $sourceId.value) {
                        ForEach(sources) { src in
                            Text(src.title).tag(src.id)
                        }
                    }
                    .disabled(busy.value)
                } else if let only = sources.first {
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
                .disabled(busy.value || title.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sources.isEmpty)
        }
        .onAppear {
            if sourceId.value.isEmpty, let first = sources.first {
                sourceId.value = first.id
            }
            color.value = Color(hexString: ICalSubscriptionService.defaultColors[1]) ?? .reminder
        }
    }

    private func submit() {
        busy.value = true
        errorMessage.value = nil
        let chosenColor = hexString(from: color.value)
        Task {
            do {
                _ = try await store.createLocalCalendar(
                    title: title.value,
                    sourceId: sourceId.value.isEmpty ? sources.first?.id : sourceId.value,
                    colorHex: chosenColor
                )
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

    var body: some View {
        SheetShell(title: calendar.isLumettoSubscription ? "Edit Subscription" : "Edit Calendar") {
            Section {
                TextField("Name", text: $name.value)
                    .disabled(busy.value)
                if calendar.isLumettoSubscription {
                    TextField("iCal URL", text: $url.value)
                        .disabled(busy.value)
                } else if let source = calendar.sourceTitle {
                    LabeledContent("Account", value: source)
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
            Button(calendar.isLumettoSubscription ? "Delete Subscription…" : "Delete Calendar…", role: .destructive) {
                confirmDelete.value = true
            }
            .disabled(busy.value)
            Spacer()
            if busy.value { ProgressView().controlSize(.small) }
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Save", action: save)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(busy.value || name.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (calendar.isLumettoSubscription && url.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
        }
        .confirmationDialog(
            calendar.isLumettoSubscription ? "Remove “\(calendar.name)”?" : "Delete “\(calendar.name)”?",
            isPresented: $confirmDelete.value
        ) {
            Button(calendar.isLumettoSubscription ? "Delete Subscription" : "Delete Calendar", role: .destructive) {
                deleteCalendar()
            }
        } message: {
            Text(calendar.isLumettoSubscription
                 ? "Lumetto will stop syncing this feed and remove its cached events from this Mac."
                 : "All events in this calendar will be permanently deleted from its account.")
        }
        .onAppear {
            name.value = calendar.name
            url.value = calendar.subscriptionURL ?? ""
            color.value = store.color(account: calendar.account, calendar: calendar.id)
        }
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
        let localGroups = store.isLocalMode ? store.accountGroups.filter { $0.slug != SubscribedCalendar.accountSlug } : []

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
                    Button("Subscribe to iCal…", systemImage: "link.badge.plus") {
                        activeSheet.value = .subscribe
                    }
                    if !subs.isEmpty {
                        Button("Refresh All", systemImage: "arrow.triangle.2.circlepath") {
                            Task { await store.refreshSubscribedCalendars() }
                        }
                    }
                }
            }

            if store.isLocalMode {
                ForEach(localGroups) { group in
                    Section(group.title) {
                        ForEach(group.calendars) { cal in
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(store.color(account: cal.account, calendar: cal.id))
                                    .frame(width: 10, height: 10)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(cal.name)
                                    if cal.isImmutable == true || cal.writable == false {
                                        Text(cal.isSubscribed == true ? "Subscribed · Read-only" : "Read-only")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if cal.canManageInLumetto {
                                    Button("Edit") { activeSheet.value = .edit(cal) }
                                        .controlSize(.small)
                                    Button {
                                        pendingDelete.value = cal
                                    } label: {
                                        Image(systemName: "trash").foregroundStyle(Color.danger)
                                    }
                                    .buttonStyle(.borderless)
                                    .help("Delete calendar")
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
            if store.isLocalMode && !store.writableCalendarSources().isEmpty {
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
            pendingDelete.value.map { $0.isLumettoSubscription ? "Remove “\($0.name)”?" : "Delete “\($0.name)”?" } ?? "",
            isPresented: Binding(get: { pendingDelete.value != nil }, set: { if !$0 { pendingDelete.value = nil } }),
            presenting: pendingDelete.value
        ) { cal in
            Button(cal.isLumettoSubscription ? "Delete Subscription" : "Delete Calendar", role: .destructive) {
                Task {
                    do {
                        if cal.isLumettoSubscription {
                            await store.deleteSubscribedCalendar(id: cal.id)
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
                 : "All events in this calendar will be permanently deleted from its account.")
        }
        .task { await store.loadCalendars() }
    }
}
