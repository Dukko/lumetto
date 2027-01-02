import SwiftUI
import UniformTypeIdentifiers

struct InspectorRailView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var agent = AgentModel.shared
    @ObservedObject private var entitlements = EntitlementStore.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("Panel", selection: $store.showAgent) {
                    Text("Tasks").tag(false)
                    Text("Assistant").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer(minLength: 4)
                if store.showAgent {
                    if entitlements.has(.aiAssistant) {
                        AgentModelMenu()
                            .controlSize(.small)
                        Button("New chat", systemImage: "square.and.pencil") { agent.clear() }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .disabled(agent.messages.isEmpty)
                            .help("New chat")
                    } else {
                        ProBadge(feature: .aiAssistant)
                    }
                } else {
                    Button { store.editor = .plan(.day(window: nil)) } label: {
                        HStack(spacing: 4) {
                            Label("Organize", systemImage: "wand.and.stars")
                            ProBadge(feature: .smartScheduling)
                        }
                    }
                    .controlSize(.small)
                    .lineLimit(1)
                    .help("Suggest times for your tasks today (⇧⌘D)")
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 8)
            Divider()
            if store.showAgent {
                AgentView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                RailView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

struct RailView: View {
    @EnvironmentObject var store: Store
    @StateObject private var search = Box("")
    @StateObject private var newTitle = Box("")
    @StateObject private var newKind = Box("reminder")

    private var items: [TaskItem] { store.queue(matching: search.value) }

    var body: some View {
        let all = items
        let dated = all.filter { $0.due != nil }.sorted { ($0.done ? 1 : 0, $0.due!) < ($1.done ? 1 : 0, $1.due!) }
        let undated = all.filter { $0.due == nil }.sorted { ($0.done ? 1 : 0, $0.title) < ($1.done ? 1 : 0, $1.title) }
        VStack(alignment: .leading, spacing: 8) {
            Picker("Source", selection: $store.railSource) {
                ForEach(RailSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            HStack {
                TextField("Filter tasks or cards…", text: $search.value)
                    .textFieldStyle(.roundedBorder)
                filterMenu
            }
            Text(store.undatedOnly ? "\(undated.count) undated (filtered)" : "\(dated.count) dated · \(undated.count) undated")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            tasks(dated: dated, undated: undated)
            HStack {
                Picker("New item type", selection: $newKind.value) {
                    Text("Reminder").tag("reminder")
                    Text("Trello").tag("trello")
                }
                .labelsHidden().fixedSize()
                TextField("Add and press Return", text: $newTitle.value).textFieldStyle(.roundedBorder).onSubmit(add)
            }
        }
        .padding(10)
    }

    private var filterMenu: some View {
        let filtered = store.scope != "all" || store.showDone || store.undatedOnly
        return Menu {
            Toggle("Show done", isOn: $store.showDone)
            Toggle("Undated only", isOn: $store.undatedOnly)
            Picker("List or board", selection: $store.scope) {
                Text("All lists & boards").tag("all")
                Section("Apple Reminders") { ForEach(store.shownLists) { Text($0.title).tag("rem:" + $0.id) } }
                Section("Trello Boards") { ForEach(store.shownBoards) { Text($0.name).tag("board:" + $0.id) } }
                Section("Trello Lists") {
                    ForEach(store.shownBoards) { board in
                        ForEach(board.lists ?? []) { Text("\(board.name) / \($0.name)").tag("list:" + $0.id) }
                    }
                }
            }
        } label: {
            Label("Filter", systemImage: filtered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .labelStyle(.iconOnly)
        .menuStyle(.button)
        .fixedSize()
        .help("Lists, boards and done items")
    }

    @ViewBuilder private func tasks(dated: [TaskItem], undated: [TaskItem]) -> some View {
        let grouped = Dictionary(grouping: dated) { Bucket.of($0.due!) }
        List {
            notices
            ForEach(store.undatedOnly ? [] : Bucket.allCases, id: \.self) { bucket in
                let rows = grouped[bucket] ?? []
                if !rows.isEmpty {
                    Section {
                        ForEach(rows) { TaskRow(task: $0, overdue: bucket == .overdue && !$0.done) }
                    } header: {
                        HStack {
                            Text("\(bucket.rawValue)  \(rows.count)")
                            Spacer()
                            // What is listed here, so a filter narrows the move too.
                            let movable = rows.filter { !$0.done && store.canReschedule($0) }
                            if bucket == .overdue && !movable.isEmpty {
                                Button("Move \(movable.count) to Today") { Task { await store.moveToToday(movable) } }
                                    .buttonStyle(.link)
                            }
                        }
                    }
                }
            }
            if dated.isEmpty && !store.undatedOnly {
                if search.value.trimmingCharacters(in: .whitespaces).isEmpty {
                    AllClearLampView()
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("No matching dated tasks", systemImage: "calendar.badge.clock")
                            .font(.subheadline.weight(.medium))
                        Text("Drag an undated item onto the calendar to schedule it.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                }
            }
            Section {
                if store.undatedOpen || store.undatedOnly {
                    ForEach(undated.prefix(store.undatedLimit)) { TaskRow(task: $0) }
                    if undated.count > store.undatedLimit {
                        Button("Show more (\(undated.count - store.undatedLimit) remaining)") { store.undatedLimit += 60 }
                    }
                }
            } header: {
                Button { if !store.undatedOnly { store.undatedOpen.toggle() } } label: {
                    HStack {
                        Text("Undated · \(undated.count)")
                        Spacer()
                        if !store.undatedOnly { Text(store.undatedOpen ? "Hide" : "Show") }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder private var notices: some View {
        if store.railSource != .trello && store.remindersOffline, let error = store.data.reminders?.error {
            Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Color.brass)
        }
        if store.railSource != .reminders, let error = store.data.trello?.error {
            Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Color.brass)
        }
    }

    /// Adds to the list picked in the filter, or the first one.
    private func add() {
        let title = newTitle.value.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return }
        let scope = store.scope
        let path: String
        var body: [String: Any]
        if newKind.value == "reminder" {
            if store.usingEventKit {
                let targetList = scope.hasPrefix("rem:") ? String(scope.dropFirst(4)) : nil
                Task {
                    if await store.createReminder(title: title, listId: targetList, due: nil) { newTitle.value = "" }
                }
                return
            }
            path = "/reminders"
            body = ["title": title]
            if scope.hasPrefix("rem:") { body["listId"] = String(scope.dropFirst(4)) }
        } else {
            var listID = store.boards.first?.lists?.first?.id
            if scope.hasPrefix("list:") { listID = String(scope.dropFirst(5)) }
            if scope.hasPrefix("board:") { listID = store.boards.first { "board:" + $0.id == scope }?.lists?.first?.id }
            guard let listID else { return store.show("No Trello list available.", isError: true) }
            path = "/trello/cards"
            body = ["name": title, "listId": listID]
        }
        Task {
            if await store.write("POST", path, body, success: "Added “\(title)”") { newTitle.value = "" }
        }
    }
}

struct TaskRow: View {
    let task: TaskItem
    var overdue = false
    @EnvironmentObject var store: Store

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            CheckButton(task: task, overdue: overdue)
            // Not a Button: on macOS one takes the mouse-down, and the row could never be dragged.
            VStack(alignment: .leading, spacing: 2) {
                GlyphTitle(title: task.title).strikethrough(task.done).lineLimit(3)
                HStack(spacing: 6) {
                    kindPill
                    if let due = task.due {
                        Text(dueText(due)).monospacedDigit().foregroundStyle(overdue ? Color.danger : .secondary)
                    }
                    Text(task.context).lineLimit(1)
                    if case .card(let c) = task, let total = c.checkTotal, total > 0 { Text("\(c.checkDone ?? 0)/\(total)").monospacedDigit() }
                    if case .reminder(let r) = task, let rec = r.recurrence {
                        Label(rec.shortLabel, systemImage: "repeat").lineLimit(1).help(rec.summary)
                    }
                    if case .reminder(let r) = task, r.flagged == true { Image(systemName: "flag.fill").foregroundStyle(Color.brass) }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                switch task {
                case .reminder(let r): store.editor = .reminder(r)
                case .card(let c): store.editor = .card(c)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            if let due = task.due, !store.days.contains(Calendar.current.startOfDay(for: due)) {
                Button { store.jump(to: due) } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(.borderless).help("Jump calendar to date")
            }
        }
        .padding(.vertical, 3)
        .opacity(store.lampFocus && !LampFocusWindow.contains(taskDue: task.due, allDay: task.allDay, done: task.done) ? 0.42 : 1)
        .onDrag {
            store.draggingEvent = nil
            store.draggingTask = task
            return NSItemProvider(object: task.id as NSString)
        }
        .contextMenu { TaskMenu(task: task) }
    }

    private var kindPill: some View {
        let isCard = { if case .card = task { return true }; return false }()
        let color: Color = task.tint
        return Text(isCard ? "Trello" : "Reminder").bold().padding(.horizontal, 4)
            .background(color.opacity(0.18), in: RoundedRectangle(cornerRadius: 4)).foregroundStyle(color)
    }

    private func dueText(_ due: Date) -> String {
        let cal = Calendar.current
        let day = cal.isDateInToday(due) ? "Today" : cal.isDateInTomorrow(due) ? "Tomorrow"
            : cal.isDateInYesterday(due) ? "Yesterday" : due.formatted(.dateTime.month(.abbreviated).day())
        return task.allDay ? day : "\(day) \(due.formatted(date: .omitted, time: .shortened))"
    }
}
