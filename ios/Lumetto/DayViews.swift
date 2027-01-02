import SwiftUI
import UniformTypeIdentifiers

struct Block: Identifiable {
    enum Item { case event(Event), task(TaskItem) }
    let item: Item
    /// Minutes from midnight, clipped to the day.
    let start: Int, end: Int
    var column = 0, columns = 1
    var id: String {
        switch item {
        case .event(let e): e.key
        case .task(let t): t.id
        }
    }
}

/// Puts overlapping events and reminders side by side.
func layout(_ events: [Event], _ reminders: [TaskItem], on day: Date) -> [Block] {
    var blocks = events.compactMap { e -> Block? in
        let cal = Calendar.current
        let next = cal.date(byAdding: .day, value: 1, to: day)!
        guard let s = e.startDate, let f = e.endDate, s < next, f > day else { return nil }
        // Clock time, not minutes elapsed, which are an hour off on daylight saving change days.
        func clock(_ date: Date) -> Int { cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date) }
        let from = s < day ? 0 : clock(s), to = f >= next ? 24 * 60 : clock(f)
        return Block(item: .event(e), start: from, end: max(to, from + 20))
    }
    // A reminder has no length, so it gets a half hour.
    blocks += reminders.compactMap { task -> Block? in
        guard let due = task.due else { return nil }
        let at = Calendar.current.component(.hour, from: due) * 60 + Calendar.current.component(.minute, from: due)
        let from = min(at, 24 * 60 - 30)
        return Block(item: .task(task), start: from, end: from + 30)
    }
    blocks.sort { ($0.start, $0.end) < ($1.start, $1.end) }

    for (i, place) in sideBySide(blocks.map { ($0.start, $0.end) }).enumerated() {
        blocks[i].column = place.column
        blocks[i].columns = place.columns
    }
    return blocks
}

/// Puts overlapping events and reminders side by side.
private struct DayTaskCluster: Identifiable {
    let id: String
    let day: Date
    let startMinutes: Int
    let tasks: [TaskItem]
}

private struct DayGridBlock: Identifiable {
    enum Item { case event(Event), tasks([TaskItem]) }
    let id: String
    let item: Item
    let start: Int, end: Int
    var column = 0, columns = 1
}

/// Clusters tasks in the same 30-minute bucket into one stacked block on DayGrid.
private func dayGridLayout(_ events: [Event], _ tasks: [TaskItem], on day: Date) -> [DayGridBlock] {
    let cal = Calendar.current
    let next = cal.date(byAdding: .day, value: 1, to: day)!
    func clock(_ date: Date) -> Int {
        cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date)
    }
    var blocks: [DayGridBlock] = events.compactMap { e in
        guard let s = e.startDate, let f = e.endDate, s < next, f > day else { return nil }
        let from = s < day ? 0 : clock(s), to = f >= next ? 24 * 60 : clock(f)
        return DayGridBlock(id: "ev:\(e.key)", item: .event(e), start: from, end: max(to, from + 20))
    }
    var grouped: [Int: [(Int, TaskItem)]] = [:]
    for task in tasks {
        guard let due = task.due else { continue }
        let at = min(clock(due), 24 * 60 - 30)
        grouped[at / 30, default: []].append((at, task))
    }
    for bucket in grouped.keys.sorted() {
        let sorted = grouped[bucket]!.sorted { ($0.0, $0.1.done ? 1 : 0, $0.1.title) < ($1.0, $1.1.done ? 1 : 0, $1.1.title) }
        let start = sorted.first!.0
        let items = sorted.map(\.1)
        let duration: Int = items.count == 1 ? 30 : (items.count == 2 ? 52 : (items.count == 3 ? 74 : 96))
        blocks.append(DayGridBlock(
            id: "tk:\(day.timeIntervalSince1970):\(bucket):\(items.map(\.id).joined(separator: ","))",
            item: .tasks(items),
            start: start,
            end: min(24 * 60, start + max(duration, 30))
        ))
    }
    blocks.sort { ($0.start, $0.end) < ($1.start, $1.end) }
    for (i, place) in sideBySide(blocks.map { ($0.start, $0.end) }).enumerated() {
        blocks[i].column = place.column
        blocks[i].columns = place.columns
    }
    return blocks
}

struct DayGrid: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @AppStorage("firstHour") private var firstHour = 6
    @AppStorage("lastHour") private var lastHour = 23
    @AppStorage("openHour") private var openHour = 7
    @AppStorage("allDayOpen") private var allDayOpen = false
    @AppStorage("dayHourHeight") private var storedHourHeight: Double = 56
    @State private var expandedSlot: DayTaskCluster?
    @State private var pinchScale: CGFloat = 1
    @State private var hoverMinutes: Int? = nil
    @State private var snapHapticTick = 0
    @State private var resizeSession: EventResizeSession? = nil
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Both grow with the text size; pinch-to-zoom adjusts hourHeight cleanly.
    @ScaledMetric(relativeTo: .caption) private var typeScaleRef: CGFloat = 10
    @ScaledMetric(relativeTo: .caption2) private var gutter: CGFloat = 52

    private var hourHeight: CGFloat {
        let base = min(120, max(36, CGFloat(storedHourHeight) * pinchScale))
        return base * max(0.85, min(1.35, typeScaleRef / 10))
    }

    var body: some View {
        let day = mobile.day
        let next = Calendar.current.date(byAdding: .day, value: 1, to: day)!
        let events = store.events.filter {
            guard let s = $0.startDate, let e = $0.endDate else { return false }
            return s < next && e > day
        }
        let allDay = events.filter { $0.allDay == true }
        let timed = events.filter { $0.allDay != true }
        // Timed reminders and dated Trello cards sit on the grid; all-day reminders sit above it.
        let tasks = store.tasksByDay[day] ?? []
        let onGrid = { (task: TaskItem) in !task.allDay }
        let above = tasks.filter { !onGrid($0) }
        // Widen the chosen hours rather than hide an event.
        let blocks = dayGridLayout(timed, tasks.filter(onGrid), on: day)
        let first = min(firstHour, blocks.map { $0.start / 60 }.min() ?? firstHour)
        let last = max(lastHour, first + 1, blocks.map { ($0.end + 59) / 60 }.max() ?? lastHour)

        // Newest first: what just slipped matters most.
        let overdue = Calendar.current.isDateInToday(day)
            ? mobile.tasks.filter { !$0.done && $0.due.map { $0 < day } == true }.sorted { $0.due! > $1.due! }
            : []

        VStack(spacing: 0) {
            notices
            if !overdue.isEmpty || !allDay.isEmpty || !above.isEmpty {
                daySummaryStrip(overdue: overdue, allDay: allDay, above: above)
            }
            if store.lampFocus { LampFocusBanner() }
            ScrollViewReader { proxy in
                ScrollView {
                    ZStack(alignment: .topLeading) {
                        VStack(spacing: 0) {
                            ForEach(first..<last, id: \.self) { hour in
                                let hourDate = Calendar.current.date(bySettingHour: hour % 24, minute: 0, second: 0, of: day)!
                                let hourLabel = hourDate.formatted(.dateTime.hour())
                                HStack(alignment: .top, spacing: 0) {
                                    Text(hourLabel)
                                        .font(.caption2).foregroundStyle(Color.muted)
                                        .frame(width: gutter)
                                    VStack(spacing: 0) {
                                        Divider().overlay(Color.hairline)
                                        Spacer(minLength: 0)
                                    }
                                }
                                .frame(height: hourHeight)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if resizeSession != nil { resizeSession = nil }
                                }
                                .onLongPressGesture {
                                    guard resizeSession == nil else { return }
                                    mobile.route = .newEvent(hourDate)
                                }
                                .accessibilityElement()
                                .accessibilityLabel("\(hourLabel) empty slot")
                                .accessibilityAction(named: "New event at \(hourLabel)") {
                                    mobile.route = .newEvent(hourDate)
                                }
                                .id(hour)
                            }
                        }
                        GeometryReader { geo in
                            let width = geo.size.width - gutter - 8
                            ForEach(blocks) { block in
                                let w = width / CGFloat(block.columns)
                                let isResizingEvent: Bool = {
                                    guard case .event(let ev) = block.item, let session = resizeSession else { return false }
                                    return session.eventKey == ev.key
                                }()
                                let shownStart = isResizingEvent ? (resizeSession?.startMinutes ?? block.start) : block.start
                                let shownEnd = isResizingEvent ? (resizeSession?.endMinutes ?? block.end) : block.end
                                let h = CGFloat(shownEnd - shownStart) / 60 * hourHeight - 2
                                tile(block, day: day, height: h, first: first, last: last, tileWidth: max(1, w - 3), isResizing: isResizingEvent)
                                    .frame(width: w - 3, height: max(28, h), alignment: .topLeading)
                                    .offset(x: gutter + w * CGFloat(block.column),
                                            y: CGFloat(shownStart - first * 60) / 60 * hourHeight)
                                    .zIndex(isResizingEvent ? 25 : 0)
                            }
                            if let mins = hoverMinutes {
                                let cal = Calendar.current
                                let slotStart = cal.date(bySettingHour: mins / 60 % 24, minute: mins % 60, second: 0, of: day) ?? day
                                if let ev = store.draggingEvent {
                                    let dur = (ev.startDate != nil && ev.endDate != nil) ? max(20, Int((ev.endDate!.timeIntervalSince(ev.startDate!) / 60).rounded())) : 60
                                    let slotEnd = slotStart.addingTimeInterval(Double(dur * 60))
                                    DropLandingShadow(
                                        tint: ev.tint,
                                        timeLabel: "\(slotStart.clock) – \(slotEnd.clock)",
                                        title: ev.summary,
                                        isTask: false,
                                        flipPillBelow: mins <= first * 60 + 15
                                    )
                                    .frame(width: max(1, width - 4), height: max(28, CGFloat(dur) / 60 * hourHeight - 2))
                                    .offset(x: gutter + 2, y: CGFloat(mins - first * 60) / 60 * hourHeight)
                                    .animation(reduceMotion ? nil : .snappy(duration: 0.11), value: mins)
                                } else {
                                    let task = store.draggingTask
                                    let isCard: Bool = {
                                        if case .card = task { return true }
                                        return task == nil
                                    }()
                                    DropLandingShadow(
                                        tint: task?.tint ?? .brass,
                                        timeLabel: slotStart.clock,
                                        title: task?.title,
                                        isTask: true,
                                        isCard: isCard,
                                        flipPillBelow: mins <= first * 60 + 15
                                    )
                                    .frame(width: max(1, width - 4), height: max(28, 30.0 / 60 * hourHeight - 2))
                                    .offset(x: gutter + 2, y: CGFloat(mins - first * 60) / 60 * hourHeight)
                                    .animation(reduceMotion ? nil : .snappy(duration: 0.11), value: mins)
                                }
                            }
                        }
                        LampBeamOverlay(day: day, firstHour: first, lastHour: last, hourHeight: hourHeight, active: store.lampFocus, gutter: gutter)
                        if Calendar.current.isDateInToday(day) { nowLine(first: first, last: last) }
                    }
                    .coordinateSpace(name: "dayGrid")
                    .onDrop(
                        of: [.utf8PlainText],
                        delegate: DayGridDropDelegate(
                            day: day,
                            firstHour: first,
                            lastHour: last,
                            hourHeight: hourHeight,
                            store: store,
                            hoverMinutes: $hoverMinutes,
                            snapHapticTick: $snapHapticTick,
                            onArmResize: { ev, startDate, endDate in
                                armResize(ev, on: day, startDate: startDate, endDate: endDate)
                            }
                        )
                    )
                    .padding(.bottom, 90)
                }
                .scrollDisabled(resizeSession?.activeEdge != nil)
                .refreshable { await Task { await mobile.forceRefresh(showFeedback: true) }.value }
                .overlay(alignment: .top) {
                    if !store.hasLoadedOnce && store.data.calendar == nil {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Loading schedule…").font(.caption).foregroundStyle(Color.muted)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color.surface.opacity(0.94), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.hairline, lineWidth: 0.75))
                        .padding(.top, 12)
                        .allowsHitTesting(false)
                    }
                }
                .onAppear {
                    proxy.scrollTo(OpenHour.scrollHour(openHour, first: first, last: last), anchor: .top)
                }
                .onChange(of: openHour) { _, newValue in
                    withAnimation(.snappy) {
                        proxy.scrollTo(OpenHour.scrollHour(newValue, first: first, last: last), anchor: .top)
                    }
                }
                .onChange(of: store.lampFocus) { _, active in
                    if active {
                        withAnimation(.snappy) {
                            proxy.scrollTo(OpenHour.scrollHour(OpenHour.currentTime, first: first, last: last), anchor: .top)
                        }
                    }
                }
                .onChange(of: mobile.day) { _, _ in
                    resizeSession = nil
                }
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { value in
                    let candidate = CGFloat(storedHourHeight) * value.magnification
                    let clamped = min(120, max(36, candidate))
                    pinchScale = clamped / max(1, CGFloat(storedHourHeight))
                }
                .onEnded { value in
                    let raw = CGFloat(storedHourHeight) * value.magnification
                    storedHourHeight = Double(min(120, max(36, raw)))
                    pinchScale = 1
                }
        )
        .sensoryFeedback(.selection, trigger: snapHapticTick)
        .sidewaysSwipe { mobile.step(days: $0) }
        .sheet(item: $expandedSlot) { cluster in
            NavigationStack {
                List {
                    ForEach(cluster.tasks) { task in
                        TaskCell(task: task)
                    }
                }
                .canvasBackground()
                .navigationTitle("\(cluster.day.formatted(.dateTime.weekday(.abbreviated).day())) · \(Calendar.current.date(bySettingHour: cluster.startMinutes / 60, minute: cluster.startMinutes % 60, second: 0, of: cluster.day)!.clock)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { expandedSlot = nil }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func count(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

    /// Unified collapsible summary strip replacing stacked Overdue and All-day bars to reclaim ~90pt on iPhone.
    private func daySummaryStrip(overdue: [TaskItem], allDay: [Event], above: [TaskItem]) -> some View {
        let parts = [
            overdue.isEmpty ? nil : "\(overdue.count) overdue",
            allDay.isEmpty ? nil : count(allDay.count, "all-day"),
            above.isEmpty ? nil : count(above.count, "task"),
        ].compactMap { $0 }.joined(separator: " · ")
        let hasLitTask = (overdue + above).contains {
            LampFocusWindow.contains(taskDue: $0.due, allDay: $0.allDay, done: $0.done)
        }
        let totalRows = (overdue.isEmpty ? 0 : overdue.count + 1) + allDay.count + above.count

        return VStack(spacing: 0) {
            Button {
                if reduceMotion { allDayOpen.toggle() } else { withAnimation(.snappy) { allDayOpen.toggle() } }
            } label: {
                HStack(spacing: 8) {
                    if !overdue.isEmpty {
                        Circle().fill(Color.danger).frame(width: 8, height: 8)
                    } else {
                        Image(systemName: "calendar.badge.clock")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.muted)
                    }
                    Text(parts)
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(!overdue.isEmpty ? Color.danger : Color.parchment)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(allDayOpen ? 180 : 0))
                        .foregroundStyle(.secondary)
                }
                .opacity(store.lampFocus && !hasLitTask ? 0.5 : 1)
                .padding(.horizontal)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(allDayOpen ? "Expanded" : "Collapsed")

            if allDayOpen {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if !overdue.isEmpty {
                            let movable = overdue.filter(store.canReschedule)
                            HStack {
                                Text("OVERDUE")
                                    .font(.caption2.weight(.semibold))
                                    .tracking(0.6)
                                    .foregroundStyle(Color.danger)
                                Spacer()
                                if !movable.isEmpty {
                                    Button("Move \(movable.count) to today") {
                                        Task { await store.moveToToday(movable) }
                                    }
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.brass)
                                    .frame(minHeight: 44)
                                }
                            }
                            ForEach(overdue) { task in row(task, showDate: true) }
                        }
                        if !allDay.isEmpty || !above.isEmpty {
                            if !overdue.isEmpty { Divider().overlay(Color.hairline).padding(.vertical, 4) }
                            ForEach(allDay, id: \.key) { event in
                                Button {
                                    mobile.openEvent(event, regularWidth: horizontalSizeClass == .regular)
                                } label: {
                                    HStack(spacing: 8) {
                                        if event.copies != nil {
                                            ColorTabs(event: event).frame(width: 24)
                                        } else {
                                            Circle().fill(event.tint).frame(width: 8, height: 8).frame(width: 18)
                                        }
                                        if event.isHiddenPreview == true { Image(systemName: "eye.slash") }
                                        GlyphTitle(title: event.summary ?? "Untitled").lineLimit(1)
                                        Spacer(minLength: 4)
                                        AccountBadgePill(event: event)
                                    }
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                                    .inviteStyle(event)
                                    .opacity(store.lampFocus ? 0.36 : (event.isHiddenPreview == true ? 0.45 : 1))
                                }
                                .buttonStyle(.plain)
                                .contextMenu { CopyButtons(event: event); HideButtons(event: event) }
                            }
                            ForEach(above) { task in row(task) }
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(Color.parchment)
                    .padding(.horizontal)
                    .padding(.bottom, 6)
                }
                .frame(height: min(CGFloat(max(1, totalRows)) * 44, 220))
            }
            Divider().overlay(Color.hairline)
        }
        .background(Color.surface)
    }

    /// A task in one of the folded lists. Hold a card to move its date.
    private func row(_ task: TaskItem, showDate: Bool = false) -> some View {
        HStack {
            chip(task)
            if showDate, let due = task.dueLabel {
                Text(due).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .frame(height: 44)
        .contentShape(Rectangle())
        .contextMenu {
            let excluded = store.isUnplannable(title: task.title)
            Button(excluded ? "Allow in Auto-Planning" : "Exclude from Auto-Planning",
                   systemImage: excluded ? "calendar.badge.plus" : "calendar.badge.minus") {
                store.setUnplannable(title: task.title, !excluded, withUndo: true)
            }
            if store.canReschedule(task) {
                Button("Due today", systemImage: "sun.max") { move(task, 0) }
                Button("Due tomorrow", systemImage: "sunrise") { move(task, 1) }
                Button("Due next week", systemImage: "calendar") { move(task, 7) }
            }
        }
    }

    private func move(_ task: TaskItem, _ days: Int) {
        Task { await store.push(task, daysFromToday: days) }
    }

    /// Anything wrong with loading, in the words the server used.
    @ViewBuilder private var notices: some View {
        let messages = [store.error, store.data.errors?["calendar"].map { "Calendar: \($0)" },
                        store.data.reminders?.error, store.data.trello?.error,
                        store.data.calendar?.sources?.values.contains("disconnected") == true
                            ? "Showing read-only events. Sign in with Google to edit them." : nil].compactMap { $0 }
        if !messages.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(messages, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").lineLimit(2) }
                }
                Spacer(minLength: 4)
                Button("Settings") { mobile.route = .settings }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.brass)
            }
            .font(.footnote)
            .foregroundStyle(Color.brass)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal).padding(.vertical, 6)
            .background(Color.brass.opacity(0.12))
        }
    }

    private func push(_ event: Event, minutes: Int = 0, days: Int = 0) {
        guard let s = event.startDate, let e = event.endDate else { return }
        let by = DateComponents(day: days, minute: minutes)
        let cal = Calendar.current
        Task { await store.move(event, start: cal.date(byAdding: by, to: s)!, end: cal.date(byAdding: by, to: e)!) }
    }

    /// A check box and a title, for a reminder or card.
    private func chip(_ task: TaskItem) -> some View {
        HStack(spacing: 5) {
            TimelineCheckButton(task: task)
            Button { mobile.openTask(task, regularWidth: horizontalSizeClass == .regular) } label: {
                GlyphTitle(title: task.title).strikethrough(task.done).lineLimit(1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.parchment)
    }

    @ViewBuilder private func tile(_ block: DayGridBlock, day: Date, height: CGFloat, first: Int, last: Int, tileWidth: CGFloat, isResizing: Bool) -> some View {
        switch block.item {
        case .event(let event): tile(event, day: day, startMinutes: block.start, endMinutes: block.end, height: height, first: first, last: last, tileWidth: tileWidth, isResizing: isResizing)
        case .tasks(let tasks):
            if tasks.count == 1, let task = tasks.first {
                let isCard: Bool = { if case .card = task { return true }; return false }()
                let lampDim = store.lampFocus && !LampFocusWindow.contains(taskDue: task.due, allDay: task.allDay, done: task.done)
                chip(task)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .background(task.tint.opacity(0.18), in: .rect(cornerRadius: 7))
                    .overlay {
                        if isCard {
                            RoundedRectangle(cornerRadius: 7)
                                .strokeBorder(task.tint.opacity(0.5), style: StrokeStyle(lineWidth: 0.75, dash: [4, 2]))
                        }
                    }
                    .clipped()
                    .opacity(hoverMinutes != nil && store.draggingTask?.id == task.id ? 0.32 : (lampDim ? 0.36 : 1))
                    .onDrag {
                        store.draggingEvent = nil
                        store.draggingTask = task
                        return NSItemProvider(object: task.id as NSString)
                    }
                    .contextMenu {
                        Button(task.checked ? "Reopen" : "Mark complete", systemImage: task.checked ? "arrow.uturn.backward" : "checkmark") {
                            Task { await mobile.toggle(task) }
                        }
                        let excluded = store.isUnplannable(title: task.title)
                        Button(excluded ? "Allow in Auto-Planning" : "Exclude from Auto-Planning",
                               systemImage: excluded ? "calendar.badge.plus" : "calendar.badge.minus") {
                            store.setUnplannable(title: task.title, !excluded, withUndo: true)
                        }
                        if store.canReschedule(task) {
                            Button("Due today", systemImage: "sun.max") { move(task, 0) }
                            Button("Due tomorrow", systemImage: "sunrise") { move(task, 1) }
                            Button("Due next week", systemImage: "calendar") { move(task, 7) }
                        }
                    }
            } else {
                let primaryTint = tasks.first?.tint ?? .reminder
                let hasCard = tasks.contains { if case .card = $0 { return true }; return false }
                let capacity = max(2, Int((height - 6) / 22))
                let maxVisible = tasks.count <= capacity ? tasks.count : max(1, capacity - 1)
                let shown = Array(tasks.prefix(maxVisible))
                let overflow = tasks.count - shown.count
                let allLit = tasks.contains { LampFocusWindow.contains(taskDue: $0.due, allDay: $0.allDay, done: $0.done) }
                let lampDim = store.lampFocus && !allLit
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(shown) { task in
                        chip(task)
                            .font(.caption.weight(.semibold))
                            .frame(height: 22)
                            .contextMenu {
                                Button(task.checked ? "Reopen" : "Mark complete", systemImage: task.checked ? "arrow.uturn.backward" : "checkmark") {
                                    Task { await mobile.toggle(task) }
                                }
                                let excluded = store.isUnplannable(title: task.title)
                                Button(excluded ? "Allow in Auto-Planning" : "Exclude from Auto-Planning",
                                       systemImage: excluded ? "calendar.badge.plus" : "calendar.badge.minus") {
                                    store.setUnplannable(title: task.title, !excluded, withUndo: true)
                                }
                                if store.canReschedule(task) {
                                    Button("Due today", systemImage: "sun.max") { move(task, 0) }
                                    Button("Due tomorrow", systemImage: "sunrise") { move(task, 1) }
                                    Button("Due next week", systemImage: "calendar") { move(task, 7) }
                                }
                            }
                    }
                    if overflow > 0 {
                        Button {
                            expandedSlot = DayTaskCluster(
                                id: "\(day.timeIntervalSince1970)-\(block.start)",
                                day: day,
                                startMinutes: block.start,
                                tasks: tasks
                            )
                        } label: {
                            Text("+\(overflow) more")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color.brass)
                                .padding(.leading, 8)
                                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 4).padding(.vertical, 3)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(primaryTint.opacity(0.18), in: .rect(cornerRadius: 7))
                .overlay {
                    if hasCard {
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(primaryTint.opacity(0.5), style: StrokeStyle(lineWidth: 0.75, dash: [4, 2]))
                    }
                }
                .clipped()
                .opacity(lampDim ? 0.36 : 1)
            }
        }
    }

    private func armResize(_ event: Event, on day: Date, startDate: Date? = nil, endDate: Date? = nil, fallbackStart: Int? = nil, fallbackEnd: Int? = nil) {
        let cal = Calendar.current
        let nextDay = cal.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86400)
        func clock(_ date: Date) -> Int { cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date) }
        let startMins: Int
        let endMins: Int
        if let s = startDate ?? event.startDate, let e = endDate ?? event.endDate {
            startMins = s < day ? 0 : clock(s)
            endMins = max(startMins + EventResizeMath.minDurationMinutes, e >= nextDay ? 24 * 60 : clock(e))
        } else if let fs = fallbackStart, let fe = fallbackEnd {
            startMins = fs
            endMins = max(fs + EventResizeMath.minDurationMinutes, fe)
        } else {
            return
        }
        let target = EventResizeSession.armed(for: event, on: day, startMinutes: startMins, endMinutes: endMins)
        if reduceMotion {
            resizeSession = target
        } else {
            withAnimation(.snappy(duration: 0.2)) { resizeSession = target }
        }
        snapHapticTick += 1
    }

    private func commitResize(event: Event, day: Date, edge: EventResizeEdge, startMinutes: Int, endMinutes: Int) {
        guard let oldStart = event.startDate, let oldEnd = event.endDate else { return }
        let (newStart, newEnd) = EventResizeMath.dates(
            edge: edge,
            on: day,
            startMinutes: startMinutes,
            endMinutes: endMinutes,
            originalStart: oldStart,
            originalEnd: oldEnd
        )
        guard newStart != oldStart || newEnd != oldEnd else { return }
        Task { await store.move(event, start: newStart, end: newEnd, verb: "Resized") }
    }

    private func tile(_ event: Event, day: Date, startMinutes: Int, endMinutes: Int, height: CGFloat, first: Int, last: Int, tileWidth: CGFloat, isResizing: Bool) -> some View {
        let lampDim = store.lampFocus && !LampFocusWindow.contains(event: event)
        let past = (event.endDate ?? .distantFuture) < .now
        let meetingURL = event.meetingURL
        let joinURL = (!past && !event.isDeclined && !event.isOOO) ? meetingURL : nil
        let showJoinText = joinURL != nil && height >= 34
        let baseButton = Button {
            resizeSession = nil
            mobile.openEvent(event, regularWidth: horizontalSizeClass == .regular)
        } label: {
            HStack(alignment: .top, spacing: 5) {
                if event.copies == nil {
                    Circle().fill(event.tint).frame(width: 6, height: 6)
                        .padding(.top, 4)
                } else if height <= 34 {
                    ColorTabs(event: event)
                }
                VStack(alignment: .leading, spacing: 2) {
                    if height >= 46 || event.copies != nil || event.isHiddenPreview == true {
                        HStack(spacing: 4) {
                            if height >= 46 && tileWidth >= 100 {
                                AccountBadgePill(event: event)
                            }
                            if event.copies != nil && height > 34 { ColorTabs(event: event) }
                            if event.isHiddenPreview == true && height > 34 { Image(systemName: "eye.slash").font(.caption2) }
                        }
                    }
                    GlyphTitle(title: event.summary ?? "Untitled").font(.caption.weight(.semibold)).lineLimit(height > 40 ? 2 : 1)
                    if height > 34, let s = event.startDate {
                        Text(s.clock).font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                if joinURL != nil {
                    Spacer(minLength: showJoinText ? 54 : 36)
                } else {
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(event.blockTint.opacity(0.2), in: .rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(event.blockTint.opacity(0.45), lineWidth: 0.75))
            .foregroundStyle(Color.parchment)
            .opacity(hoverMinutes != nil && store.draggingEvent?.key == event.key ? 0.32 : (event.isHiddenPreview == true ? 0.45 : lampDim ? 0.36 : 1))
        }
        .buttonStyle(.plain)
        .inviteStyle(event)
        .modifier(DraggableEventModifier(event: event, store: store, disabled: isResizing))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(event.accessibilitySummary(timeFormatter: { $0.clock }))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Opens event details")
        .contextMenu {
            if !event.isReadOnly {
                Button("Resize", systemImage: "arrow.up.and.down") {
                    armResize(event, on: day, fallbackStart: startMinutes, fallbackEnd: endMinutes)
                }
                EventDurationMenu(event: event)
                Divider()
            }
            if !event.isOOO {
                Button("Prep with Assistant", systemImage: "bubble.left.and.text.bubble.right") {
                    mobile.route = .agent
                    AgentModel.shared.day = mobile.day
                    AgentModel.shared.prep(event, store: store)
                }
            }
            InviteMenu(event: event)
            CopyButtons(event: event)
            HideButtons(event: event)
            if let url = meetingURL {
                Button(event.meetingJoinLabel, systemImage: "video.fill") { openURL(url) }
                Button("Copy Meeting Link", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = url.absoluteString
                }
            }
            if !event.isReadOnly {
                Button("Move 15 minutes later", systemImage: "clock") { push(event, minutes: 15) }
                Button("Move 1 hour later", systemImage: "clock") { push(event, minutes: 60) }
                Button("Move to next day", systemImage: "calendar") { push(event, days: 1) }
            }
        }

        let withResizeAction = Group {
            if !event.isReadOnly {
                baseButton.accessibilityAction(named: "Resize") {
                    armResize(event, on: day, fallbackStart: startMinutes, fallbackEnd: endMinutes)
                }
            } else {
                baseButton
            }
        }

        return ZStack(alignment: height >= 34 ? .topTrailing : .trailing) {
            if let url = meetingURL {
                withResizeAction.accessibilityAction(named: event.meetingJoinLabel) { openURL(url) }
            } else {
                withResizeAction
            }
            if let url = joinURL, !isResizing {
                Button { openURL(url) } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "video.fill").font(.caption2.weight(.semibold))
                        if showJoinText {
                            Text("Join").font(.caption2.weight(.semibold))
                        }
                    }
                    .foregroundStyle(Color.canvas)
                    .padding(.horizontal, showJoinText ? 8 : 6)
                    .padding(.vertical, 4)
                    .background(Color.brass, in: Capsule())
                    .padding(4)
                    .frame(minWidth: 44, minHeight: 44, alignment: height >= 34 ? .topTrailing : .trailing)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(event.meetingJoinLabel)
            }
        }
        .overlay {
            if isResizing {
                EventResizeOverlay(
                    session: $resizeSession,
                    event: event,
                    day: day,
                    firstHour: first,
                    lastHour: last,
                    hourHeight: hourHeight,
                    tileWidth: tileWidth,
                    coordinateSpaceName: "dayGrid",
                    compact: false,
                    onSnapTick: { snapHapticTick += 1 },
                    onCommit: { edge, newStart, newEnd in
                        commitResize(event: event, day: day, edge: edge, startMinutes: newStart, endMinutes: newEnd)
                    },
                    onDismiss: { resizeSession = nil }
                )
            }
        }
    }

    private func nowLine(first: Int, last: Int) -> some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let cal = Calendar.current
            let mins = cal.component(.hour, from: context.date) * 60 + cal.component(.minute, from: context.date)
            if mins >= first * 60 && mins <= last * 60 {
                HStack(spacing: 0) {
                    Text(context.date.clock)
                        .font(.caption2.bold())
                        .monospacedDigit()
                        .foregroundStyle(Color.canvas)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.brass, in: Capsule())
                        .frame(width: gutter)
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Color.brass).frame(height: 2)
                        NowEmberDot().offset(x: -5)
                    }
                }
                .offset(y: CGFloat(mins - first * 60) / 60 * hourHeight - 7)
                .allowsHitTesting(false)
            }
        }
    }
}

private struct TimelineCheckButton: View {
    let task: TaskItem
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sparkTick = 0
    @State private var pendingDone = false

    var body: some View {
        let isCard = { if case .card = task { return true }; return false }()
        let visuallyChecked = task.checked || pendingDone
        Button {
            if !task.checked && !pendingDone {
                sparkTick += 1
                pendingDone = true
                Task { @MainActor in
                    if !store.showDone && !reduceMotion {
                        try? await Task.sleep(for: .milliseconds(210))
                    }
                    await mobile.toggle(task)
                    pendingDone = false
                }
            } else if !pendingDone {
                Task { await mobile.toggle(task) }
            }
        } label: {
            Image(systemName: visuallyChecked ? (isCard ? "checkmark.square.fill" : "checkmark.circle.fill") : (isCard ? "square" : "circle"))
                .foregroundStyle(visuallyChecked ? Color.personal : task.tint)
                .scaleEffect(pendingDone && !reduceMotion ? 1.18 : 1.0)
                .animation(.spring(response: 0.24, dampingFraction: 0.62), value: pendingDone)
                .overlay { TaskSparkBurst(trigger: sparkTick) }
                .frame(minWidth: 44, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(task.checked ? "Reopen \(task.title)" : "Complete \(task.title)")
    }
}

private struct DraggableEventModifier: ViewModifier {
    let event: Event
    let store: Store
    var disabled: Bool = false

    @ViewBuilder func body(content: Content) -> some View {
        if event.isReadOnly || disabled {
            content
        } else {
            content.onDrag {
                store.draggingTask = nil
                store.draggingEvent = event
                let payload = "event:\(event.account ?? "personal"):\(event.id)"
                return NSItemProvider(object: payload as NSString)
            }
        }
    }
}

/// Live 15-minute-snapped drop target delegate for iOS/iPadOS DayGrid.
private struct DayGridDropDelegate: DropDelegate {
    let day: Date
    let firstHour: Int
    let lastHour: Int
    let hourHeight: CGFloat
    let store: Store
    @Binding var hoverMinutes: Int?
    @Binding var snapHapticTick: Int
    var onArmResize: (Event, Date, Date) -> Void = { _, _, _ in }

    private func snappedMinutes(_ y: CGFloat) -> Int {
        let raw = Double(firstHour * 60) + Double(y / max(1, hourHeight)) * 60
        let rounded = Int((raw / 15).rounded()) * 15
        return max(firstHour * 60, min(max(firstHour * 60, lastHour * 60 - 15), rounded))
    }

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.utf8PlainText])
    }

    func dropEntered(info: DropInfo) {
        updateHover(info.location.y)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        updateHover(info.location.y)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        hoverMinutes = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        let mins = snappedMinutes(info.location.y)
        hoverMinutes = nil
        let draggedEvent = store.draggingEvent
        store.draggingEvent = nil
        store.draggingTask = nil
        guard let provider = info.itemProviders(for: [.utf8PlainText]).first else { return false }
        let targetStore = store
        let targetDay = day
        let cal = Calendar.current
        let targetDate = cal.date(bySettingHour: mins / 60 % 24, minute: mins % 60, second: 0, of: targetDay) ?? targetDay
        provider.loadDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier) { data, _ in
            guard let data, let id = String(data: data, encoding: .utf8), !id.isEmpty else { return }
            Task { @MainActor in
                if id.hasPrefix("event:") {
                    let ev = draggedEvent ?? targetStore.events.first {
                        "event:\($0.account ?? "personal"):\($0.id)" == id
                    }
                    guard let ev, !ev.isReadOnly, let oldStart = ev.startDate, let oldEnd = ev.endDate else { return }
                    let dur = max(15 * 60, oldEnd.timeIntervalSince(oldStart))
                    let targetEnd = targetDate.addingTimeInterval(dur)
                    if abs(targetDate.timeIntervalSince(oldStart)) < 60 {
                        // Dropped in place: skip redundant move toast and arm resize lips directly.
                        onArmResize(ev, oldStart, oldEnd)
                    } else {
                        await targetStore.move(ev, start: targetDate, end: targetEnd)
                        onArmResize(ev, targetDate, targetEnd)
                    }
                } else {
                    targetStore.drop(id, at: targetDate, timed: true)
                }
            }
        }
        return true
    }

    private func updateHover(_ y: CGFloat) {
        let mins = snappedMinutes(y)
        if hoverMinutes != mins {
            hoverMinutes = mins
            snapHapticTick += 1
        }
    }
}
