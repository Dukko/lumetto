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
        SheetShell(title: "Find a time for “\(task.title)”") {
            Picker("Length", selection: $minutes) {
                Text("30 min").tag(30)
                Text("1 hour").tag(60)
                Text("2 hours").tag(120)
            }
            .pickerStyle(.segmented)
            Picker("Calendar", selection: $account) {
                Text("Work").tag("work")
                Text("Personal").tag("personal")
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
                        .accessibilityHint("Blocks this time on your calendar")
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
        ("Actions", [("R, ⌘R, or ⇧⌘R", "Force refresh"), ("S, / or ⇧⌘F", "Search the vault"), ("G or ⇧⌘G", "Got time?"),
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
