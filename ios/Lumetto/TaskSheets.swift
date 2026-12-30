import SwiftUI

struct ReminderSheet: View {
    let reminder: Reminder
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var listID: String
    @State private var hasDue: Bool
    @State private var allDay: Bool
    @State private var due: Date
    @State private var recurrence: ReminderRecurrence?
    @State private var notes: String
    @State private var completed: Bool
    @State private var confirmDelete = false
    @State private var asking = false

    private var dirty: Bool {
        store.usingEventKit && !EventKitReminders.Changes.from(
            reminder, title: title, listId: listID.isEmpty ? nil : listID, due: hasDue ? due : nil,
            allDay: allDay, notes: notes, completed: completed,
            recurrence: hasDue ? recurrence : nil).isEmpty
    }

    init(reminder: Reminder) {
        self.reminder = reminder
        _title = State(initialValue: reminder.title ?? "")
        _listID = State(initialValue: reminder.listId ?? "")
        _hasDue = State(initialValue: DateParser.parse(reminder.due) != nil)
        _allDay = State(initialValue: reminder.allDay == true)
        _due = State(initialValue: DateParser.parse(reminder.due) ?? .now)
        _recurrence = State(initialValue: reminder.recurrence)
        _notes = State(initialValue: reminder.notes ?? "")
        _completed = State(initialValue: reminder.completed == true)
    }

    var body: some View {
        NavigationStack {
            if store.usingEventKit {
                Form {
                    Section {
                        TextField("Title", text: $title, axis: .vertical).font(.title3.bold())
                        Toggle("Completed", isOn: $completed)
                    }
                    Section {
                        Picker("List", selection: $listID) {
                            ForEach(store.lists) { Text($0.title).tag($0.id) }
                        }
                        Toggle("Due date", isOn: $hasDue)
                            .onChange(of: hasDue) { _, on in if !on { recurrence = nil } }
                        if hasDue {
                            Toggle("All day", isOn: $allDay)
                            DatePicker("Due", selection: $due,
                                       displayedComponents: allDay ? .date : [.date, .hourAndMinute])
                        }
                        if hasDue || recurrence != nil {
                            RecurrenceEditor(recurrence: $recurrence)
                        }
                    }
                    Section {
                        Toggle("Exclude from auto-planning", isOn: Binding(
                            get: { store.isUnplannable(title: title.isEmpty ? (reminder.title ?? "") : title) },
                            set: { store.setUnplannable(title: title.isEmpty ? (reminder.title ?? "") : title, $0) }
                        ))
                    } footer: {
                        Text("Skipped in Organize my day — stays excluded across future repeats.")
                    }
                    if reminder.completed != true {
                        Section { AutoScheduleButton(task: .reminder(reminder)) }
                    }
                    Section { IconRow(title: reminder.title ?? "") }
                    Section("Notes") {
                        TextField("Notes", text: $notes, axis: .vertical).lineLimit(3...10)
                    }
                    Section {
                        Button("Delete reminder", systemImage: "trash", role: .destructive) { confirmDelete = true }
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .close) { if dirty { asking = true } else { dismiss() } }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(role: .confirm) {
                            Task {
                                let ok = await store.updateReminder(
                                    reminder,
                                    title: title,
                                    listId: listID.isEmpty ? nil : listID,
                                    due: hasDue ? due : nil,
                                    allDay: allDay,
                                    notes: notes,
                                    completed: completed,
                                    recurrence: hasDue ? recurrence : nil
                                )
                                if ok { dismiss() }
                            }
                        }
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .confirmationDialog(
                    reminder.recurrence != nil ? "Delete this recurring reminder?" : "Delete this reminder?",
                    isPresented: $confirmDelete,
                    titleVisibility: .visible
                ) {
                    Button("Delete", role: .destructive) {
                        Task { if await store.deleteReminder(reminder) { dismiss() } }
                    }
                } message: {
                    if reminder.recurrence != nil {
                        Text("This removes the reminder and stops all future repeats.")
                    }
                }
            } else {
                Form {
                    Section {
                        Text(reminder.title ?? "Untitled").font(.title3.bold()).textSelection(.enabled)
                        LabeledContent("List", value: reminder.listTitle ?? "Reminders")
                        if let due = TaskItem.reminder(reminder).dueLabel { LabeledContent("Due", value: due) }
                        if let rec = reminder.recurrence { LabeledContent("Repeat", value: rec.summary) }
                        if let notes = reminder.notes, !notes.isEmpty { Text(notes).textSelection(.enabled) }
                    }
                    Section {
                        Toggle("Exclude from auto-planning", isOn: Binding(
                            get: { store.isUnplannable(title: reminder.title ?? "") },
                            set: { store.setUnplannable(title: reminder.title ?? "", $0) }
                        ))
                    } footer: {
                        Text("Skipped in Organize my day — stays excluded across future repeats.")
                    }
                    if reminder.completed != true {
                        Section { AutoScheduleButton(task: .reminder(reminder)) }
                    }
                    Section { IconRow(title: reminder.title ?? "") }
                    Section {
                        Button(reminder.completed == true ? "Reopen" : "Mark complete",
                               systemImage: reminder.completed == true ? "arrow.uturn.backward" : "checkmark.circle") {
                            Task { await mobile.toggle(.reminder(reminder)) }
                            dismiss()
                        }
                        Button("Enable Apple Reminders editing", systemImage: "checklist") {
                            Task { await store.enableEventKit(requestIfUndetermined: true) }
                        }
                    } footer: {
                        Text("Allow Apple Reminders access on this device to edit titles, dates, notes, and lists directly.")
                    }
                }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
            }
        }
        .guardsEdits(dirty, asking: $asking) { dismiss() }
        .presentationDetents([.medium, .large])
    }
}

struct CardSheet: View {
    let card: Card
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var name: String
    @State private var listID: String
    @State private var hasDue: Bool
    @State private var due: Date
    @State private var desc: String
    @State private var confirmArchive = false
    @State private var asking = false

    init(card: Card) {
        self.card = card
        _name = State(initialValue: card.name ?? "")
        _listID = State(initialValue: card.listId ?? "")
        _hasDue = State(initialValue: DateParser.parse(card.due) != nil)
        _due = State(initialValue: DateParser.parse(card.due) ?? .now)
        _desc = State(initialValue: card.desc ?? "")
    }

    private var path: String { "/trello/cards/\(API.escape(card.id))" }
    /// The freshest copy, so ticks show as they happen.
    private var current: Card { store.allCards.first { $0.id == card.id } ?? card }

    /// Only what was edited, so saving never undoes a change made elsewhere.
    private var changes: [String: Any] {
        var out: [String: Any] = [:]
        if name != (card.name ?? "") { out["name"] = name }
        if listID != (card.listId ?? "") { out["listId"] = listID }
        if desc != (card.desc ?? "") { out["desc"] = desc }
        let old = DateParser.parse(card.due)
        if hasDue && due != old { out["due"] = due.ISO8601Format() }
        if !hasDue && old != nil { out["due"] = NSNull() }
        return out
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Card title", text: $name, axis: .vertical).font(.title3.bold())
                    if current.due != nil {
                        Button(current.dueComplete == true ? "Reopen" : "Mark complete",
                               systemImage: current.dueComplete == true ? "checkmark.square.fill" : "square") {
                            Task { await mobile.toggle(.card(current)) }
                        }
                    }
                }
                // Checklists come first: ticking them off is the usual reason to open a card.
                ForEach(current.checklists ?? []) { list in
                    Section(list.name ?? "Checklist") {
                        ForEach(list.items ?? []) { item in
                            Button { Task { await mobile.toggle(item, on: current) } } label: {
                                Label {
                                    Text(item.name ?? "").strikethrough(item.complete == true).foregroundStyle(Color.parchment)
                                } icon: {
                                    Image(systemName: item.complete == true ? "checkmark.square.fill" : "square")
                                        .foregroundStyle(item.complete == true ? Color.personal : .brass)
                                }
                            }
                        }
                    }
                }
                Section {
                    Picker("List", selection: $listID) {
                        ForEach(store.boards) { board in
                            ForEach(board.lists ?? []) { Text("\(board.name) — \($0.name)").tag($0.id) }
                        }
                    }
                    Toggle("Due date", isOn: $hasDue)
                    if hasDue { DatePicker("Due", selection: $due) }
                }
                Section { IconRow(title: current.name ?? "") }
                Section("Description") {
                    TextField("Description", text: $desc, axis: .vertical).lineLimit(3...12)
                }
                TimeblockSection(card: current)
                Section {
                    Toggle("Exclude from auto-planning", isOn: Binding(
                        get: { store.isUnplannable(title: name.isEmpty ? (card.name ?? "") : name) },
                        set: { store.setUnplannable(title: name.isEmpty ? (card.name ?? "") : name, $0) }
                    ))
                } footer: {
                    Text("Skipped in Organize my day — stays excluded across future repeats.")
                }
                if current.dueComplete != true { Section { AutoScheduleButton(task: .card(current)) } }
                NotesSection(itemKey: "card:\(card.id)", title: nil, date: nil)
                Section {
                    if let url = card.shortUrl.flatMap(URL.init(string:)), url.scheme == "https" {
                        Button("Open in Trello", systemImage: "arrow.up.right.square") { openURL(url) }
                    }
                    Button("Archive card", systemImage: "archivebox", role: .destructive) { confirmArchive = true }
                }
            }
            .sensoryFeedback(.success, trigger: mobile.ticks)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { if changes.isEmpty { dismiss() } else { asking = true } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) {
                        let body = changes
                        Task { if await store.write("PATCH", path, body, success: "Card updated") { dismiss() } }
                    }
                    .disabled(changes.isEmpty || name.isEmpty)
                }
            }
            .confirmationDialog("Archive this card?", isPresented: $confirmArchive, titleVisibility: .visible) {
                Button("Archive", role: .destructive) {
                    Task { if await store.write("PATCH", path, ["closed": true], success: "Card archived") { dismiss() } }
                }
            }
        }
        .guardsEdits(!changes.isEmpty, asking: $asking) { dismiss() }
    }
}

// MARK: - Find a time

/// Openings for a task from the server's free-slot finder. Tapping one blocks it on a calendar.
/// Suggested blocks of time, to book what's ticked.
struct PlanSheet: View {
    @StateObject private var model: PlanModel
    @ObservedObject private var entitlements = EntitlementStore.shared
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss

    init(request: PlanRequest) { _model = StateObject(wrappedValue: PlanModel(request)) }

    var body: some View {
        if !entitlements.has(.smartScheduling) {
            PaywallSheet(highlightedFeature: .smartScheduling)
        } else {
            NavigationStack {
                Form {
                    Group { PlanSections(model: model) }.listRowBackground(Color.surface)
                }
                .canvasBackground()
                .navigationTitle(model.request.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                }
                .safeAreaBar(edge: .bottom) {
                    Button { Task { if await model.book(store) { dismiss() } } } label: {
                        Text(model.bookLabel(in: store)).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent).controlSize(.large)
                    .disabled(model.picked.isEmpty || model.booking)
                    .padding(.horizontal).padding(.bottom, 8)
                }
                .task(id: model.key) { await model.load(store) }
            }
            .interactiveDismissDisabled(model.booking)
            .presentationDetents([.large])
        }
    }
}

/// A button that plans time for one task, over whatever sheet it is on.
struct AutoScheduleButton: View {
    let task: TaskItem
    @State private var open = false
    @EnvironmentObject var store: Store

    var body: some View {
        Button { open = true } label: {
            HStack {
                Label("Auto-schedule in blocks", systemImage: "wand.and.stars")
                Spacer()
                ProBadge(feature: .smartScheduling)
            }
        }
        .sheet(isPresented: $open) { PlanSheet(request: .task(task)).environmentObject(store) }
    }
}

struct FindTimeSheet: View {
    let task: TaskItem
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("findTime.minutes") private var minutes = 60
    @AppStorage("findTime.account") private var account = "work"
    @AppStorage("findTime.anyTime") private var anyTime = false
    @StateObject private var model = FindTimeModel()

    var body: some View {
        let isCard: Bool = { if case .card = task { return true }; return false }()
        NavigationStack {
            List {
                Section {
                    Picker("Length", selection: $minutes) {
                        Text("30 min").tag(30)
                        Text("1 hour").tag(60)
                        Text("2 hours").tag(120)
                    }
                    .pickerStyle(.segmented)
                    if !isCard {
                        Picker("Calendar", selection: $account) {
                            if store.isLocalMode && !store.accountGroups.isEmpty {
                                ForEach(store.accountGroups) { group in
                                    Text(group.title).tag(group.slug)
                                }
                            } else {
                                Text("Work").tag("work")
                                Text("Personal").tag("personal")
                            }
                        }
                    }
                    Toggle("Evenings and weekends", isOn: $anyTime)
                } header: {
                    Text(task.title).lineLimit(2)
                }
                .listRowBackground(Color.surface)

                ForEach(model.days, id: \.day) { day, openings in
                    Section(day.formatted(.dateTime.weekday(.wide).month().day())) {
                        ForEach(openings) { opening in
                            Button { model.book(opening, for: task, on: account, store: store) { dismiss() } } label: {
                                LabeledContent {
                                    Image(systemName: "plus.circle.fill").font(.title3).foregroundStyle(Color.brass)
                                } label: {
                                    Text("\(opening.start.clock) – \(opening.end.clock)").monospacedDigit()
                                }
                            }
                            .tint(.parchment)
                            .accessibilityHint(isCard ? "Sets this card's due time on your timeline" : "Blocks this time on your calendar")
                        }
                    }
                    .listRowBackground(Color.surface)
                }
            }
            .canvasBackground()
            .disabled(model.booking)
            .overlay(alignment: .bottom) {
                Group {
                    if let problem = model.problem {
                        ContentUnavailableView("Couldn’t find a time", systemImage: "exclamationmark.triangle", description: Text(problem))
                    } else if model.openings == nil {
                        ProgressView("Checking calendars…")
                    } else if model.openings?.isEmpty == true {
                        ContentUnavailableView("No openings", systemImage: "calendar.badge.exclamationmark",
                                               description: Text("Try a shorter block or include evenings and weekends."))
                    }
                }
                .frame(height: 260)
            }
            .navigationTitle("Find a time")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .task(id: "\(minutes) \(anyTime)") { await model.load(store, minutes: minutes, anyTime: anyTime) { dismiss() } }
        }
        .presentationDetents([.medium, .large])
    }
}
