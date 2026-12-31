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

/// Unified full-range search across events (past 6 months & next year), reminders, Trello cards,
/// and Vault notes, plus jump-to-date on macOS (F or ⌘K). Uses Box/@StateObject (no @State in SPM).
struct CalendarSearchView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @StateObject private var query = Box("")
    @StateObject private var scope = Box(SearchScope.all)
    @StateObject private var results = Box(Store.UnifiedSearchResults())
    @StateObject private var searching = Box(false)
    @StateObject private var jumpDate = Box(Date.now)
    @StateObject private var openNotePath = Box<String?>(nil)
    @SwiftUI.FocusState private var searchFocused: Bool

    private var trimmed: String { query.value.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        SheetShell(title: "Search & Jump to Date") {
            Section {
                SheetField(label: "Search", text: $query.value, prompt: Text("Events, tasks, or vault notes…"))
                    .focused($searchFocused)
                Picker("Scope", selection: $scope.value) {
                    ForEach(SearchScope.allCases) { s in
                        Text(s.rawValue).tag(s)
                    }
                }
                .pickerStyle(.segmented)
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
                if searching.value {
                    Section {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Searching full history…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                let matchedEvents = results.value.events
                let matchedTasks = results.value.reminders.map(TaskItem.reminder) + results.value.cards.map(TaskItem.card)
                let matchedNotes = results.value.notes
                if !searching.value && results.value.isEmpty {
                    Section {
                        Text("No matches for “\(trimmed)”.")
                            .foregroundStyle(.secondary)
                    }
                }
                if !matchedEvents.isEmpty {
                    Section("Events (\(matchedEvents.count))") {
                        ForEach(matchedEvents, id: \.key) { event in
                            Button {
                                if let start = event.startDate { store.jump(to: start) }
                                store.editor = .event(event)
                            } label: {
                                HStack(spacing: 8) {
                                    Circle().fill(event.tint).frame(width: 8, height: 8)
                                    VStack(alignment: .leading, spacing: 1) {
                                        HStack(spacing: 5) {
                                            Text(event.summary ?? "Untitled").lineLimit(1)
                                            if event.meetingURL != nil {
                                                Image(systemName: "video.fill")
                                                    .font(.caption2)
                                                    .foregroundStyle(Color.brass)
                                            }
                                        }
                                        Text(eventSubtitle(event))
                                            .font(.caption)
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if !matchedTasks.isEmpty {
                    Section("Tasks (\(matchedTasks.count))") {
                        ForEach(matchedTasks) { task in
                            Button {
                                switch task {
                                case .reminder(let r): store.editor = .reminder(r)
                                case .card(let c): store.editor = .card(c)
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Circle().fill(task.tint).frame(width: 8, height: 8)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(task.title).strikethrough(task.done).lineLimit(1)
                                        Text(taskSubtitle(task))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if !matchedNotes.isEmpty {
                    Section("Notes (\(matchedNotes.count))") {
                        ForEach(matchedNotes) { note in
                            Button {
                                openNotePath.value = note.relPath
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "doc.text")
                                        .font(.caption)
                                        .foregroundStyle(Color.brass)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(note.title ?? note.relPath).lineLimit(1)
                                        let meta = [note.folder, note.date].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                                        if !meta.isEmpty {
                                            Text(meta)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        if let snippet = note.snippet, !snippet.isEmpty {
                                            Text(snippet)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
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
            }
        } actions: {
            Spacer()
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .frame(minHeight: 420, maxHeight: 660)
        .defaultFocus($searchFocused, true)
        .task { searchFocused = true }
        .task(id: "\(query.value)|\(scope.value.rawValue)") {
            let q = trimmed
            guard !q.isEmpty else {
                results.value = Store.UnifiedSearchResults()
                searching.value = false
                return
            }
            results.value = store.quickLocalSearch(query: q, scope: scope.value)
            searching.value = true
            do {
                try await Task.sleep(for: .milliseconds(250))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            let full = await store.unifiedSearch(query: q, scope: scope.value)
            guard !Task.isCancelled else { return }
            results.value = full
            searching.value = false
        }
        .sheet(isPresented: Binding(
            get: { openNotePath.value != nil },
            set: { if !$0 { openNotePath.value = nil } }
        )) {
            if let notePath = openNotePath.value {
                NoteReader(
                    path: notePath,
                    pinTarget: nil,
                    back: { openNotePath.value = nil },
                    isPinned: false,
                    togglePin: {},
                    backLabel: "Back to Search"
                )
                .environmentObject(store)
                .padding()
                .frame(minWidth: 520, minHeight: 460)
            }
        }
    }

    private func taskSubtitle(_ task: TaskItem) -> String {
        guard let due = task.due else { return task.context }
        let when = task.allDay
            ? due.formatted(.dateTime.month(.abbreviated).day().year())
            : due.formatted(date: .abbreviated, time: .shortened)
        return task.context.isEmpty ? when : "\(when) · \(task.context)"
    }

    private func eventSubtitle(_ event: Event) -> String {
        var parts: [String] = []
        if let start = event.startDate {
            parts.append(
                event.allDay == true
                    ? start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
                    : start.formatted(date: .abbreviated, time: .shortened)
            )
        }
        if let loc = event.location, !loc.isEmpty, event.meetingURL?.absoluteString != loc {
            parts.append(loc)
        } else if let calName = event.calendarName, !calName.isEmpty {
            parts.append(calName)
        }
        return parts.joined(separator: " · ")
    }
}
