import Combine
import SwiftUI
import UniformTypeIdentifiers

// Read from the settings. The window is rebuilt when they change.
private var firstHour: Int { Prefs.int(Prefs.firstHour) }
private var lastHour: Int { max(firstHour + 1, Prefs.int(Prefs.lastHour)) }
private var hourHeight: CGFloat { CGFloat(Prefs.int(Prefs.hourHeight)) }
private let gutter: CGFloat = 56
private var gridHeight: CGFloat { CGFloat(lastHour - firstHour) * hourHeight }

private func minutes(_ date: Date) -> Int {
    Calendar.current.component(.hour, from: date) * 60 + Calendar.current.component(.minute, from: date)
}
private func yFor(_ mins: Int) -> CGFloat { CGFloat(mins - firstHour * 60) / 60 * hourHeight }
/// Minutes since midnight for a y position, snapped to 15.
private func snapped(_ y: CGFloat, latest: Int = lastHour * 60 - 15) -> Int {
    let raw = Double(firstHour * 60) + Double(y / hourHeight) * 60
    return max(firstHour * 60, min(latest, Int((raw / 15).rounded()) * 15))
}
private func date(_ day: Date, _ mins: Int) -> Date {
    // 24:00 is the start of the next day.
    let day = mins < 24 * 60 ? day : Calendar.current.date(byAdding: .day, value: 1, to: day)!
    return Calendar.current.date(bySettingHour: mins / 60 % 24, minute: mins % 60, second: 0, of: day)!
}
private func time(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

/// Days kept drawn on each side of the ones in view, so a swipe has something to bring in.
private let spare = 3

/// How far the fingers have carried the days. Not observed by SwiftUI: a swipe only moves views.
private final class Slide {
    private(set) var x: CGFloat = 0
    let moved = PassthroughSubject<Bool, Never>()
    func move(to x: CGFloat, animated: Bool) {
        self.x = x
        moved.send(animated)
    }
    /// For when SwiftUI is about to redraw, so the old days are never shown in the new place.
    func set(_ x: CGFloat) { self.x = x }
}

/// Holds columns in a hosting view of their own and moves that view, so a swipe needs no layout.
private final class SlidingView: NSView {
    let host = NSHostingView(rootView: AnyView(EmptyView()))
    let slide: Slide
    var columnWidth: CGFloat = 0
    /// The day the drawn columns are centred on.
    var offset = 0
    private var listening: AnyCancellable?
    override var isFlipped: Bool { true }

    init(slide: Slide) {
        self.slide = slide
        super.init(frame: .zero)
        clipsToBounds = true
        host.safeAreaRegions = []
        addSubview(host)
        listening = slide.moved.sink { [weak self] animated in self?.place(animated: animated) }
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func place(animated: Bool) {
        NSAnimationContext.runAnimationGroup { context in
            // Zero also stops a settle still running, when the fingers come back.
            context.duration = animated ? 0.25 : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            host.animator().setFrameOrigin(NSPoint(x: CGFloat(offset - spare) * columnWidth + slide.x, y: 0))
        }
    }
}

private struct Slid<Content: View>: NSViewRepresentable {
    let slide: Slide
    let columnWidth: CGFloat
    let offset: Int
    /// All columns drawn, the spare ones included.
    let count: Int
    /// Nil to measure the content, which costs a layout pass of its own.
    let height: CGFloat?
    let content: Content
    @EnvironmentObject var store: Store

    func makeNSView(context: Context) -> SlidingView { SlidingView(slide: slide) }

    func updateNSView(_ view: SlidingView, context: Context) {
        let width = CGFloat(count) * columnWidth
        let recentred = view.offset != offset
        view.columnWidth = columnWidth
        view.offset = offset
        view.host.rootView = AnyView(content
            .frame(width: width, alignment: .topLeading)
            .environment(\.self, context.environment)
            .environmentObject(store))
        view.host.sizingOptions = height == nil ? [.intrinsicContentSize] : []
        view.host.setFrameSize(NSSize(width: width, height: height ?? view.host.fittingSize.height))
        view.place(animated: false)
        // New days must be drawn in the same frame as the view moves. A resize can wait its turn.
        if recentred { view.host.layoutSubtreeIfNeeded() }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SlidingView, context: Context) -> CGSize? {
        CGSize(width: CGFloat(count - 2 * spare) * columnWidth, height: nsView.host.frame.height)
    }
}

/// One thing in the all-day area, and the day columns and row it takes.
private struct TrayItem: Identifiable {
    enum Kind { case event(Event), task(TaskItem) }
    let kind: Kind
    let span: ClosedRange<Int>
    var row = 0
    var id: String {
        switch kind {
        case .event(let e): "e" + e.key
        // A task has one day, but the same id may come back on another.
        case .task(let t): "t\(t.id)\(span.lowerBound)"
        }
    }
}

/// Only the part of a bar that's on screen takes clicks.
private struct Visible: Shape {
    let leading: CGFloat, trailing: CGFloat
    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: leading, y: 0, width: max(0, rect.width - leading - trailing), height: rect.height))
    }
}

private let trayRow: CGFloat = 23

/// Turns sideways scrolling into sliding through days. Up and down still scrolls the hours.
private final class DayScroll: ObservableObject {
    /// The day the drawn columns are centred on during a scroll. It changes only when the spare
    /// days run low; the store hears the total when the scrolling ends.
    @Published private(set) var offset = 0
    let slide = Slide()
    var columnWidth: CGFloat = 120
    var hovering = false
    var blocked: () -> Bool = { false }
    var commit: (Int) -> Void = { _ in }
    private var pending: Task<Void, Never>?
    private var monitor: Any?
    private var sideways: Bool?

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return MainActor.assumeIsolated { self.handle(event) } ? nil : event
        }
    }

    /// Forgets the scroll in progress, when something else moves the calendar.
    func cancel() {
        pending?.cancel()
        // Momentum still coming from the same swipe must not carry on from the new date.
        sideways = false
        if offset != 0 {
            slide.set(0)
            offset = 0
        } else if slide.x != 0 {
            slide.move(to: 0, animated: false)
        }
    }

    func stop() {
        cancel()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private var daysMoved: Int { Int((-slide.x / columnWidth).rounded()) }

    private func follow(_ x: CGFloat, animated: Bool = false) {
        let days = Int((-x / columnWidth).rounded())
        if abs(days - offset) >= spare - 1 {
            // Redraws around the new day, which also puts the views in place.
            slide.set(x)
            offset = days
        } else {
            slide.move(to: x, animated: animated)
        }
    }

    /// Slides to the nearest day, then tells the store where that is.
    @MainActor private func settle(after delay: Duration) {
        pending?.cancel()
        pending = Task {
            do {
                // Momentum, or the next notch, may follow and cancel this.
                try await Task.sleep(for: delay)
                follow(-CGFloat(daysMoved) * columnWidth, animated: true)
                // The window redraws for the new date, so wait until nothing is moving.
                try await Task.sleep(for: .milliseconds(300))
            } catch { return }
            let total = daysMoved
            slide.set(0)
            offset = 0
            if total != 0 { commit(total) }
        }
    }

    /// True when the event slid the days, so the views below shouldn't see it.
    @MainActor private func handle(_ event: NSEvent) -> Bool {
        let x = event.scrollingDeltaX, y = event.scrollingDeltaY
        // A mouse wheel has no gesture: one notch (shift-scroll or tilt) is one day.
        if event.phase.isEmpty && event.momentumPhase.isEmpty {
            guard hovering, abs(x) > abs(y) else { return false }
            if !blocked() {
                follow(slide.x + (x > 0 ? columnWidth : -columnWidth), animated: true)
                settle(after: .zero)
            }
            return true
        }
        if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
            sideways = nil
            pending?.cancel()
        }
        if event.momentumPhase.contains(.began) { pending?.cancel() }
        // Also after a touch that didn't go sideways, which may have interrupted a slide.
        let ended = !event.phase.isDisjoint(with: [.ended, .cancelled])
            || !event.momentumPhase.isDisjoint(with: [.ended, .cancelled])
        defer { if ended { settle(after: .milliseconds(60)) } }
        // The direction is fixed for the whole swipe, so scrolling the hours never drifts across days.
        if sideways == nil && hovering && (x != 0 || y != 0) { sideways = abs(x) > abs(y) }
        guard sideways == true else { return false }
        if x != 0 && !blocked() {
            follow(slide.x + x)
        }
        return true
    }
}

struct CalendarView: View {
    @EnvironmentObject var store: Store
    @StateObject private var dayScroll = DayScroll()
    @AppStorage(Prefs.openHour.key) private var openHour = Prefs.openHour.value

    private var days: [Date] {
        store.days.map { Calendar.current.date(byAdding: .day, value: dayScroll.offset, to: $0)! }
    }

    var body: some View {
        let cal = Calendar.current
        let shown = self.days
        let stripDays = (-spare..<shown.count + spare).map { cal.date(byAdding: .day, value: $0, to: shown[0])! }
        let visibleEvents = store.events
        let workLocations = visibleEvents.filter(\.isWorkLocation)
        let allDayEvents = DayRows.order(visibleEvents.filter { $0.allDay == true && !$0.isWorkLocation })
        let (eventsByDay, tasksByDay) = bucketTimed(visibleEvents, stripDays: stripDays)
        VStack(spacing: 0) {
            notice
            GeometryReader { geo in
                let width = max(1, (geo.size.width - gutter) / CGFloat(store.dayCount))
                VStack(spacing: 0) {
                    // Above the grid, whose hosting view runs up under these two as it scrolls and
                    // would otherwise take anything dragged onto them.
                    header(width, shown: shown, stripDays: stripDays, workLocations: workLocations)
                        .zIndex(1)
                    tray(width, shown: shown, stripDays: stripDays, allDayEvents: allDayEvents)
                        .zIndex(1)
                    Divider()
                    grid(width, stripDays: stripDays, eventsByDay: eventsByDay, tasksByDay: tasksByDay)
                }
                .onChange(of: width, initial: true) { dayScroll.columnWidth = width }
            }
            .onHover { dayScroll.hovering = $0 }
        }
        .onAppear {
            dayScroll.blocked = { store.editor != nil }
            dayScroll.commit = { store.scroll(days: $0) }
            dayScroll.start()
        }
        // Fires on every assignment, so Today also ends a scroll that started on today.
        .onReceive(store.$anchor.dropFirst()) { _ in dayScroll.cancel() }
        .onDisappear { dayScroll.stop() }
        .background(Color.canvas)
    }

    /// Pre-buckets timed events, timed reminders, and deduplicated dated Trello cards across `stripDays` in a single pass.
    private func bucketTimed(_ visibleEvents: [Event], stripDays: [Date]) -> ([Date: [Event]], [Date: [TaskItem]]) {
        let cal = Calendar.current
        guard let stripStart = stripDays.first, let lastDay = stripDays.last,
              let stripEnd = cal.date(byAdding: .day, value: 1, to: lastDay) else {
            return ([:], [:])
        }
        let dayRanges = stripDays.map { (day: $0, next: cal.date(byAdding: .day, value: 1, to: $0)!) }
        var eventsByDay: [Date: [Event]] = [:]
        for e in visibleEvents where e.allDay != true {
            guard let s = e.startDate, let f = e.endDate, s < stripEnd, f > stripStart else { continue }
            for (day, next) in dayRanges where s < next && f > day {
                eventsByDay[day, default: []].append(e)
            }
        }
        var tasksByDay: [Date: [TaskItem]] = [:]
        if !store.hidden.contains(.reminders) {
            for r in store.reminders where r.allDay != true && (store.showDone || r.completed != true) {
                guard let due = DateParser.parse(r.due), due >= stripStart, due < stripEnd else { continue }
                tasksByDay[cal.startOfDay(for: due), default: []].append(.reminder(r))
            }
        }
        if !store.hidden.contains(.trello) {
            let timeblocks = store.data.timeblocks ?? []
            for c in store.cards where store.showDone || !c.isDone {
                guard let due = DateParser.parse(c.due), due >= stripStart, due < stripEnd else { continue }
                if TrelloCalendarFilter.isRepresentedByEvent(
                    card: c,
                    due: due,
                    visibleEvents: visibleEvents,
                    timeblocks: timeblocks,
                    calendar: cal
                ) { continue }
                tasksByDay[cal.startOfDay(for: due), default: []].append(.card(c))
            }
        }
        return (eventsByDay, tasksByDay)
    }

    /// The days on screen plus the spare ones, slid by the scroll in progress and cut off at the
    /// edges of the visible days.
    private func strip<Column: View>(_ width: CGFloat, stripDays: [Date], height: CGFloat? = nil, @ViewBuilder column: @escaping (Date) -> Column) -> some View {
        let inView = spare..<stripDays.count - spare
        return Slid(slide: dayScroll.slide, columnWidth: width, offset: dayScroll.offset, count: stripDays.count,
                    height: height,
                    content: HStack(alignment: .top, spacing: 0) {
                        ForEach(Array(stripDays.enumerated()), id: \.element) { i, day in
                            column(day).accessibilityHidden(!inView.contains(i))
                        }
                    })
    }

    @ViewBuilder private var notice: some View {
        if !store.pending.isEmpty {
            HStack {
                OutboxStatus().menuStyle(.borderlessButton).fixedSize()
                Spacer()
            }
            .font(.callout).padding(.horizontal, 12).padding(.vertical, 6)
            .background(Color.brass.opacity(0.12))
        }
        if !store.showSidebar && store.hiddenCalendarCount > 0 {
            let count = store.hiddenCalendarCount
            HStack(spacing: 8) {
                Label("\(count) calendar\(count == 1 ? "" : "s") hidden", systemImage: "eye.slash")
                    .foregroundStyle(Color.muted)
                Spacer()
                Button("Show Sidebar") { store.showSidebar = true }
                    .buttonStyle(.link)
            }
            .font(.caption)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(Color.surface)
        }
        if store.lampFocus {
            LampFocusBanner()
        }
        LiveMeetingStrip()
        let problem = store.data.errors?["calendar"]
        let sources = store.data.calendar?.sources.map { Array($0.values) } ?? []
        if let message = store.error ?? problem.map({ "Calendar sync issue: \($0)" })
            ?? (sources.contains("disconnected") ? "Showing read-only events. Sign in with Google to edit them." : nil) {
            HStack {
                Text(message).lineLimit(2)
                Spacer()
                ConnectionsButton(title: "Connections…")
            }
            .font(.callout).padding(.horizontal, 12).padding(.vertical, 6)
            .background(Color.brass.opacity(0.12))
        }
    }

    private func header(_ width: CGFloat, shown: [Date], stripDays: [Date], workLocations: [Event]) -> some View {
        let hasWorkLocations = !workLocations.isEmpty
        return HStack(spacing: 0) {
            Text("GMT\(TimeZone.current.secondsFromGMT() / 3600, format: .number.sign(strategy: .always()))")
                .font(.caption2).foregroundStyle(Color.muted).frame(width: gutter)
            strip(width, stripDays: stripDays) { day in
                let today = Calendar.current.isDateInToday(day)
                // A narrow column puts the number under the weekday, so neither wraps.
                let narrow = width < 76
                let layout = narrow ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 6))
                layout {
                    Text(day.formatted(.dateTime.weekday(.abbreviated))).foregroundStyle(today ? Color.brass : Color.muted)
                        .lineLimit(1).minimumScaleFactor(0.7)
                    if !narrow { Spacer() }
                    Text(day.formatted(.dateTime.day())).font(.title3.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(today ? Color.canvas : Color.parchment)
                        .fixedSize()
                        .padding(.horizontal, 6)
                        .background(today ? Color.brass : .clear, in: Capsule())
                }
                .padding(.horizontal, narrow ? 2 : 8).padding(.vertical, 6)
                .frame(width: width)
                .overlay(alignment: .bottom) { workLocation(day, from: workLocations) }
                .padding(.bottom, hasWorkLocations ? 12 : 0)
                .opacity(store.lampFocus && !today ? 0.45 : 1)
                .taskDrop(on: day, store: store)
            }
        }
    }

    /// All-day events and all-day reminders, placed in rows across these days.
    private func trayItems(_ days: [Date], allDayEvents: [Event], _ tasks: [Date: [TaskItem]], inView: ClosedRange<Int>) -> [TrayItem] {
        var items = allDayEvents.compactMap { event in
            event.columns(in: days).map { TrayItem(kind: .event(event), span: $0) }
        }
        for (i, day) in days.enumerated() {
            items += (tasks[day] ?? []).map { TrayItem(kind: .task($0), span: i...i) }
        }
        // What's on screen gets its rows first, so something on a day off screen can't push it down
        // below the height worked out for the days in view.
        items = items.filter { $0.span.overlaps(inView) } + items.filter { !$0.span.overlaps(inView) }
        let rows = DayRows.place(items.map(\.span))
        for i in items.indices { items[i].row = rows[i] }
        return items
    }

    private func tray(_ width: CGFloat, shown: [Date], stripDays: [Date], allDayEvents: [Event]) -> some View {
        let tasks = trayTasks()
        let items = trayItems(stripDays, allDayEvents: allDayEvents, tasks, inView: spare...spare + shown.count - 1)
        // The row keeps its height during a swipe and fits the new days once they settle.
        let rows = trayItems(store.days, allDayEvents: allDayEvents, tasks, inView: 0...store.days.count - 1).map { $0.row + 1 }.max() ?? 0
        let height = min(120, max(26, CGFloat(rows) * trayRow + 6))
        let total = CGFloat((items.map(\.row).max() ?? 0) + 1) * trayRow + 6
        return ScrollView(.vertical) {
            HStack(alignment: .top, spacing: 0) {
                Text("All day").font(.caption2).foregroundStyle(Color.muted).frame(width: gutter)
                Slid(slide: dayScroll.slide, columnWidth: width, offset: dayScroll.offset, count: stripDays.count,
                     height: total,
                     content: ZStack(alignment: .topLeading) {
                         ForEach(items) { item in
                             trayBar(item, stripDays, width)
                         }
                     }
                     .frame(width: width * CGFloat(stripDays.count), height: total, alignment: .topLeading))
                .contentShape(Rectangle())
                .dropDestination(for: String.self) { ids, location in
                    guard let id = ids.first else { return false }
                    store.drop(id, at: shown[max(0, min(shown.count - 1, Int(location.x / width)))], timed: false)
                    store.draggingTask = nil
                    store.dropHoverDay = nil
                    return true
                }
            }
            .font(.caption)
        }
        // Only the height animates, never the columns inside.
        .animation(.snappy(duration: 0.2)) { $0.frame(height: height) }
    }

    /// One bar, however many days it covers. `strip` has spare days off screen at each end.
    @ViewBuilder private func trayBar(_ item: TrayItem, _ strip: [Date], _ width: CGFloat) -> some View {
        let first = item.span.lowerBound, last = item.span.upperBound
        let w = max(1, CGFloat(item.span.count) * width - 6)
        let lastInView = strip.count - 1 - spare
        let onScreen = last >= spare && first <= lastInView
        // The name starts on the first day in view, not somewhere off to the left.
        let skip = onScreen ? CGFloat(max(0, spare - first)) * width : 0
        let past = onScreen ? CGFloat(max(0, last - lastInView)) * width : 0
        Group {
            switch item.kind {
            case .event(let event): eventBar(event, strip, skip: skip, past: past)
            case .task(let task):
                HStack(spacing: 4) {
                    CheckButton(task: task)
                    // Not a Button, which would keep the chip from being dragged.
                    GlyphTitle(title: task.title, shown: label(task)).lineLimit(1).strikethrough(task.done)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { open(task) }
                        .accessibilityAddTraits(.isButton)
                    if case .reminder(let r) = task, let rec = r.recurrence {
                        Image(systemName: "repeat").font(.caption2).foregroundStyle(.secondary).help(rec.summary)
                    }
                }
                .chip(task.tint)
                .opacity(store.lampFocus && !LampFocusWindow.contains(taskDue: task.due, allDay: task.allDay, done: task.done) ? 0.34 : 1)
                .onDrag {
                    store.draggingEvent = nil
                    store.draggingTask = task
                    return NSItemProvider(object: task.id as NSString)
                }
                .contextMenu { TaskMenu(task: task) }
            }
        }
        // In very thin columns, labels are cut off rather than run into the next day.
        .frame(width: w, height: trayRow - 3, alignment: .leading)
        .clipped()
        .contentShape(Visible(leading: skip, trailing: past))
        .allowsHitTesting(onScreen)
        // A day off screen is only there to slide in: VoiceOver shouldn't find it either.
        .accessibilityHidden(!onScreen)
        .offset(x: CGFloat(first) * width + 3, y: CGFloat(item.row) * trayRow + 3)
    }

    private func eventBar(_ event: Event, _ strip: [Date], skip: CGFloat, past: CGFloat) -> some View {
        let from = (event.startDate ?? strip[0]) < strip[0]
        let on = (event.endDate ?? strip[0]) > Calendar.current.date(byAdding: .day, value: 1, to: strip[strip.count - 1])!
        // Square where it carries on past what's drawn, round where it really starts or ends.
        let shape = UnevenRoundedRectangle(topLeadingRadius: from ? 0 : 5, bottomLeadingRadius: from ? 0 : 5,
                                           bottomTrailingRadius: on ? 0 : 5, topTrailingRadius: on ? 0 : 5)
        return Button { store.editor = .event(event) } label: {
            HStack(spacing: 5) {
                if event.isOOO { Text("OOO").font(.caption2.bold()).fixedSize() }
                if event.copies != nil { ColorTabs(event: event) }
                else if !event.isOOO { Circle().fill(event.tint).frame(width: 6, height: 6) }
                if event.isHiddenPreview == true { Image(systemName: "eye.slash") }
                GlyphTitle(title: event.summary ?? "").lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, skip + (from ? 6 : 8)).padding(.trailing, past + 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(event.blockTint.opacity(0.16))
            .overlay { if event.isOOO { Hatching() } }
            .clipShape(shape)
            .overlay(shape.strokeBorder(event.blockTint.opacity(0.45), lineWidth: 0.75))
            .foregroundStyle(Color.parchment)
            .opacity(store.lampFocus ? 0.34 : (event.isHiddenPreview == true ? 0.45 : 1))
        }
        .buttonStyle(.plain)
        .inviteStyle(event)
        .help(event.summary ?? "")
        .contextMenu { EventMenu(event: event) }
    }

    private func grid(_ width: CGFloat, stripDays: [Date], eventsByDay: [Date: [Event]], tasksByDay: [Date: [TaskItem]]) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        ForEach(firstHour..<lastHour, id: \.self) { hour in
                            Text(date(store.anchor, hour * 60).formatted(.dateTime.hour()))
                                .font(.caption2).foregroundStyle(Color.muted)
                                .frame(width: gutter, height: hourHeight, alignment: .top)
                                .id(hour)
                        }
                    }
                    strip(width, stripDays: stripDays, height: gridHeight) { day in
                        // Skips the columns a swipe only moved. Store changes still redraw them.
                        DayColumn(day: day, width: width, events: eventsByDay[day] ?? [], tasks: tasksByDay[day] ?? [], lampFocus: store.lampFocus)
                            .equatable()
                    }
                }
                .overlay(alignment: .topLeading) { nowPill }
            }
            .task {
                // The grid has no height yet when it first appears, so wait a moment.
                try? await Task.sleep(for: .milliseconds(50))
                proxy.scrollTo(OpenHour.scrollHour(openHour, first: firstHour, last: lastHour), anchor: .top)
            }
            .onChange(of: openHour) { _, newValue in
                withAnimation(.snappy) {
                    proxy.scrollTo(OpenHour.scrollHour(newValue, first: firstHour, last: lastHour), anchor: .top)
                }
            }
            .onChange(of: store.lampFocus) { _, active in
                if active {
                    withAnimation(.snappy) {
                        proxy.scrollTo(OpenHour.scrollHour(OpenHour.currentTime, first: firstHour, last: lastHour), anchor: .top)
                    }
                }
            }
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
        }
    }

    private var nowPill: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let mins = minutes(context.date)
            if mins >= firstHour * 60 && mins <= lastHour * 60 {
                Text(time(context.date)).font(.caption2.bold()).monospacedDigit()
                    .foregroundStyle(Color.canvas).padding(.horizontal, 4)
                    .background(Color.brass, in: Capsule())
                    .frame(width: gutter)
                    .offset(y: yFor(mins) - 7)
            }
        }
    }

    @ViewBuilder private func workLocation(_ day: Date, from workLocations: [Event]) -> some View {
        let next = Calendar.current.date(byAdding: .day, value: 1, to: day)!
        if let event = workLocations.first(where: {
            guard let s = $0.startDate, let e = $0.endDate else { return false }
            return s < next && e > day
        }) {
            Button { store.editor = .event(event) } label: {
                Label(event.summary ?? "", systemImage: "mappin").font(.caption2).lineLimit(1)
                    .foregroundStyle(Color.muted)
            }
            .buttonStyle(.plain)
            .offset(y: 8)
        }
    }

    /// Sorts all-day reminders into days once, so the columns don't each search every task.
    private func trayTasks() -> [Date: [TaskItem]] {
        var tasks: [TaskItem] = []
        if !store.hidden.contains(.reminders) {
            tasks += store.reminders.filter { $0.allDay == true }.map(TaskItem.reminder)
        }
        var days: [Date: [TaskItem]] = [:]
        for task in tasks {
            guard let due = task.due, store.showDone || !task.done else { continue }
            days[Calendar.current.startOfDay(for: due), default: []].append(task)
        }
        return days
    }

    private func label(_ task: TaskItem) -> String {
        if case .card(let c) = task, let total = c.checkTotal, total > 0 { return "\(task.title) (\(c.checkDone ?? 0)/\(total))" }
        return task.title
    }

    private func open(_ task: TaskItem) {
        switch task {
        case .reminder(let r): store.editor = .reminder(r)
        case .card(let c): store.editor = .card(c)
        }
    }
}

extension View {
    /// Schedules a task from the queue on this day.
    func taskDrop(on day: Date, store: Store) -> some View {
        contentShape(Rectangle()).dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first else { return false }
            store.drop(id, at: day, timed: false)
            store.draggingTask = nil
            store.dropHoverDay = nil
            return true
        }
    }
}

private extension View {
    func chip(_ color: Color) -> some View {
        padding(.horizontal, 6).padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(color.opacity(0.4)))
            .foregroundStyle(Color.parchment)
    }
}

private struct Placed: Identifiable {
    enum Kind { case event(Event), task(TaskItem) }
    let kind: Kind
    let start: Int, end: Int
    var column = 0, columns = 1
    var id: String {
        switch kind {
        case .event(let e): "e\(e.account ?? "")\(e.id)"
        case .task(let t): t.id
        }
    }
}

/// Splits overlapping items into side-by-side columns.
private func layOut(_ items: [Placed]) -> [Placed] {
    let sorted = items.sorted { ($0.start, -$0.end) < ($1.start, -$1.end) }
    return zip(sorted, sideBySide(sorted.map { ($0.start, $0.end) })).map { item, place in
        var item = item
        (item.column, item.columns) = (place.column, place.columns)
        return item
    }
}

private struct DayColumn: View, Equatable {
    let day: Date
    let width: CGFloat
    let events: [Event]
    let tasks: [TaskItem]
    let lampFocus: Bool
    @EnvironmentObject var store: Store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Local state lives in a Box: see build.sh about the @State macro.
    @StateObject private var draft = Box<ClosedRange<Int>?>(nil)
    @StateObject private var hoverMinutes = Box<Int?>(nil)

    nonisolated static func == (a: DayColumn, b: DayColumn) -> Bool {
        a.day == b.day && a.width == b.width && a.events == b.events && a.tasks == b.tasks && a.lampFocus == b.lampFocus
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Hour lines, and the surface for drag-to-create.
            // One drawing rather than a view per hour and day.
            Canvas { context, size in
                for y in stride(from: 0, to: size.height, by: hourHeight) {
                    context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(.hairline))
                }
            }
            .frame(height: gridHeight)
            .background(Calendar.current.isDateInToday(day) ? Color.brass.opacity(0.04) : .clear)
            .background(hoverMinutes.value != nil ? Color.brass.opacity(0.05) : .clear)
            .contentShape(Rectangle())
            .gesture(create)

            if let draft = draft.value {
                Text("\(time(date(day, draft.lowerBound))) – \(time(date(day, draft.upperBound)))")
                    .font(.caption).padding(4)
                    .frame(width: width - 4, height: yFor(draft.upperBound) - yFor(draft.lowerBound), alignment: .topLeading)
                    .background(Color.brass.opacity(0.3), in: RoundedRectangle(cornerRadius: 7))
                    .offset(x: 2, y: yFor(draft.lowerBound))
            }

            ForEach(layOut(items)) { placed in
                let w = width / CGFloat(placed.columns)
                let dimmed: Bool = {
                    guard lampFocus else { return false }
                    switch placed.kind {
                    case .event(let e): return !LampFocusWindow.contains(event: e)
                    case .task(let t): return !LampFocusWindow.contains(taskDue: t.due, allDay: t.allDay, done: t.done)
                    }
                }()
                GridBlock(placed: placed, day: day, columnWidth: width, slim: w < 72, dimmedByLamp: dimmed)
                    .frame(width: max(1, w - 4), height: max(24, yFor(placed.end) - yFor(placed.start) - 2))
                    .offset(x: CGFloat(placed.column) * w + 2, y: yFor(placed.start))
            }

            if let mins = hoverMinutes.value {
                let dragTask = store.draggingTask
                let isCard: Bool = {
                    if case .card = dragTask { return true }
                    return dragTask == nil
                }()
                DropLandingShadow(
                    tint: dragTask?.tint ?? .brass,
                    timeLabel: time(date(day, mins)),
                    title: dragTask?.title,
                    isTask: true,
                    isCard: isCard,
                    flipPillBelow: mins <= firstHour * 60 + 15
                )
                .frame(width: max(1, width - 4), height: max(26, yFor(mins + 30) - yFor(mins) - 2))
                .offset(x: 2, y: yFor(mins))
                .animation(reduceMotion ? nil : .snappy(duration: 0.11), value: mins)
            }

            LampBeamOverlay(day: day, firstHour: firstHour, lastHour: lastHour, hourHeight: hourHeight, active: lampFocus)

            if Calendar.current.isDateInToday(day) {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    let mins = minutes(context.date)
                    if mins >= firstHour * 60 && mins <= lastHour * 60 {
                        ZStack(alignment: .leading) {
                            Color.brass.frame(height: 2)
                            NowEmberDot().offset(x: -5)
                        }
                        .offset(y: yFor(mins) - 1)
                    }
                }
                .allowsHitTesting(false)
            }
        }
        .frame(width: width, height: gridHeight, alignment: .topLeading)
        .overlay(alignment: .leading) { Color.hairline.frame(width: 1) }
        .onDrop(of: [.utf8PlainText], delegate: DayColumnDropDelegate(day: day, store: store, hoverMinutes: hoverMinutes))
    }

    private var create: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { g in
                // The far end may reach the last hour itself, so an event can run to midnight.
                let a = snapped(g.startLocation.y), b = snapped(g.location.y, latest: lastHour * 60)
                draft.value = min(a, b)...max(max(a, b), min(a, b) + 15)
            }
            .onEnded { _ in
                if let range = draft.value {
                    store.editor = .capture(.event, title: "", start: date(day, range.lowerBound))
                    CaptureDefaults.end = date(day, range.upperBound)
                }
                draft.value = nil
            }
    }

    private var items: [Placed] {
        let cal = Calendar.current
        let next = cal.date(byAdding: .day, value: 1, to: day)!
        var out: [Placed] = []
        for e in events {
            guard let s = e.startDate, let f = e.endDate, s < next, f > day else { continue }
            let start = max(firstHour * 60, s < day ? 0 : minutes(s))
            let end = min(lastHour * 60, max(start + 22, f >= next ? 24 * 60 : minutes(f)))
            if start < lastHour * 60 && end > firstHour * 60 { out.append(Placed(kind: .event(e), start: start, end: end)) }
        }
        for task in tasks {
            guard let due = task.due else { continue }
            let start = max(firstHour * 60, min(lastHour * 60 - 28, minutes(due)))
            out.append(Placed(kind: .task(task), start: start, end: start + 28))
        }
        return out
    }
}

/// Live 15-minute-snapped drop target delegate for macOS timeline columns.
private struct DayColumnDropDelegate: DropDelegate {
    let day: Date
    let store: Store
    let hoverMinutes: Box<Int?>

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
        hoverMinutes.value = nil
        if store.dropHoverDay == day { store.dropHoverDay = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        let mins = snapped(info.location.y)
        hoverMinutes.value = nil
        store.dropHoverDay = nil
        store.draggingTask = nil
        guard let provider = info.itemProviders(for: [.utf8PlainText]).first else { return false }
        let targetStore = store
        let targetDate = date(day, mins)
        provider.loadDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier) { data, _ in
            guard let data, let id = String(data: data, encoding: .utf8), !id.isEmpty else { return }
            Task { @MainActor in
                targetStore.drop(id, at: targetDate, timed: true)
            }
        }
        return true
    }

    private func updateHover(_ y: CGFloat) {
        let mins = snapped(y)
        if hoverMinutes.value != mins { hoverMinutes.value = mins }
        if store.dropHoverDay != day { store.dropHoverDay = day }
    }
}

/// End time picked by drag-to-create, read by the quick capture sheet.
@MainActor enum CaptureDefaults { static var end: Date? }

private struct GridBlock: View {
    let placed: Placed
    let day: Date
    let columnWidth: CGFloat
    /// Too little room beside other items for the checkbox as well as the title.
    let slim: Bool
    let dimmedByLamp: Bool
    @EnvironmentObject var store: Store
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Gesture state snaps back by itself if a drag is cancelled without ending.
    @GestureState private var moving = CGSize.zero
    @GestureState private var stretching = CGFloat.zero
    @GestureState private var stretchingTop = CGFloat.zero

    var body: some View {
        switch placed.kind {
        case .event(let event): eventBlock(event)
        case .task(let task):
            let isCard: Bool = { if case .card = task { return true }; return false }()
            let shownTitle: String = {
                if case .card(let c) = task, let total = c.checkTotal, total > 0 {
                    return "\(task.title) (\(c.checkDone ?? 0)/\(total))"
                }
                return task.title
            }()
            HStack(spacing: 4) {
                // Completing it is still in the right-click menu.
                if !slim { CheckButton(task: task) }
                Button {
                    switch task {
                    case .reminder(let r): store.editor = .reminder(r)
                    case .card(let c): store.editor = .card(c)
                    }
                } label: {
                    // Two lines where the block has the height, so a narrow one still reads.
                    GlyphTitle(title: task.title, shown: shownTitle).lineLimit(yFor(placed.end) - yFor(placed.start) >= 28 ? 2 : 1)
                        .strikethrough(task.done)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                if !slim, case .reminder(let r) = task, let rec = r.recurrence {
                    Image(systemName: "repeat").font(.caption2).foregroundStyle(.secondary).help(rec.summary)
                }
            }
            .font(.caption).foregroundStyle(Color.parchment)
            .padding(.horizontal, slim ? 3 : 5).frame(maxHeight: .infinity)
            .help(shownTitle)
            .background(task.tint.opacity(0.18), in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                if isCard {
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(task.tint.opacity(0.55), style: StrokeStyle(lineWidth: 0.75, dash: [4, 2.5]))
                } else {
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(task.tint.opacity(0.45))
                }
            }
            .opacity(store.dropHoverDay != nil && store.draggingTask?.id == task.id ? 0.32 : (dimmedByLamp ? 0.36 : 1))
            .onDrag {
                store.draggingEvent = nil
                store.draggingTask = task
                return NSItemProvider(object: task.id as NSString)
            }
            .contextMenu { TaskMenu(task: task) }
        }
    }

    @ViewBuilder private func eventBlock(_ event: Event) -> some View {
        let past = (event.endDate ?? .now) < .now
        let tall = yFor(placed.end) - yFor(placed.start) >= 38
        let joinURL = (!past && !event.isDeclined && !event.isOOO) ? event.meetingURL : nil
        let showJoinText = joinURL != nil && tall && columnWidth >= 120
        let block = VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                if event.isOOO { Text("OOO").font(.caption2.bold()).fixedSize() }
                if event.copies != nil { ColorTabs(event: event) }
                else if !event.isOOO { Circle().fill(event.tint).frame(width: 6, height: 6) }
                if event.isHiddenPreview == true { Image(systemName: "eye.slash") }
                GlyphTitle(title: event.summary ?? "").fontWeight(.semibold).lineLimit(tall ? 2 : 1)
                if joinURL == nil && event.meetingURL != nil { Image(systemName: "video").foregroundStyle(.secondary) }
                if event.isReadOnly { Image(systemName: "lock") }
                if joinURL != nil {
                    Spacer(minLength: showJoinText ? 48 : 22)
                }
            }
            if tall, let s = event.startDate, let e = event.endDate {
                Text("\(time(s)) – \(time(e))" + (event.meetingURL == nil && !(event.location ?? "").isEmpty ? " · \(event.location!)" : ""))
                    .foregroundStyle(Color.muted).lineLimit(1).monospacedDigit()
            }
            Spacer(minLength: 0)
        }
        .font(.caption).foregroundStyle(Color.parchment)
        .padding(.horizontal, 6).padding(.vertical, 3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.surface)
        .background(event.blockTint.opacity(0.18))
        .background(Color.canvas)
        .overlay { if event.isOOO { Hatching() } }
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(isStretching ? Color.brass : event.blockTint.opacity(0.55), lineWidth: isStretching ? 1.5 : 1)
        )
        .overlay(alignment: .top) {
            if !event.isReadOnly && (event.startDate.map { $0 >= date(day, firstHour * 60) } ?? false) {
                Color.clear.frame(height: 6).contentShape(Rectangle())
                    .pointerStyle(.rowResize)
                    .highPriorityGesture(resizeTop(event))
            }
        }
        .overlay(alignment: .bottom) {
            if !event.isReadOnly && (event.endDate.map { $0 <= date(day, lastHour * 60) } ?? false) {
                Color.clear.frame(height: 7).contentShape(Rectangle())
                    .pointerStyle(.rowResize)
                    .highPriorityGesture(resize(event))
            }
        }
        .overlay(alignment: stretchingTop != 0 ? .top : .bottom) {
            if isStretching {
                let preview = resizePreviewRange
                let dur = EventResizeMath.durationLabel(minutes: max(EventResizeMath.minDurationMinutes, preview.end - preview.start))
                Text("\(time(date(day, preview.start))) – \(time(date(day, preview.end))) · \(dur)")
                    .font(.caption2.weight(.bold))
                    .monospacedDigit()
                    .fixedSize()
                    .foregroundStyle(Color.canvas)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.brass, in: Capsule())
                    .shadow(color: Color.black.opacity(0.22), radius: 4, x: 0, y: 1)
                    .offset(y: stretchingTop != 0 ? -18 : 18)
                    .allowsHitTesting(false)
            }
        }
        .padding(.top, clampedTopPadding)
        .padding(.bottom, -clampedBottomStretch)
        // Lifted softly while dragged, casting a grounded shadow over its landing outline underneath.
        .opacity(moving != .zero ? 0.72 : event.isHiddenPreview == true ? 0.45 : dimmedByLamp ? 0.36 : past ? 0.52 : 1)
        .shadow(color: moving != .zero ? Color.black.opacity(0.28) : .clear, radius: moving != .zero ? 10 : 0, x: 0, y: moving != .zero ? 6 : 0)
        .offset(moving)
        .background(alignment: .topLeading) { if moving != .zero { dropPreview(event) } }
        .zIndex(moving == .zero && !isStretching ? 0 : 10)
        .contentShape(Rectangle())
        .onTapGesture { store.editor = .event(event) }
        .gesture(move(event), including: event.isReadOnly ? .subviews : .all)
        .overlay(alignment: .topTrailing) {
            if let url = joinURL, moving == .zero {
                Button { openURL(url) } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "video.fill").font(.system(size: 9, weight: .semibold))
                        if showJoinText {
                            Text("Join").font(.caption2.weight(.semibold))
                        }
                    }
                    .foregroundStyle(Color.canvas)
                    .padding(.horizontal, showJoinText ? 6 : 5)
                    .padding(.vertical, 2.5)
                    .background(Color.brass, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(4)
                .help(event.meetingJoinLabel)
                .accessibilityLabel(event.meetingJoinLabel)
            }
        }
        .inviteStyle(event)
        .help(event.summary ?? "")
        .contextMenu { EventMenu(event: event) }
        // One thing to VoiceOver, saying what the block shows with color and position.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken(event))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { store.editor = .event(event) }

        if let url = event.meetingURL {
            block.accessibilityAction(named: event.meetingJoinLabel) { openURL(url) }
        } else {
            block
        }
    }

    private func spoken(_ event: Event) -> String {
        event.accessibilitySummary(timeFormatter: time)
    }

    private func move(_ event: Event) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .global)
            .updating($moving) { value, state, _ in state = value.translation }
            .onEnded { g in
                guard let s = event.startDate, let e = event.endDate,
                      let target = landing(event, after: g.translation) else { return }
                if target.start != s { Task { await store.move(event, start: target.start, end: target.start.addingTimeInterval(e.timeIntervalSince(s))) } }
            }
    }

    /// Where a drag of this far would put the event: days and minutes moved, and the new start.
    private func landing(_ event: Event, after translation: CGSize) -> (days: Int, minutes: Int, start: Date)? {
        let cal = Calendar.current
        let days = Int((translation.width / columnWidth).rounded())
        guard let s = event.startDate,
              let shift = event.dragShift(Double(translation.height / hourHeight) * 60, on: day, hours: firstHour..<lastHour),
              let moved = cal.date(byAdding: .day, value: days, to: s) else { return nil }
        return (days, shift, moved.addingTimeInterval(Double(shift * 60)))
    }

    /// Grounded landing shadow with the new time range, underneath the dragged event.
    @ViewBuilder private func dropPreview(_ event: Event) -> some View {
        if let target = landing(event, after: moving) {
            let duration = (event.startDate != nil && event.endDate != nil) ? max(15 * 60, event.endDate!.timeIntervalSince(event.startDate!)) : 3600
            let targetEnd = target.start.addingTimeInterval(duration)
            DropLandingShadow(
                tint: event.tint,
                timeLabel: "\(time(target.start)) – \(time(targetEnd))",
                title: event.summary,
                isTask: false,
                flipPillBelow: minutes(target.start) <= firstHour * 60 + 15
            )
            .offset(x: CGFloat(target.days) * columnWidth, y: CGFloat(target.minutes) / 60 * hourHeight)
            .animation(reduceMotion ? nil : .snappy(duration: 0.11), value: target.start)
        }
    }

    private var isStretching: Bool { stretching != 0 || stretchingTop != 0 }

    private var clampedTopPadding: CGFloat {
        let baseHeight = max(20, yFor(placed.end) - yFor(placed.start))
        return min(baseHeight - 20, stretchingTop)
    }

    private var clampedBottomStretch: CGFloat {
        let baseHeight = max(20, yFor(placed.end) - yFor(placed.start))
        return max(-(baseHeight - 20), stretching)
    }

    private var resizePreviewRange: (start: Int, end: Int) {
        if stretchingTop != 0 {
            return EventResizeMath.resizedRange(
                edge: .top,
                originalStartMinutes: placed.start,
                originalEndMinutes: placed.end,
                deltaY: Double(stretchingTop),
                hourHeight: Double(hourHeight),
                minMinute: firstHour * 60,
                maxMinute: lastHour * 60
            )
        }
        return EventResizeMath.resizedRange(
            edge: .bottom,
            originalStartMinutes: placed.start,
            originalEndMinutes: placed.end,
            deltaY: Double(stretching),
            hourHeight: Double(hourHeight),
            minMinute: firstHour * 60,
            maxMinute: lastHour * 60
        )
    }

    private func resizeTop(_ event: Event) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .updating($stretchingTop) { value, state, _ in state = value.translation.height }
            .onEnded { g in
                guard let s = event.startDate, let e = event.endDate else { return }
                let range = EventResizeMath.resizedRange(
                    edge: .top,
                    originalStartMinutes: placed.start,
                    originalEndMinutes: placed.end,
                    deltaY: Double(g.translation.height),
                    hourHeight: Double(hourHeight),
                    minMinute: firstHour * 60,
                    maxMinute: lastHour * 60
                )
                let (newStart, newEnd) = EventResizeMath.dates(
                    edge: .top,
                    on: day,
                    startMinutes: range.start,
                    endMinutes: range.end,
                    originalStart: s,
                    originalEnd: e
                )
                if newStart != s && newStart < e {
                    Task { await store.move(event, start: newStart, end: newEnd, verb: "Resized") }
                }
            }
    }

    private func resize(_ event: Event) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .updating($stretching) { value, state, _ in state = value.translation.height }
            .onEnded { g in
                guard let s = event.startDate, let e = event.endDate else { return }
                let range = EventResizeMath.resizedRange(
                    edge: .bottom,
                    originalStartMinutes: placed.start,
                    originalEndMinutes: placed.end,
                    deltaY: Double(g.translation.height),
                    hourHeight: Double(hourHeight),
                    minMinute: firstHour * 60,
                    maxMinute: lastHour * 60
                )
                let (newStart, newEnd) = EventResizeMath.dates(
                    edge: .bottom,
                    on: day,
                    startMinutes: range.start,
                    endMinutes: range.end,
                    originalStart: s,
                    originalEnd: e
                )
                if newEnd != e && newEnd > s {
                    Task { await store.move(event, start: newStart, end: newEnd, verb: "Resized") }
                }
            }
    }
}
