import SwiftUI

/// Pick how long you have and get the tasks that fit, soonest first.
struct GotTimeView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("gotTimeMinutes") private var budget = 15
    /// Raised when an estimate changes, so the list is worked out again.
    @StateObject private var changes = Box(0)

    var body: some View {
        let _ = changes.value
        let (all, now, ahead, unsure) = store.gotTime(budget)
        VStack(spacing: 0) {
            Picker("Time you have", selection: $budget) {
                ForEach([5, 15, 30, 60], id: \.self) { Text("\($0) min").tag($0) }
            }
            .pickerStyle(.segmented).padding(16)
            List {
                section("Fits now", now)
                section("Get ahead", ahead)
                section("Not sure how long", unsure)
            }
            .overlay {
                if now.isEmpty && ahead.isEmpty && unsure.isEmpty {
                    ContentUnavailableView("Nothing fits \(budget) minutes", systemImage: "hourglass")
                }
            }
            .overlay(alignment: .bottom) { ToastView().padding(8) }
            Divider()
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(16)
        }
        .frame(width: 460, height: 560)
        // One at a time: the list fills in as the guesses arrive.
        .task(id: all.map(\.id)) {
            for task in all {
                if Task.isCancelled { return }
                if GotTime.estimate(task.title, notes: task.notes) == nil {
                    await GotTime.guess(task.title, notes: task.notes)
                    changes.value += 1
                }
            }
        }
    }

    @ViewBuilder private func section(_ title: String, _ tasks: [TaskItem]) -> some View {
        if !tasks.isEmpty {
            Section(title) {
                ForEach(tasks) { task in
                    HStack(spacing: 8) {
                        CheckButton(task: task)
                        Button { open(task) } label: {
                            GlyphTitle(title: task.title).lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        estimateMenu(task)
                    }
                    .contextMenu { TaskMenu(task: task) }
                }
            }
        }
    }

    private func open(_ task: TaskItem) {
        switch task {
        case .reminder(let r): store.editor = .reminder(r)
        case .card(let c): store.editor = .card(c)
        }
    }

    /// The estimate, clicked to correct it.
    private func estimateMenu(_ task: TaskItem) -> some View {
        let known = GotTime.estimate(task.title, notes: task.notes)
        return Menu(known.map { GotTime.label($0.minutes, guess: $0.guess) } ?? "…") {
            ForEach([5, 15, 30, 60, GotTime.long], id: \.self) { minutes in
                Button(minutes == GotTime.long ? "Over an hour" : "\(minutes) minutes") {
                    GotTime.choose(minutes, for: task.title)
                    changes.value += 1
                }
            }
        }
        .fixedSize()
        .accessibilityLabel("Time estimate for \(task.title)")
    }
}

/// Openings on your calendars for one task.
struct FindTimeView: View {
    let task: TaskItem
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("findTime.minutes") private var minutes = 60
    @AppStorage("findTime.account") private var account = "work"
    @AppStorage("findTime.anyTime") private var anyTime = false
    @StateObject private var model = FindTimeModel()

    var body: some View {
        let isCard: Bool = { if case .card = task { return true }; return false }()
        SheetShell(title: "Find a time for “\(task.title)”") {
            Picker("Length", selection: $minutes) {
                Text("30 min").tag(30)
                Text("1 hour").tag(60)
                Text("2 hours").tag(120)
            }
            .pickerStyle(.segmented)
            if !isCard {
                Picker("Calendar", selection: $account) {
                    Text("Work").tag("work")
                    Text("Personal").tag("personal")
                }
            }
            Toggle("Evenings and weekends", isOn: $anyTime)
            if let problem = model.problem {
                Text("Couldn’t find a time: \(problem)").foregroundStyle(Color.danger)
            } else if model.openings == nil {
                ProgressView("Checking calendars…")
            } else if model.openings?.isEmpty == true {
                Text("No openings. Try a shorter block or include evenings and weekends.").foregroundStyle(.secondary)
            }
            ForEach(model.days, id: \.day) { day, openings in
                Section(day.formatted(.dateTime.weekday(.wide).month().day())) {
                    ForEach(openings) { opening in
                        Button { model.book(opening, for: task, on: account, store: store) { dismiss() } } label: {
                            LabeledContent {
                                Image(systemName: "plus.circle.fill").foregroundStyle(Color.brass)
                            } label: {
                                Text("\(opening.start.clock) – \(opening.end.clock)").monospacedDigit()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(isCard ? "Sets this card's due time on your timeline" : "Blocks this time on your calendar")
                    }
                }
            }
            .disabled(model.booking)
        } actions: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .interactiveDismissDisabled(model.booking)
        .task(id: "\(minutes) \(anyTime)") { await model.load(store, minutes: minutes, anyTime: anyTime) { dismiss() } }
    }
}

/// Every shortcut in one list, opened with ?.
struct ShortcutsView: View {
    @Environment(\.dismiss) private var dismiss

    private let groups: [(String, [(String, String)])] = [
        ("New", [("N or ⌘N", "Quick capture"), ("C", "New event"), ("O or ⇧⌘O", "Out of office")]),
        ("Move around", [("T or ⌘T", "Today"), ("[ ] or ⌘[ ⌘]", "Previous or next"), ("J / K", "One day forward or back"),
                         ("1 or D, 3, 5, 7 or W", "Days shown"), ("⌘1, ⌘3, ⌘5, ⌘7", "Days shown")]),
        ("Panels", [("\\", "Sidebar"), (".", "Tasks"), ("A or ⌘J", "Assistant")]),
        ("Actions", [("F or ⌘K", "Search & jump to date"), ("L", "Toggle Lamp Focus (next 3 hours)"), ("R, ⌘R, or ⇧⌘R", "Force refresh"), ("S, / or ⇧⌘F", "Search the vault"), ("G or ⇧⌘G", "Got time?"),
                     ("⇧⌘D", "Organize my day"), ("⌘Z", "Undo the last drag"), ("?", "This list")]),
    ]

    var body: some View {
        SheetShell(title: "Keyboard Shortcuts") {
            ForEach(groups, id: \.0) { name, rows in
                Section(name) {
                    ForEach(rows, id: \.0) { keys, what in
                        LabeledContent(what) { Text(keys).monospaced() }
                    }
                }
            }
        } actions: {
            Spacer()
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
        }
    }
}

/// Quick search across loaded events/tasks plus jump-to-date on macOS (F or ⌘K).
struct CalendarSearchView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @StateObject private var query = Box("")
    @StateObject private var jumpDate = Box(Date.now)
    @SwiftUI.FocusState private var searchFocused: Bool

    private var trimmed: String { query.value.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var matchedEvents: [Event] {
        guard !trimmed.isEmpty else { return [] }
        let q = trimmed.lowercased()
        return store.events
            .filter {
                ($0.summary ?? "").lowercased().contains(q)
                    || ($0.location ?? "").lowercased().contains(q)
                    || ($0.calendarName ?? "").lowercased().contains(q)
            }
            .sorted { ($0.startDate ?? .distantFuture) < ($1.startDate ?? .distantFuture) }
            .prefix(20)
            .map { $0 }
    }

    private var matchedTasks: [TaskItem] {
        guard !trimmed.isEmpty else { return [] }
        let q = trimmed.lowercased()
        let all = store.allReminders.map(TaskItem.reminder) + store.allCards.map(TaskItem.card)
        return all
            .filter { $0.title.lowercased().contains(q) || $0.context.lowercased().contains(q) }
            .prefix(15)
            .map { $0 }
    }

    var body: some View {
        SheetShell(title: "Search & Jump to Date") {
            Section {
                SheetField(label: "Search", text: $query.value, prompt: Text("Events, reminders, or cards…"))
                    .focused($searchFocused)
                HStack {
                    DatePicker("Jump to date", selection: $jumpDate.value, displayedComponents: .date)
                    Button("Go") {
                        store.jump(to: jumpDate.value)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            if !trimmed.isEmpty {
                let events = matchedEvents
                let tasks = matchedTasks
                if events.isEmpty && tasks.isEmpty {
                    Text("No matches for “\(trimmed)” in the loaded range.")
                        .foregroundStyle(.secondary)
                }
                if !events.isEmpty {
                    Section("Events") {
                        ForEach(events, id: \.key) { event in
                            Button {
                                if let start = event.startDate { store.jump(to: start) }
                                store.editor = .event(event)
                            } label: {
                                HStack(spacing: 8) {
                                    Circle().fill(event.tint).frame(width: 8, height: 8)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(event.summary ?? "Untitled").lineLimit(1)
                                        if let start = event.startDate {
                                            Text(event.allDay == true
                                                 ? start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
                                                 : start.formatted(date: .abbreviated, time: .shortened))
                                                .font(.caption)
                                                .monospacedDigit()
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if !tasks.isEmpty {
                    Section("Tasks") {
                        ForEach(tasks) { task in
                            Button {
                                switch task {
                                case .reminder(let r): store.editor = .reminder(r)
                                case .card(let c): store.editor = .card(c)
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Circle().fill(task.tint).frame(width: 8, height: 8)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(task.title).lineLimit(1)
                                        Text(task.context).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        } actions: {
            Spacer()
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .defaultFocus($searchFocused, true)
        .task { searchFocused = true }
    }
}
