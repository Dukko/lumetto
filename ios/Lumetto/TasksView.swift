import SwiftUI

struct TasksView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @ObservedObject private var entitlements = EntitlementStore.shared
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var limit = 40
    @State private var search = ""

    private var items: [TaskItem] { store.queue(matching: search) }

    var body: some View {
        NavigationStack {
            Group {
                if horizontalSizeClass == .regular {
                    DuoSplitContainer(storageKey: "splitRatio.tasks", primaryRatio: 0.58, minPaneWidth: 250) {
                        taskListPane
                    } secondary: {
                        TasksSchedulePane()
                    }
                } else {
                    taskListPane
                }
            }
            .overlay(alignment: .bottomTrailing) {
                AddButton { mobile.route = .capture(.reminder, day: nil) }
            }
            .navigationTitle("Tasks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem {
                    Menu("Filter", systemImage: "line.3.horizontal.decrease") {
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
                    }
                }
                ToolbarItem {
                    Button { mobile.route = .plan(.day(window: nil)) } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "wand.and.stars")
                            ProBadge(feature: .smartScheduling)
                        }
                    }
                    .accessibilityLabel("Organize my day")
                }
                ToolbarItem { MoreMenu() }
            }
        }
        .sensoryFeedback(.success, trigger: mobile.ticks)
    }

    private var taskListPane: some View {
        let all = items
        let dated = all.filter { $0.due != nil }.sorted { ($0.done ? 1 : 0, $0.due!) < ($1.done ? 1 : 0, $1.due!) }
        let grouped = Dictionary(grouping: dated) { Bucket.of($0.due!) }
        let undated = all.filter { $0.due == nil }.sorted { ($0.done ? 1 : 0, $0.title) < ($1.done ? 1 : 0, $1.title) }

        return List {
            Notices()
            ForEach(store.undatedOnly ? [] : Bucket.allCases, id: \.self) { bucket in
                let rows = grouped[bucket] ?? []
                if !rows.isEmpty {
                    Section {
                        ForEach(rows) { TaskCell(task: $0) }
                    } header: {
                        HStack {
                            Text("\(bucket.rawValue) · \(rows.count)")
                            Spacer()
                            let movable = rows.filter { !$0.done && store.canReschedule($0) }
                            if bucket == .overdue && !movable.isEmpty {
                                Button("Move \(movable.count) to today") { Task { await store.moveToToday(movable) } }
                                    .font(.subheadline)
                            }
                        }
                    }
                }
            }
            if !undated.isEmpty {
                Section("Undated · \(undated.count)") {
                    ForEach(undated.prefix(limit)) { TaskCell(task: $0) }
                    if undated.count > limit {
                        Button("Show more (\(undated.count - limit) remaining)") { limit += 60 }
                            .listRowBackground(Color.surface)
                    }
                }
            }
        }
        .canvasBackground()
        .contentMargins(.bottom, 80, for: .scrollContent)
        .overlay {
            if !store.hasLoadedOnce && !store.usingEventKit && store.data.reminders == nil {
                ProgressView("Loading tasks…")
            } else if (store.undatedOnly ? undated.isEmpty : all.isEmpty) && (store.usingEventKit || store.data.reminders != nil) {
                ContentUnavailableView(store.undatedOnly ? "Nothing undated" : "Nothing to do", systemImage: "checkmark.circle")
            }
        }
        .safeAreaBar(edge: .top) {
            Picker("Source", selection: $store.railSource) {
                ForEach(RailSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal).padding(.bottom, 8)
        }
        .searchable(text: $search, prompt: "Filter tasks or cards")
        .refreshable {
            await Task { await mobile.forceRefresh(showFeedback: true) }.value
        }
    }
}

/// Companion schedule pane shown beside the task queue on unfolded iPhone Duo and iPad.
private struct TasksSchedulePane: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile

    var body: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        let tomorrow = cal.date(byAdding: .day, value: 1, to: today)!
        let meetings = store.events
            .filter {
                guard let start = $0.startDate, let end = $0.endDate, $0.allDay != true else { return false }
                return start < tomorrow && end > .now
            }
            .sorted { ($0.startDate ?? .distantFuture) < ($1.startDate ?? .distantFuture) }

        VStack(spacing: 0) {
            Button {
                mobile.select(.now)
                mobile.page = .today
            } label: {
                HStack(spacing: 6) {
                    Text(today.formatted(.dateTime.weekday(.wide).month().day()))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.parchment)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.muted)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(Color.surface)
            Divider().overlay(Color.hairline)

            List {
                Section("Quick Actions") {
                    Button {
                        mobile.route = .gotTime
                    } label: {
                        Label("Got time?", systemImage: "hourglass")
                    }
                    .listRowBackground(Color.surface)
                    Button {
                        mobile.route = .plan(.day(window: nil))
                    } label: {
                        HStack {
                            Label("Organize my day", systemImage: "wand.and.stars")
                            Spacer()
                            ProBadge(feature: .smartScheduling)
                        }
                    }
                    .listRowBackground(Color.surface)
                }

                Section("Up Next Today") {
                    if meetings.isEmpty {
                        Text("No more meetings today")
                            .font(.subheadline)
                            .foregroundStyle(Color.muted)
                            .listRowBackground(Color.surface)
                    } else {
                        ForEach(meetings, id: \.key) { event in
                            Button {
                                mobile.route = .event(event)
                            } label: {
                                HStack(spacing: 10) {
                                    Capsule()
                                        .fill(event.tint)
                                        .frame(width: 4, height: 32)
                                    VStack(alignment: .leading, spacing: 2) {
                                        GlyphTitle(title: event.summary ?? "Untitled")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(Color.parchment)
                                            .lineLimit(1)
                                        if let start = event.startDate, let end = event.endDate {
                                            Text("\(start.clock) – \(end.clock)")
                                                .font(.caption)
                                                .monospacedDigit()
                                                .foregroundStyle(Color.muted)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(Color.surface)
                        }
                    }
                }
            }
            .canvasBackground()
            .contentMargins(.bottom, 90, for: .scrollContent)
            .refreshable {
                await Task { await mobile.forceRefresh(showFeedback: true) }.value
            }
        }
        .background(Color.canvas)
    }
}
