import SwiftUI

/// The day on an hour grid with what's due, under a week that pulls down into a month.
struct TodayView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        NavigationStack {
            Group {
                if horizontalSizeClass == .regular {
                    DuoSplitContainer(storageKey: "splitRatio.today", primaryRatio: 0.60, minPaneWidth: 250) {
                        dayColumn
                    } secondary: {
                        TodayTasksPane()
                    }
                } else {
                    dayColumn
                }
            }
            .background(Color.canvas)
            .overlay(alignment: .bottomTrailing) {
                AddButton { mobile.route = .capture(.quick, day: mobile.day) }
            }
            // Short, with few buttons, so the date is never cut off.
            .navigationTitle(mobile.day.formatted(.dateTime.weekday(.abbreviated).month().day()))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Assistant", systemImage: "bubble.left.and.text.bubble.right") { mobile.route = .agent }
                }
                if !Calendar.current.isDateInToday(mobile.day) {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Today") { mobile.select(.now) }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        withAnimation(.snappy) {
                            store.toggleLampFocus()
                            if store.lampFocus && !Calendar.current.isDateInToday(mobile.day) {
                                mobile.select(.now)
                            }
                        }
                    } label: {
                        Image(systemName: store.lampFocus ? "lamp.desk.fill" : "lamp.desk")
                            .foregroundStyle(store.lampFocus ? Color.brass : .primary)
                    }
                    .accessibilityLabel("Lamp Focus")
                    .accessibilityValue(store.lampFocus ? "On, next 3 hours" : "Off")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Got time?", systemImage: "hourglass") { mobile.route = .gotTime }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    MoreMenu()
                }
            }
        }
        .sensoryFeedback(.success, trigger: mobile.ticks)
        .sensoryFeedback(.selection, trigger: mobile.day)
        .sensoryFeedback(.impact(weight: .light), trigger: store.lampFocus)
    }

    private var dayColumn: some View {
        // Stacked, not a bar over the grid: its blur hid the first hour on days with nothing above the grid.
        VStack(spacing: 0) {
            DayStrip()
            Divider().overlay(Color.hairline)
            if !store.pending.isEmpty {
                OutboxStatus().font(.footnote).foregroundStyle(Color.brass).padding(.vertical, 6)
                    .frame(maxWidth: .infinity).background(Color.brass.opacity(0.12))
            }
            DayGrid()
        }
    }
}

/// Companion tasks pane shown beside the day timeline on unfolded iPhone Duo and iPad.
private struct TodayTasksPane: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile

    var body: some View {
        let cal = Calendar.current
        let day = mobile.day
        let isToday = cal.isDateInToday(day)
        let openTasks = mobile.tasks.filter { !$0.done }
        let overdue = isToday
            ? openTasks.filter { $0.due.map { $0 < day } == true }.sorted { $0.due! > $1.due! }
            : []
        let dueOnDay = mobile.tasks.filter {
            guard let due = $0.due, store.showDone || !$0.done else { return false }
            return cal.isDate(due, inSameDayAs: day)
        }
        let excludedIDs = Set(overdue.map(\.id) + dueOnDay.map(\.id))
        let allUpNext = openTasks
            .filter { !excludedIDs.contains($0.id) }
            .sorted { lhs, rhs in
                switch (lhs.due, rhs.due) {
                case (let l?, let r?): return l < r
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return lhs.title < rhs.title
                }
            }
        let upNext = Array(allUpNext.prefix(12))
        let openCount = overdue.count + dueOnDay.filter { !$0.done }.count

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Tasks")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.parchment)
                if openCount > 0 {
                    Text("\(openCount)")
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.muted)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.surface, in: Capsule())
                }
                Spacer(minLength: 8)
                Button {
                    mobile.route = .plan(.day(window: nil))
                } label: {
                    HStack(spacing: 4) {
                        Text("Organize")
                            .font(.caption.weight(.semibold))
                        ProBadge(feature: .smartScheduling)
                    }
                    .foregroundStyle(Color.brass)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Color.surface)
            Divider().overlay(Color.hairline)

            List {
                if !overdue.isEmpty {
                    Section {
                        ForEach(overdue) { task in
                            TaskCell(task: task)
                                .opacity(store.lampFocus && !LampFocusWindow.contains(taskDue: task.due, allDay: task.allDay, done: task.done) ? 0.45 : 1)
                        }
                    } header: {
                        HStack {
                            Text("Overdue · \(overdue.count)")
                            Spacer()
                            let movable = overdue.filter(store.canReschedule)
                            if !movable.isEmpty {
                                Button("Move \(movable.count) to today") {
                                    Task { await store.moveToToday(movable) }
                                }
                                .font(.caption)
                            }
                        }
                    }
                }
                if !dueOnDay.isEmpty {
                    Section(isToday ? "Due Today · \(dueOnDay.count)" : "\(day.formatted(.dateTime.weekday(.abbreviated).month().day())) · \(dueOnDay.count)") {
                        ForEach(dueOnDay) { task in
                            TaskCell(task: task)
                                .opacity(store.lampFocus && !LampFocusWindow.contains(taskDue: task.due, allDay: task.allDay, done: task.done) ? 0.45 : 1)
                        }
                    }
                }
                if !upNext.isEmpty {
                    Section("Up Next · \(allUpNext.count)") {
                        ForEach(upNext) { task in
                            TaskCell(task: task)
                                .opacity(store.lampFocus && !LampFocusWindow.contains(taskDue: task.due, allDay: task.allDay, done: task.done) ? 0.45 : 1)
                        }
                        if allUpNext.count > 12 {
                            Button("See all \(allUpNext.count) in Tasks") {
                                mobile.page = .tasks
                            }
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color.brass)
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
            .overlay {
                if overdue.isEmpty && dueOnDay.isEmpty && upNext.isEmpty {
                    AllClearLampView()
                }
            }
        }
        .background(Color.canvas)
    }
}

/// One week of days. Pull down for the month, push up to put it away; swipe for the next one.
struct DayStrip: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @State private var expanded = false
    @State private var monthEvents: [Event] = []
    @State private var shownMonthEvents: [Event] = []
    @State private var loadedMonth: Date?
    @GestureState(resetTransaction: Transaction(animation: .snappy)) private var pull = Pull()

    private struct Pull {
        var vertical: Bool?
        var y: CGFloat = 0
    }

    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 48

    var body: some View {
        let cal = Calendar.current
        let month = cal.dateInterval(of: .month, for: mobile.day)!
        let lead = (cal.component(.weekday, from: month.start) - cal.firstWeekday + 7) % 7
        let start = cal.date(byAdding: .day, value: -lead, to: month.start)!
        let length = cal.range(of: .day, in: .month, for: mobile.day)!.count
        let rows = (lead + length + 6) / 7
        let row = max(0, cal.dateComponents([.day], from: start, to: mobile.day).day! / 7)
        let full = CGFloat(rows) * rowHeight
        let height = min(full, max(rowHeight, (expanded ? full : rowHeight) + pull.y))
        let open = (height - rowHeight) / max(1, full - rowHeight)
        let events = open > 0 && loadedMonth == month.start
            ? shownMonthEvents
            : store.events
        let tasks = store.tasksByDay
        // Read once: this body runs on every frame of the pull, and there are up to 42 cells.
        let eventsByDay = events.filter { $0.isHiddenPreview != true }.byDay((0..<rows * 7).map { cal.date(byAdding: .day, value: $0, to: start)! })
        let symbols = cal.veryShortWeekdaySymbols

        VStack(spacing: 2) {
            HStack(spacing: 0) {
                ForEach(0..<7, id: \.self) {
                    Text(symbols[(cal.firstWeekday - 1 + $0) % 7])
                        .font(.caption2).foregroundStyle(Color.muted).frame(maxWidth: .infinity)
                }
            }
            VStack(spacing: 0) {
                ForEach(0..<rows, id: \.self) { week in
                    HStack(spacing: 0) {
                        ForEach(0..<7, id: \.self) { n in
                            let date = cal.date(byAdding: .day, value: week * 7 + n, to: start)!
                            cell(date, events: eventsByDay[date] ?? [], tasks: tasks[date] ?? [])
                                .opacity(month.contains(date) && date < month.end ? 1 : 1 - 0.65 * open)
                        }
                    }
                    .frame(height: rowHeight)
                }
            }
            // Closed, only the chosen day's week shows.
            .offset(y: -CGFloat(row) * rowHeight * (1 - open))
            .frame(height: height, alignment: .top)
            .clipped()
            .contentShape(Rectangle())
            Button { withAnimation(.snappy) { expanded.toggle() } } label: {
                Capsule().fill(Color.muted.opacity(0.6)).frame(width: 36, height: 5)
                    // 44pt to touch, without pushing the list down.
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                    .padding(.vertical, -12)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(expanded ? "Show one week" : "Show the month")
        }
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .highPriorityGesture(swipe)
        .task(id: "\(month.start.timeIntervalSince1970)-\(store.refreshCount)") { await load(from: start, days: rows * 7, month: month.start) }
        .onChange(of: store.hidden) { _, _ in shownMonthEvents = store.shown(monthEvents) }
        .onChange(of: store.hiddenAccounts) { _, _ in shownMonthEvents = store.shown(monthEvents) }
        .onChange(of: store.hiddenLists) { _, _ in shownMonthEvents = store.shown(monthEvents) }
        .onChange(of: store.hiddenEvents) { _, _ in shownMonthEvents = store.shown(monthEvents) }
        .onChange(of: store.showHidden) { _, _ in shownMonthEvents = store.shown(monthEvents) }
        .onChange(of: store.hideWorkLocations) { _, _ in shownMonthEvents = store.shown(monthEvents) }
    }

    private func cell(_ date: Date, events mine: [Event], tasks: [TaskItem]) -> some View {
        let cal = Calendar.current
        let selected = cal.isDate(date, inSameDayAs: mobile.day)
        return Button {
            mobile.select(date)
            withAnimation(.snappy) { expanded = false }
        } label: {
            VStack(spacing: 3) {
                Text(date.formatted(.dateTime.day())).font(.body.weight(.medium)).monospacedDigit()
                    .foregroundStyle(selected ? Color.canvas : cal.isDateInToday(date) ? Color.brass : Color.parchment)
                    .frame(width: rowHeight - 14, height: rowHeight - 14)
                    .background(selected ? Color.brass : .clear, in: Circle())
                HStack(spacing: 3) {
                    ForEach(Array(mine.prefix(3).enumerated()), id: \.offset) {
                        Circle().fill($0.element.tint).frame(width: 5, height: 5)
                    }
                    // A hollow dot: something to do that day.
                    if let first = tasks.first { Circle().strokeBorder(first.tint, lineWidth: 1).frame(width: 6, height: 6) }
                }
                .frame(height: 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(date.formatted(date: .complete, time: .omitted)), \(mine.count) events, \(tasks.count) tasks")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Up and down opens and closes the month; sideways moves by a week, or a month when open.
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .updating($pull) { drag, state, _ in
                if state.vertical == nil { state.vertical = abs(drag.translation.height) > abs(drag.translation.width) }
                if state.vertical == true { state.y = drag.translation.height }
            }
            .onEnded { drag in
                let x = drag.translation.width, y = drag.translation.height
                if abs(y) > abs(x) {
                    let end = drag.predictedEndTranslation.height
                    if abs(end) > 60 { withAnimation(.snappy) { expanded = end > 0 } }
                } else if abs(x) > 40 {
                    let by = x < 0 ? 1 : -1
                    mobile.select(Calendar.current.date(byAdding: expanded ? .month : .weekOfYear, value: by, to: mobile.day)!)
                }
            }
    }

    private func load(from start: Date, days: Int, month: Date) async {
        let end = Calendar.current.date(byAdding: .day, value: days, to: start)!
        if store.isLocalMode {
            let local = await store.fetchLocalEvents(from: start, to: end).events
            if Task.isCancelled { return }
            monthEvents = local
            shownMonthEvents = store.shown(local)
            loadedMonth = month
            return
        }
        do {
            let raw = try await API.send("GET", "/calendar/events",
                                         query: ["allCalendars": "1", "start": start.ISO8601Format(), "end": end.ISO8601Format()])
            let found = try JSONDecoder().decode(CalendarData.self, from: raw)
            if Task.isCancelled { return }
            let iCloud = store.useICloud ? await store.iCloud.fetch(from: start, to: end).events : []
            if Task.isCancelled { return }
            let combined = (found.events ?? []) + iCloud
            monthEvents = combined
            shownMonthEvents = store.shown(combined)
            loadedMonth = month
        } catch is NeedsSignIn {
            store.needsSignIn = true
        } catch {
            // The dots fall back to what's already loaded.
        }
    }
}
