import SwiftUI

struct SidebarView: View {
    @EnvironmentObject var store: Store
    @StateObject private var expandHidden = Box(false)
    @StateObject private var pendingDelete = Box<CalendarInfo?>(nil)

    var body: some View {
        List {
            Section { MiniMonth() }
            Section("Calendars & Sources") {
                if store.isLocalMode {
                    if store.accountGroups.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("No calendars loaded yet.").font(.caption).foregroundStyle(.secondary)
                            Button("Connect Apple Calendars") {
                                Task { await store.startLocalCalendars(requestIfUndetermined: true) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    } else {
                        ForEach(store.accountGroups) { group in
                            DisclosureGroup { CalendarChoices(account: group.slug, pendingDelete: $pendingDelete.value) } label: {
                                accountGroupRow(group)
                            }
                        }
                    }
                } else {
                    DisclosureGroup { CalendarChoices(account: ICloudCalendars.account, pendingDelete: $pendingDelete.value) } label: { ICloudToggle() }
                    DisclosureGroup { CalendarChoices(account: "work", pendingDelete: $pendingDelete.value) } label: {
                        sourceRow(.work, "Work", "Self-hosted", store.color(account: "work", calendar: "primary"))
                    }
                    DisclosureGroup { CalendarChoices(account: "personal", pendingDelete: $pendingDelete.value) } label: {
                        sourceRow(.personal, "Personal", "Self-hosted", store.color(account: "personal", calendar: "primary"))
                    }
                    if !store.subscribedCalendars.isEmpty {
                        DisclosureGroup { CalendarChoices(account: SubscribedCalendar.accountSlug, pendingDelete: $pendingDelete.value) } label: {
                            Toggle(isOn: Binding(
                                get: { !store.hiddenAccounts.contains(SubscribedCalendar.accountSlug) },
                                set: { on in
                                    if on { store.hiddenAccounts.remove(SubscribedCalendar.accountSlug) }
                                    else { store.hiddenAccounts.insert(SubscribedCalendar.accountSlug) }
                                }
                            )) {
                                VStack(alignment: .leading) {
                                    Text("Subscribed")
                                    Text("\(store.subscribedCalendars.count) iCal feed\(store.subscribedCalendars.count == 1 ? "" : "s")")
                                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                }
                            }
                            .toggleStyle(.checkbox)
                            .tint(store.subscribedCalendars.first.map { store.color(account: SubscribedCalendar.accountSlug, calendar: $0.id) } ?? .personal)
                        }
                    }
                }
                DisclosureGroup { ReminderChoices() } label: {
                    sourceRow(.reminders, "Apple Reminders",
                              store.usingEventKit
                                  ? "\(store.reminders.filter { $0.completed != true }.count) open · On-device"
                                  : (store.data.reminders?.error != nil ? "Offline" : "\(store.reminders.filter { $0.completed != true }.count) open"), .reminder)
                }
                DisclosureGroup { TrelloChoices() } label: {
                    sourceRow(.trello, "Trello Dated",
                              store.data.trello?.error != nil ? "Offline"
                                  : ["\(store.cards.filter { $0.due != nil && $0.dueComplete != true }.count) dated", store.trelloListSummary]
                                      .compactMap { $0 }.joined(separator: " · "), .brass)
                }
            }
            if !store.hiddenEvents.isEmpty {
                Section("Hidden (\(store.hiddenEvents.count))", isExpanded: $expandHidden.value) { HiddenEventRows() }
            }
            // Only what needs attention. Everything working stays out of the way.
            let broken = brokenConnections
            if !broken.isEmpty {
                Section("Connections") {
                    ForEach(broken, id: \.0) { name, state in
                        LabeledContent(name) { Text(state).foregroundStyle(Color.brass) }.font(.callout)
                    }
                    ConnectionsButton(title: "Fix in Settings…").font(.callout)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                HStack {
                    Menu {
                        Button("Subscribe to iCal…", systemImage: "link.badge.plus") {
                            store.editor = .subscribeCalendar
                        }
                        if !store.writableCalendarSources().isEmpty || !store.manageableGoogleAccounts().isEmpty {
                            Button("New Calendar…", systemImage: "calendar.badge.plus") {
                                store.editor = .newCalendar
                            }
                        }
                        if !store.allSubscribedCalendars.isEmpty {
                            Button("Refresh Subscriptions", systemImage: "arrow.triangle.2.circlepath") {
                                Task { await store.refreshSubscribedCalendars() }
                            }
                        }
                        Divider()
                        Button("Manage Calendars…", systemImage: "slider.horizontal.3") {
                            store.editor = .manageCalendars
                        }
                    } label: {
                        Label("Manage Calendars…", systemImage: "plus.circle")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
            }
            .background(.bar)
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

    private func accountGroupRow(_ group: CalendarAccountGroup) -> some View {
        let color = group.calendars.first.map { store.color(account: group.slug, calendar: $0.id) } ?? .personal
        return Toggle(isOn: Binding(
            get: { !store.hiddenAccounts.contains(group.slug) },
            set: { on in
                if on { store.hiddenAccounts.remove(group.slug) } else { store.hiddenAccounts.insert(group.slug) }
            }
        )) {
            VStack(alignment: .leading) {
                Text(group.title)
                Text("\(group.calendars.count) calendar\(group.calendars.count == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .toggleStyle(.checkbox)
        .tint(color)
    }

    private func sourceRow(_ source: Source, _ name: String, _ detail: String, _ color: Color) -> some View {
        Toggle(isOn: Binding(get: { !store.hidden.contains(source) }, set: { on in
            if on { store.hidden.remove(source) } else { store.hidden.insert(source) }
        })) {
            VStack(alignment: .leading) {
                Text(name)
                Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .toggleStyle(.checkbox)
        .tint(color)
    }

    private var brokenConnections: [(String, String)] {
        if store.isLocalMode { return [] }
        let status = store.data.status
        let all: [(String, Bool?, String)] = [
            ("GCal · Work", status?.google?.accounts?["work"]?.connected, "iCal only"),
            ("GCal · Personal", status?.google?.accounts?["personal"]?.connected, "iCal only"),
            ("Apple Reminders", store.usingEventKit ? true : status?.eventkit?.connected, "Sign in"),
            ("Trello", status?.trello?.configured, "Not set"),
            ("Vault", status?.obsidian?.connected, "Offline"),
        ]
        return all.compactMap { $0.1 == false ? ($0.0, $0.2) : nil }
    }
}

/// A checkbox for one calendar or list.
private struct ShownToggle: View {
    let key: String, name: String
    @EnvironmentObject var store: Store

    var body: some View {
        Toggle(name, isOn: Binding(get: { store.isShown(key) }, set: { store.setShown(key, $0) }))
            .toggleStyle(.checkbox)
    }
}

/// Switches iCloud calendars on, which asks for Calendar access the first time.
struct ICloudToggle: View {
    @EnvironmentObject var store: Store

    var body: some View {
        Toggle(isOn: Binding(get: { store.useICloud }, set: { on in Task { await store.setUseICloud(on) } })) {
            VStack(alignment: .leading) {
                Text("iCloud")
                Text("On-device").font(.caption).foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.checkbox)
    }
}

struct CalendarChoices: View {
    let account: String
    var pendingDelete: Binding<CalendarInfo?>? = nil
    var onEdit: ((CalendarInfo) -> Void)? = nil
    @EnvironmentObject var store: Store

    var body: some View {
        let icloud = !store.isLocalMode && account == ICloudCalendars.account
        let subscribed = !store.isLocalMode && account == SubscribedCalendar.accountSlug
        let mine = icloud
            ? store.iCloudCalendars
            : (subscribed ? store.subscribedCalendars : store.calendars.filter { $0.account == account })
        Group {
            if mine.isEmpty {
                Text(!icloud ? "Calendars haven't loaded."
                     : store.useICloud ? "No iCloud calendars found. Check Calendar access for Lumetto in System Settings."
                     : "Turn iCloud on to choose its calendars.").font(.caption).foregroundStyle(.secondary)
                    // The sidebar would cut it off on one line.
                    .fixedSize(horizontal: false, vertical: true).lineLimit(4)
            }
            ForEach(mine) { calendar in
                let visible = store.isCalendarVisible(calendar)
                let muted = store.isCalendarMuted(calendar)
                let row = HStack(spacing: 4) {
                    ShownToggle(key: Store.calendarKey(account, calendar.id), name: calendar.name)
                        .tint(store.color(account: account, calendar: calendar.id))
                    Spacer(minLength: 4)
                    if visible && muted {
                        Image(systemName: "bell.slash")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .help("Notifications muted")
                            .accessibilityLabel("Notifications muted")
                    }
                    CalendarColorPicker(account: account, calendar: calendar)
                }
                row.contextMenu {
                    if visible {
                        Button(
                            muted ? "Enable Notifications" : "Mute Notifications",
                            systemImage: muted ? "bell" : "bell.slash"
                        ) {
                            store.setNotificationsEnabled(muted, for: calendar)
                            Task { await Alerts.shared.plan() }
                        }
                    }
                    if calendar.canManageInLumetto {
                        if visible { Divider() }
                        if calendar.isLumettoSubscription {
                            Button("Edit Subscription…", systemImage: "pencil") {
                                if let onEdit { onEdit(calendar) } else { store.editor = .editCalendar(calendar) }
                            }
                            Button("Refresh Subscriptions", systemImage: "arrow.triangle.2.circlepath") {
                                Task { await store.refreshSubscribedCalendars() }
                            }
                            if let pendingDelete {
                                Divider()
                                Button("Delete Subscription…", systemImage: "trash", role: .destructive) {
                                    pendingDelete.wrappedValue = calendar
                                }
                            }
                        } else if calendar.isGoogleManaged {
                            Button("Edit Calendar…", systemImage: "pencil") {
                                if let onEdit { onEdit(calendar) } else { store.editor = .editCalendar(calendar) }
                            }
                            if let pendingDelete, calendar.canUnsubscribeInGoogle {
                                Divider()
                                Button("Unsubscribe…", systemImage: "trash", role: .destructive) {
                                    pendingDelete.wrappedValue = calendar
                                }
                            }
                        } else {
                            Button("Edit Calendar…", systemImage: "pencil") {
                                if let onEdit { onEdit(calendar) } else { store.editor = .editCalendar(calendar) }
                            }
                            if let pendingDelete {
                                Divider()
                                Button("Delete Calendar…", systemImage: "trash", role: .destructive) {
                                    pendingDelete.wrappedValue = calendar
                                }
                            }
                        }
                    }
                }
            }
        }
        .task { await store.loadCalendars() }
    }
}

private struct CalendarColorPicker: View {
    let account: String, calendar: CalendarInfo
    @EnvironmentObject var store: Store

    var body: some View {
        let key = "\(account)/\(calendar.id)"
        if store.calendarColors[key] != nil {
            Button("Use original color", systemImage: "arrow.uturn.backward") { store.calendarColors[key] = nil }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help("Use the color from Google")
        }
        ColorPicker("Color of \(calendar.name)", selection: Binding(
            get: { store.color(account: account, calendar: calendar.id) },
            set: { color in
                guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
                let byte = { (part: CGFloat) in Int((min(max(part, 0), 1) * 255).rounded()) }
                let hex = String(format: "#%02x%02x%02x", byte(rgb.redComponent), byte(rgb.greenComponent),
                                 byte(rgb.blueComponent))
                if hex != (store.calendarColors[key] ?? calendar.color?.lowercased()) { store.calendarColors[key] = hex }
            }), supportsOpacity: false)
            .labelsHidden()
    }
}

struct ReminderChoices: View {
    @EnvironmentObject var store: Store

    var body: some View {
        if store.lists.isEmpty { Text("No lists yet.").font(.caption).foregroundStyle(.secondary) }
        ForEach(store.lists) {
            ShownToggle(key: Store.reminderKey($0.id), name: $0.title).tint(Color.reminderList($0.id))
        }
    }
}

struct TrelloChoices: View {
    @EnvironmentObject var store: Store

    var body: some View {
        if store.boards.isEmpty { Text("No boards yet.").font(.caption).foregroundStyle(.secondary) }
        ForEach(store.boards) { board in
            HStack {
                Text(board.name).font(.caption.bold()).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button(store.allShown(board) ? "None" : "All") { store.setShown(board, !store.allShown(board)) }
                    .buttonStyle(.link).font(.caption)
                    .help("\(store.allShown(board) ? "Hide" : "Show") every list on \(board.name)")
            }
            ForEach(board.lists ?? []) { ShownToggle(key: Store.trelloKey($0.id), name: $0.name) }
        }
    }
}

struct MiniMonth: View {
    @EnvironmentObject var store: Store

    var body: some View {
        let cal = Calendar.current
        let first = cal.dateInterval(of: .month, for: store.miniMonth)!.start
        let gridStart = cal.date(byAdding: .day, value: 1 - cal.component(.weekday, from: first), to: first)!
        // One-off events only: with repeats and tasks, every day had a dot.
        let dots = Set(store.events.filter { $0.isHiddenPreview != true && !$0.isRepeating && !$0.isWorkLocation && !$0.isDeclined }
            .compactMap(\.startDate).map { cal.startOfDay(for: $0) })
        VStack(spacing: 6) {
            HStack {
                Text(first.formatted(.dateTime.month(.wide).year())).font(.headline)
                Spacer()
                Button { step(-1) } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Previous month")
                Button { step(1) } label: { Image(systemName: "chevron.right") }.accessibilityLabel("Next month")
            }
            .buttonStyle(.borderless)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 2) {
                ForEach(Array(["S", "M", "T", "W", "T", "F", "S"].enumerated()), id: \.offset) {
                    Text($0.element).font(.caption2).foregroundStyle(.secondary)
                }
                // Offset by 7 so these IDs don't collide with the weekday letters above.
                ForEach(7..<49, id: \.self) { i in
                    let day = cal.date(byAdding: .day, value: i - 7, to: gridStart)!
                    let today = cal.isDateInToday(day)
                    Button { store.jump(to: day) } label: {
                        VStack(spacing: 1) {
                            Text("\(cal.component(.day, from: day))").font(.caption).monospacedDigit()
                                .foregroundStyle(today ? Color.canvas : cal.isDate(day, equalTo: first, toGranularity: .month) ? Color.primary : Color.secondary)
                                .frame(width: 20, height: 18)
                                .background(today ? Color.brass : .clear, in: Circle())
                            Circle().fill(dots.contains(day) ? Color.brass : .clear).frame(width: 3, height: 3)
                        }
                        .frame(maxWidth: .infinity)
                        .background(store.days.contains(day) ? Color.brass.opacity(0.16) : .clear)
                    }
                    .buttonStyle(.plain)
                    .taskDrop(on: day, store: store)
                }
            }
        }
    }

    private func step(_ months: Int) {
        store.miniMonth = Calendar.current.date(byAdding: .month, value: months, to: store.miniMonth)!
    }
}
