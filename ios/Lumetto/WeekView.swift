import SwiftUI
import UniformTypeIdentifiers

/// Multi-day schedule grid (1/3/5/7/List on iPad, merged 3D/List on iPhone) with drag-to-schedule
/// and inline iPad side rails.
struct WeekView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.lumettoTheme) private var activeTheme
    @AppStorage("weekSpan") private var storedSpan = 3
    @AppStorage("ipadWeekSpan") private var ipadSpan = 5
    @AppStorage("ipadWeekSidebar") private var showIpadSidebar = true
    @AppStorage("firstHour") private var firstHour = 6
    @AppStorage("lastHour") private var lastHour = 23
    @AppStorage("openHour") private var openHour = 7
    @AppStorage("weekHourHeight") private var storedHourHeight: Double = 60
    @State private var allDayOpen = false
    @State private var longPressTick = 0
    @State private var zoomBoundTick = 0
    @State private var pinchScale: CGFloat = 1
    @State private var expandedSlot: ReminderCluster?
    @State private var showingDatePicker = false
    @State private var resizeSession: EventResizeSession? = nil
    @State private var resizeHapticTick = 0
    @State private var hoverDay: Date? = nil
    @State private var hoverMinutes: Int? = nil
    @State private var snapHapticTick = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum WeekMode: Int {
        case oneDay = 1
        case threeDay = 3
        case fiveDay = 5
        case fullWeek = 70
        case agenda = 7
    }

    private var isRegular: Bool { horizontalSizeClass == .regular }
    private var effectiveMode: WeekMode {
        if isRegular {
            return WeekMode(rawValue: ipadSpan) ?? .fiveDay
        }
        return WeekMode(rawValue: storedSpan) == .agenda ? .agenda : .threeDay
    }
    private var spanDays: Int {
        switch effectiveMode {
        case .oneDay: 1
        case .threeDay: 3
        case .fiveDay: 5
        case .fullWeek, .agenda: 7
        }
    }
    private var compactSpanBinding: Binding<Int> {
        Binding(
            get: { effectiveMode == .agenda ? WeekMode.agenda.rawValue : WeekMode.threeDay.rawValue },
            set: { storedSpan = $0 }
        )
    }

    // Scales cleanly with Dynamic Type while keeping the rail slim and multi-day columns roomy.
    @ScaledMetric(relativeTo: .caption) private var typeScaleRef: CGFloat = 10
    @ScaledMetric(relativeTo: .caption2) private var gutter: CGFloat = 34
    @ScaledMetric(relativeTo: .caption) private var timeWidth: CGFloat = 58
    @ScaledMetric(relativeTo: .callout) private var todayBadgeSize: CGFloat = 32

    private let minHourHeight: CGFloat = 34
    private let maxHourHeight: CGFloat = 132
    private let trailingMargin: CGFloat = 4

    /// Live hour height driven by persisted pinch-to-zoom and Dynamic Type.
    private var hourHeight: CGFloat {
        let base = min(maxHourHeight, max(minHourHeight, CGFloat(storedHourHeight) * pinchScale))
        return base * max(0.85, min(1.35, typeScaleRef / 10))
    }

    /// Three or five days start at the chosen day; seven are its calendar week.
    private var days: [Date] {
        let cal = Calendar.current
        let start = spanDays == 7 ? cal.dateInterval(of: .weekOfYear, for: mobile.day)!.start : mobile.day
        return (0..<spanDays).map { cal.date(byAdding: .day, value: $0, to: start)! }
    }

    private var visibleRange: ClosedRange<Date> {
        let cal = Calendar.current
        let list = days
        let first = cal.startOfDay(for: list.first ?? mobile.day)
        let last = cal.startOfDay(for: list.last ?? first)
        return first...max(first, last)
    }

    private struct ReminderCluster: Identifiable {
        let id: String
        let day: Date
        let startMinutes: Int
        let tasks: [TaskItem]
    }

    private struct WeekBlock: Identifiable {
        enum Item {
            case event(Event)
            case tasks([TaskItem])
        }
        let id: String
        let item: Item
        let start: Int
        let end: Int
        var column = 0
        var columns = 1
    }

    private struct Column: Identifiable {
        let day: Date
        let allDay: [Event]
        let above: [TaskItem]
        let blocks: [Block]
        let weekBlocks: [WeekBlock]
        var id: Date { day }
    }

    private func bookedSummary(_ columns: [Column]) -> String? {
        var seen = Set<String>()
        var totalMins = 0
        for col in columns {
            for block in col.weekBlocks {
                guard case .event(let ev) = block.item,
                      !ev.isDeclined, !ev.isOOO, ev.isHiddenPreview != true,
                      seen.insert(ev.key).inserted else { continue }
                totalMins += max(0, block.end - block.start)
            }
        }
        guard totalMins > 0 else { return nil }
        return "\(EventResizeMath.durationLabel(minutes: totalMins)) booked"
    }

    var body: some View {
        let _ = activeTheme
        let tasks = store.tasksByDay
        let columns = days.map { column($0, tasks[$0] ?? []) }
        let weekBlocks = columns.flatMap(\.weekBlocks)
        let first = min(firstHour, weekBlocks.map { $0.start / 60 }.min() ?? firstHour)
        let last = max(lastHour, first + 1, weekBlocks.map { ($0.end + 59) / 60 }.max() ?? lastHour)
        let showsToday = days.contains { Calendar.current.isDateInToday($0) }
        let capacityText = isRegular ? bookedSummary(columns) : nil

        NavigationStack {
            Group {
                if isRegular {
                    HStack(spacing: 0) {
                        if showIpadSidebar {
                            DeskLeftSidebar(visibleRange: visibleRange)
                                .frame(width: 218)
                            Divider().overlay(Color.hairline)
                        }
                        if mobile.showIpadRightRail {
                            DuoSplitContainer(storageKey: "splitRatio.week", primaryRatio: 0.72, minPaneWidth: 260) {
                                centerPane(columns, first: first, last: last, showsToday: showsToday)
                            } secondary: {
                                DeskRightRail()
                            }
                        } else {
                            centerPane(columns, first: first, last: last, showsToday: showsToday)
                        }
                    }
                } else {
                    centerPane(columns, first: first, last: last, showsToday: showsToday)
                }
            }
            .background(Color.canvas)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 6) {
                        if isRegular {
                            Button {
                                let toggle = { showIpadSidebar.toggle() }
                                if reduceMotion { toggle() } else { withAnimation(.snappy, toggle) }
                            } label: {
                                Image(systemName: "sidebar.left")
                                    .foregroundStyle(showIpadSidebar ? Color.brass : .primary)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel(showIpadSidebar ? "Hide sidebar" : "Show sidebar")
                        }

                        Button {
                            showingDatePicker = true
                        } label: {
                            HStack(spacing: 3) {
                                Text(title)
                                    .font(isRegular ? .headline : .subheadline.weight(.semibold))
                                    .foregroundStyle(Color.parchment)
                                    .lineLimit(1)
                                    .contentTransition(.numericText())
                                Image(systemName: "chevron.down")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.muted)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens date picker")
                        .popover(isPresented: $showingDatePicker) {
                            DatePicker(
                                "Jump to date",
                                selection: Binding(
                                    get: { mobile.day },
                                    set: {
                                        mobile.select($0)
                                        showingDatePicker = false
                                    }
                                ),
                                displayedComponents: .date
                            )
                            .datePickerStyle(.graphical)
                            .padding()
                            .frame(minWidth: 320)
                            .presentationCompactAdaptation(.popover)
                        }

                        if !showsToday {
                            Button("Today") {
                                if reduceMotion { mobile.select(.now) } else { withAnimation(.snappy) { mobile.select(.now) } }
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.brass)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.brass.opacity(0.14), in: Capsule())
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                            .buttonStyle(.plain)
                        }

                        if let capacityText {
                            Text(capacityText)
                                .font(.caption2.weight(.medium))
                                .monospacedDigit()
                                .foregroundStyle(Color.muted)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.surface, in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.hairline, lineWidth: 0.75))
                                .lineLimit(1)
                        }
                    }
                }

                ToolbarItem(placement: .principal) {
                    if isRegular {
                        Picker("View", selection: $ipadSpan) {
                            Text("1").tag(WeekMode.oneDay.rawValue)
                            Text("3").tag(WeekMode.threeDay.rawValue)
                            Text("5").tag(WeekMode.fiveDay.rawValue)
                            Text("7").tag(WeekMode.fullWeek.rawValue)
                            Text("List").tag(WeekMode.agenda.rawValue)
                        }
                        .pickerStyle(.segmented)
                    } else {
                        Picker("View", selection: compactSpanBinding) {
                            Text("3D").tag(WeekMode.threeDay.rawValue)
                            Text("List").tag(WeekMode.agenda.rawValue)
                        }
                        .pickerStyle(.segmented)
                    }
                }

                if isRegular {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            let apply = {
                                store.toggleLampFocus()
                                if store.lampFocus && !showsToday { mobile.select(.now) }
                            }
                            if reduceMotion { apply() } else { withAnimation(.snappy, apply) }
                        } label: {
                            Image(systemName: store.lampFocus ? "lamp.desk.fill" : "lamp.desk")
                                .foregroundStyle(store.lampFocus ? Color.brass : .primary)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Lamp Focus")
                        .accessibilityValue(store.lampFocus ? "On, next 3 hours" : "Off")
                    }

                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            let toggle = { mobile.showIpadRightRail.toggle() }
                            if reduceMotion { toggle() } else { withAnimation(.snappy, toggle) }
                        } label: {
                            Image(systemName: "sidebar.right")
                                .foregroundStyle(mobile.showIpadRightRail ? Color.brass : .primary)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(mobile.showIpadRightRail ? "Hide right rail" : "Show right rail")
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    CaptureToolbarButton(day: mobile.day, showLabel: isRegular)
                }

                ToolbarItem(placement: .topBarTrailing) { MoreMenu() }
            }
        }
        .sheet(item: $expandedSlot) { cluster in
            reminderClusterSheet(cluster)
        }
        .sensoryFeedback(.selection, trigger: storedSpan)
        .sensoryFeedback(.selection, trigger: ipadSpan)
        .sensoryFeedback(.selection, trigger: mobile.day)
        .sensoryFeedback(.selection, trigger: snapHapticTick)
        .sensoryFeedback(.impact(weight: .light), trigger: longPressTick)
        .sensoryFeedback(.impact(flexibility: .rigid), trigger: zoomBoundTick)
        .sensoryFeedback(.selection, trigger: resizeHapticTick)
    }

    private func centerPane(_ columns: [Column], first: Int, last: Int, showsToday: Bool) -> some View {
        VStack(spacing: 0) {
            weekNotices
            if store.lampFocus && showsToday { LampFocusBanner() }
            if effectiveMode == .agenda {
                Divider().overlay(Color.hairline)
                agenda(columns)
            } else {
                header(columns)
                Divider().overlay(Color.hairline)
                dayColumnsGrid(columns, first: first, last: last, showsToday: showsToday)
            }
        }
    }

    @ViewBuilder private var weekNotices: some View {
        let messages = [
            store.error,
            store.data.errors?["calendar"].map { "Calendar: \($0)" },
            store.data.reminders?.error,
            store.data.trello?.error,
        ].compactMap { $0 }

        if !store.pending.isEmpty {
            OutboxStatus()
                .font(.footnote)
                .foregroundStyle(Color.brass)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.brass.opacity(0.12))
        }
        if !messages.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(messages, id: \.self) {
                        Label($0, systemImage: "exclamationmark.triangle").lineLimit(2)
                    }
                }
                Spacer(minLength: 4)
                Button("Settings") { mobile.route = .settings }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.brass)
            }
            .font(.footnote)
            .foregroundStyle(Color.brass)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Color.brass.opacity(0.12))
        }
    }

    // MARK: - 3-Day / 7-Day Grid

    private func dayColumnsGrid(_ columns: [Column], first: Int, last: Int, showsToday: Bool) -> some View {
        let denseColumn = columns.count >= 7
        return ScrollViewReader { proxy in
            ScrollView {
                ZStack(alignment: .topLeading) {
                    HStack(alignment: .top, spacing: 0) {
                        hourGutter(first: first, last: last, showsToday: showsToday)
                        ForEach(columns) { grid($0, first: first, last: last, denseColumn: denseColumn) }
                    }
                    .padding(.trailing, trailingMargin)
                }
                .coordinateSpace(name: "weekGrid")
                .padding(.top, 10)
                .padding(.bottom, 96)
            }
            .scrollDisabled(resizeSession?.activeEdge != nil)
            .refreshable { await Task { await mobile.forceRefresh(showFeedback: true) }.value }
            .onAppear {
                let target = initialScrollHour(first: first, last: last, showsToday: showsToday)
                proxy.scrollTo(target, anchor: .top)
            }
            .onChange(of: mobile.day) { _, newDay in
                resizeSession = nil
                if Calendar.current.isDateInToday(newDay) {
                    let target = initialScrollHour(first: first, last: last, showsToday: true)
                    withAnimation(.snappy) { proxy.scrollTo(target, anchor: .top) }
                }
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { value in
                    let candidate = CGFloat(storedHourHeight) * value.magnification
                    let clamped = min(maxHourHeight, max(minHourHeight, candidate))
                    pinchScale = clamped / max(1, CGFloat(storedHourHeight))
                }
                .onEnded { value in
                    let raw = CGFloat(storedHourHeight) * value.magnification
                    let clamped = min(maxHourHeight, max(minHourHeight, raw))
                    if raw <= minHourHeight || raw >= maxHourHeight {
                        zoomBoundTick += 1
                    }
                    storedHourHeight = Double(clamped)
                    pinchScale = 1
                }
        )
        .sidewaysSwipe { step in
            withAnimation(.snappy) { mobile.step(days: step * spanDays) }
        }
    }

    private func initialScrollHour(first: Int, last: Int, showsToday: Bool) -> Int {
        if showsToday {
            return OpenHour.scrollHour(OpenHour.currentTime, first: first, last: max(first + 1, last - 1))
        }
        return OpenHour.scrollHour(openHour, first: first, last: last)
    }

    private func hourGutter(first: Int, last: Int, showsToday: Bool) -> some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 0) {
                ForEach(first..<last, id: \.self) { hour in
                    Color.clear
                        .frame(width: gutter, height: hourHeight)
                        .overlay(alignment: .topTrailing) {
                            Text(shortHourLabel(hour))
                                .font(.caption2.weight(.medium))
                                .monospacedDigit()
                                .foregroundStyle(Color.muted)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .padding(.trailing, 4)
                                .offset(y: -6)
                        }
                        .id(hour)
                }
            }
            if showsToday {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    let cal = Calendar.current
                    let mins = cal.component(.hour, from: context.date) * 60 + cal.component(.minute, from: context.date)
                    if mins >= first * 60 && mins <= last * 60 {
                        Text(context.date.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute()))
                            .font(.caption2.weight(.bold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .foregroundStyle(Color.canvas)
                            .padding(.horizontal, 2.5)
                            .padding(.vertical, 1)
                            .background(Color.brass, in: .capsule)
                            .padding(.trailing, 2)
                            .offset(y: CGFloat(mins - first * 60) / 60 * hourHeight - 8)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .frame(width: gutter)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            withAnimation(.snappy) { storedHourHeight = 60 }
        }
    }

    private func shortHourLabel(_ hour: Int) -> String {
        let h = hour % 24
        if h == 0 { return "12a" }
        if h < 12 { return "\(h)a" }
        if h == 12 { return "12p" }
        return "\(h - 12)p"
    }

    // MARK: - Sticky Day Header & All-Day / Tasks Strip

    private func header(_ all: [Column]) -> some View {
        let spanning = spans(all)
        let columns = all.map {
            Column(day: $0.day, allDay: $0.allDay.filter { !isSpan($0) }, above: $0.above, blocks: $0.blocks, weekBlocks: $0.weekBlocks)
        }
        let maxSingle = columns.map { $0.allDay.count + $0.above.count }.max() ?? 0
        let collapsedLimit = 2
        let hasOverflow = maxSingle > collapsedLimit
        let monthHint = days.first?.formatted(.dateTime.month(.abbreviated)).uppercased() ?? ""

        return VStack(spacing: 0) {
            // Day-of-week + date numeral headers, aligned pixel-for-pixel with grid columns.
            HStack(spacing: 0) {
                Text(monthHint)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(Color.muted.opacity(0.8))
                    .frame(width: gutter, alignment: .center)
                ForEach(columns) { column in
                    let isToday = Calendar.current.isDateInToday(column.day)
                    let isSelected = Calendar.current.isDate(column.day, inSameDayAs: mobile.day)
                    let isWeekend = Calendar.current.isDateInWeekend(column.day)
                    Button {
                        mobile.select(column.day)
                        mobile.page = .today
                    } label: {
                        VStack(spacing: 3) {
                            Text(column.day.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                                .font(.caption2.weight(.semibold))
                                .tracking(0.4)
                                .foregroundStyle(isToday ? Color.brass : (isWeekend ? Color.muted.opacity(0.85) : Color.muted))
                            Text(column.day.formatted(.dateTime.day()))
                                .font(.callout.weight(isToday ? .bold : .semibold))
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .foregroundStyle(isToday ? Color.canvas : Color.parchment)
                                .frame(width: todayBadgeSize, height: todayBadgeSize)
                                .background {
                                    if isToday {
                                        Circle().fill(Color.brass)
                                    } else if isSelected {
                                        Circle().strokeBorder(Color.hairline, lineWidth: 1)
                                    }
                                }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(column.day.formatted(.dateTime.weekday(.wide).month().day()))\(isToday ? ", Today" : "")")
                    .accessibilityHint("Opens full day view")
                }
            }
            .padding(.trailing, trailingMargin)

            // Multi-day all-day bars (properly pitched at 24pt so bars never overlap).
            if !spanning.isEmpty {
                let rowCount = (DayRows.place(spanning.compactMap { $0.columns(in: days) }).max() ?? 0) + 1
                let rowPitch: CGFloat = 24
                ScrollView {
                    bars(spanning, rowPitch: rowPitch)
                }
                .scrollIndicators(.hidden)
                .frame(height: min(CGFloat(rowCount), 3) * rowPitch + 2)
                .padding(.trailing, trailingMargin)
                .padding(.bottom, 4)
            }

            // Single-day all-day events & due tasks: preview up to 2 per column inline, expand cleanly if more.
            if maxSingle > 0 {
                let visibleCap = allDayOpen ? maxSingle : collapsedLimit
                let trayHeight: CGFloat? = allDayOpen && maxSingle > 4 ? 132 : nil

                Group {
                    if let trayHeight {
                        ScrollView {
                            singleDayColumns(columns, limit: visibleCap)
                        }
                        .frame(height: trayHeight)
                    } else {
                        singleDayColumns(columns, limit: visibleCap)
                    }
                }
                .padding(.trailing, trailingMargin)
                .padding(.bottom, hasOverflow ? 2 : 6)

                if hasOverflow {
                    Button {
                        if reduceMotion { allDayOpen.toggle() } else { withAnimation(.snappy) { allDayOpen.toggle() } }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.down")
                                .rotationEffect(.degrees(allDayOpen ? 180 : 0))
                                .font(.caption2.weight(.semibold))
                            Text(allDayOpen ? "Show less" : "Show all (\(maxSingle) in a day)")
                                .font(.caption2.weight(.medium))
                        }
                        .foregroundStyle(Color.muted)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(allDayOpen ? "Collapse all-day items" : "Expand all-day items")
                }
            }
        }
        .background(Color.surface)
    }

    private func singleDayColumns(_ columns: [Column], limit: Int) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text("All\nday")
                .font(.caption2.weight(.medium))
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .multilineTextAlignment(.trailing)
                .foregroundStyle(Color.muted.opacity(0.8))
                .frame(width: gutter, alignment: .trailing)
                .padding(.trailing, 4)
                .padding(.top, 2)
            ForEach(columns) { column in
                let total = column.allDay.count + column.above.count
                let shownEvents = Array(column.allDay.prefix(limit))
                let remSlots = max(0, limit - shownEvents.count)
                let shownTasks = Array(column.above.prefix(remSlots))
                let hiddenCount = max(0, total - shownEvents.count - shownTasks.count)

                VStack(spacing: 3) {
                    ForEach(shownEvents, id: \.key) { event in
                        allDayEventPill(event, showGlyph: false)
                    }
                    ForEach(shownTasks) { task in
                        allDayTaskPill(task)
                    }
                    if hiddenCount > 0 {
                        Button {
                            withAnimation(.snappy) { allDayOpen = true }
                        } label: {
                            Text("+\(hiddenCount) more")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.brass)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 2)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 2)
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
    }

    private func bars(_ events: [Event], rowPitch: CGFloat) -> some View {
        let days = self.days
        let shown = events.compactMap { event in event.columns(in: days).map { (event: event, span: $0) } }
        let rows = DayRows.place(shown.map(\.span))
        let count = (rows.max() ?? -1) + 1
        return GeometryReader { geo in
            let width = max(1, (geo.size.width - gutter) / CGFloat(days.count))
            ForEach(Array(shown.enumerated()), id: \.element.event.key) { index, item in
                allDayEventPill(item.event, showGlyph: item.span.count > 1)
                    .frame(width: max(1, width * CGFloat(item.span.count) - 4), height: rowPitch - 3)
                    .offset(
                        x: gutter + width * CGFloat(item.span.lowerBound) + 2,
                        y: CGFloat(rows[index]) * rowPitch + 1
                    )
            }
        }
        .frame(height: max(0, CGFloat(count) * rowPitch + 2))
    }

    private func allDayEventPill(_ event: Event, showGlyph: Bool) -> some View {
        let tint = event.blockTint
        let title = event.summary ?? "Untitled"
        return Button { mobile.openEvent(event, regularWidth: isRegular) } label: {
            HStack(spacing: 4) {
                Group {
                    if showGlyph {
                        GlyphTitle(title: title)
                    } else {
                        Text(title)
                    }
                }
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .allowsTightening(true)
                Spacer(minLength: 0)
                if event.copies != nil {
                    ColorTabs(event: event)
                }
                if event.isHiddenPreview == true {
                    Image(systemName: "eye.slash").font(.caption2)
                }
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .background(tint.opacity(0.22), in: .rect(cornerRadius: 5))
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(tint.opacity(0.42), lineWidth: 0.5)
            }
            .foregroundStyle(Color.parchment)
            .opacity(store.lampFocus ? 0.36 : (event.isHiddenPreview == true ? 0.45 : 1))
        }
        .buttonStyle(.plain)
        .inviteStyle(event, radius: 5)
        .contextMenu { eventContextMenu(event) }
    }

    private func allDayTaskPill(_ task: TaskItem) -> some View {
        let tint = task.tint
        return Button { mobile.openTask(task, regularWidth: isRegular) } label: {
            HStack(spacing: 4) {
                Circle()
                    .strokeBorder(tint, lineWidth: 1.5)
                    .background(Circle().fill(task.done ? tint : .clear))
                    .frame(width: 7, height: 7)
                Text(task.title)
                    .font(.caption2.weight(.semibold))
                    .strikethrough(task.done)
                    .lineLimit(1)
                    .allowsTightening(true)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .background(tint.opacity(0.18), in: .rect(cornerRadius: 5))
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(tint.opacity(0.42), lineWidth: 0.5)
            }
            .foregroundStyle(Color.parchment)
            .opacity(task.done ? 0.55 : 1)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(task.checked ? "Reopen" : "Mark complete", systemImage: task.checked ? "arrow.uturn.backward" : "checkmark") {
                Task { await mobile.toggle(task) }
            }
            let excluded = store.isUnplannable(title: task.title)
            Button(excluded ? "Allow in Auto-Planning" : "Exclude from Auto-Planning",
                   systemImage: excluded ? "calendar.badge.plus" : "calendar.badge.minus") {
                store.setUnplannable(title: task.title, !excluded, withUndo: true)
            }
        }
    }

    // MARK: - Day Column Grid & Event / Reminder Cards

    private func grid(_ column: Column, first: Int, last: Int, denseColumn: Bool = false) -> some View {
        let isToday = Calendar.current.isDateInToday(column.day)
        let isWeekend = Calendar.current.isDateInWeekend(column.day)

        return ZStack(alignment: .topLeading) {
            // Subtle surface elevation distinguishes Today (Brass Restraint: reserve brass for badge & now-line).
            if isToday {
                Color.surface.opacity(0.6)
            } else if isWeekend {
                Color.surface.opacity(0.28)
            }

            // Hour & adaptive sub-hour gridlines + long-press to create + VoiceOver slot action.
            VStack(spacing: 0) {
                ForEach(first..<last, id: \.self) { hour in
                    let slot = Calendar.current.date(bySettingHour: hour % 24, minute: 0, second: 0, of: column.day)!
                    let hourLabel = slot.formatted(.dateTime.hour())
                    let dayLabel = column.day.formatted(.dateTime.weekday(.short).day())
                    Color.clear
                        .frame(height: hourHeight)
                        .overlay(alignment: .top) {
                            Color.hairline.frame(height: 0.75)
                        }
                        .overlay(alignment: .center) {
                            if hourHeight >= 44 {
                                Color.hairline.opacity(0.32).frame(height: 0.5)
                            }
                        }
                        .overlay {
                            if hourHeight >= 96 {
                                VStack(spacing: 0) {
                                    Spacer()
                                    Color.hairline.opacity(0.18).frame(height: 0.5)
                                    Spacer()
                                    Spacer()
                                    Color.hairline.opacity(0.18).frame(height: 0.5)
                                    Spacer()
                                }
                                .allowsHitTesting(false)
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if resizeSession != nil { resizeSession = nil }
                        }
                        .onLongPressGesture {
                            guard resizeSession == nil else { return }
                            longPressTick += 1
                            mobile.route = .newEvent(slot)
                        }
                        .accessibilityElement()
                        .accessibilityLabel("\(dayLabel), \(hourLabel) empty slot")
                        .accessibilityAction(named: "New event at \(hourLabel)") {
                            mobile.route = .newEvent(slot)
                        }
                }
            }

            // Positioned timed event & stacked reminder cards.
            GeometryReader { geo in
                let colInset: CGFloat = denseColumn ? 1 : 2
                let usableWidth = max(1, geo.size.width - colInset * 2)
                ForEach(column.weekBlocks) { block in
                    let gap: CGFloat = block.columns > 1 ? 2 : 0
                    let w = max(1, (usableWidth - gap * CGFloat(block.columns - 1)) / CGFloat(block.columns))
                    let isResizingEvent: Bool = {
                        guard case .event(let ev) = block.item, let session = resizeSession else { return false }
                        return session.eventKey == ev.key && Calendar.current.isDate(session.day, inSameDayAs: column.day)
                    }()
                    let shownStart = isResizingEvent ? (resizeSession?.startMinutes ?? block.start) : block.start
                    let shownEnd = isResizingEvent ? (resizeSession?.endMinutes ?? block.end) : block.end
                    let rawH = CGFloat(shownEnd - shownStart) / 60 * hourHeight - 2
                    let h = max(26, rawH)
                    weekTile(block, day: column.day, height: h, tileWidth: w, first: first, last: last, narrow: block.columns > 1, denseColumn: denseColumn, isResizing: isResizingEvent)
                        .frame(width: w, height: h, alignment: .topLeading)
                        .offset(
                            x: colInset + (w + gap) * CGFloat(block.column),
                            y: CGFloat(shownStart - first * 60) / 60 * hourHeight + 1
                        )
                        .zIndex(isResizingEvent ? 25 : 0)
                }
            }

            // Drag landing shadow preview when scheduling a task or dragging an event across columns.
            if let hDay = hoverDay, Calendar.current.isDate(hDay, inSameDayAs: column.day), let mins = hoverMinutes {
                let cal = Calendar.current
                let slotStart = cal.date(bySettingHour: mins / 60 % 24, minute: mins % 60, second: 0, of: column.day) ?? column.day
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
                    .frame(height: max(28, CGFloat(dur) / 60 * hourHeight - 2))
                    .padding(.horizontal, 2)
                    .offset(y: CGFloat(mins - first * 60) / 60 * hourHeight)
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
                    .frame(height: max(28, 30.0 / 60 * hourHeight - 2))
                    .padding(.horizontal, 2)
                    .offset(y: CGFloat(mins - first * 60) / 60 * hourHeight)
                    .animation(reduceMotion ? nil : .snappy(duration: 0.11), value: mins)
                }
            }

            if isToday {
                LampBeamOverlay(day: column.day, firstHour: first, lastHour: last, hourHeight: hourHeight, active: store.lampFocus)
            }

            // Live current-time indicator line with leading dot on Today's column.
            if isToday {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    let cal = Calendar.current
                    let mins = cal.component(.hour, from: context.date) * 60 + cal.component(.minute, from: context.date)
                    if mins >= first * 60 && mins <= last * 60 {
                        let y = CGFloat(mins - first * 60) / 60 * hourHeight
                        ZStack(alignment: .leading) {
                            Rectangle()
                                .fill(Color.brass)
                                .frame(height: 1.5)
                            Circle()
                                .fill(Color.brass)
                                .frame(width: 7, height: 7)
                                .offset(x: -3.5)
                        }
                        .offset(y: y - 3.5)
                        .allowsHitTesting(false)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .leading) {
            Color.hairline.opacity(0.8).frame(width: 0.75)
        }
        .onDrop(
            of: [.utf8PlainText],
            delegate: WeekColumnDropDelegate(
                day: column.day,
                firstHour: first,
                lastHour: last,
                hourHeight: hourHeight,
                store: store,
                hoverDay: $hoverDay,
                hoverMinutes: $hoverMinutes,
                snapHapticTick: $snapHapticTick
            )
        )
    }

    @ViewBuilder
    private func weekTile(_ block: WeekBlock, day: Date, height: CGFloat, tileWidth: CGFloat, first: Int, last: Int, narrow: Bool, denseColumn: Bool = false, isResizing: Bool = false) -> some View {
        switch block.item {
        case .event(let event):
            eventTile(event, day: day, startMinutes: block.start, endMinutes: block.end, height: height, tileWidth: tileWidth, first: first, last: last, narrow: narrow, denseColumn: denseColumn, isResizing: isResizing)
        case .tasks(let tasks):
            reminderGroupTile(tasks, day: day, startMinutes: block.start, height: height, narrow: narrow || denseColumn)
                .clipShape(.rect(cornerRadius: 7))
        }
    }

    private func armResize(_ event: Event, on day: Date, fallbackStart: Int, fallbackEnd: Int) {
        let cal = Calendar.current
        let nextDay = cal.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86400)
        func clock(_ date: Date) -> Int { cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date) }
        let startMins: Int
        let endMins: Int
        if let s = event.startDate, let e = event.endDate {
            startMins = s < day ? 0 : clock(s)
            endMins = max(startMins + EventResizeMath.minDurationMinutes, e >= nextDay ? 24 * 60 : clock(e))
        } else {
            startMins = fallbackStart
            endMins = max(fallbackStart + EventResizeMath.minDurationMinutes, fallbackEnd)
        }
        let target = EventResizeSession.armed(for: event, on: day, startMinutes: startMins, endMinutes: endMins)
        if reduceMotion {
            resizeSession = target
        } else {
            withAnimation(.snappy(duration: 0.2)) { resizeSession = target }
        }
        resizeHapticTick += 1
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

    private func eventTile(_ event: Event, day: Date, startMinutes: Int, endMinutes: Int, height: CGFloat, tileWidth: CGFloat, first: Int, last: Int, narrow: Bool, denseColumn: Bool = false, isResizing: Bool = false) -> some View {
        let tint = event.blockTint
        let isPast = (event.endDate ?? .distantFuture) < .now
        let isCompact = height < 36 || denseColumn
        let showTime = height >= 42 && !narrow && !denseColumn
        let showLocation = height >= 68 && !narrow && !denseColumn && !(event.location ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let meetingURL = event.meetingURL
        let joinURL = (!isPast && !event.isDeclined && !event.isOOO) ? meetingURL : nil
        let showJoinPill = joinURL != nil && !narrow && !denseColumn && height >= 30
        let showJoinText = showJoinPill && height >= 44

        let baseTile = Button {
            resizeSession = nil
            mobile.openEvent(event, regularWidth: isRegular)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                if height >= 54 && !narrow && !denseColumn && tileWidth >= 88 {
                    AccountBadgePill(event: event)
                }
                HStack(alignment: .top, spacing: 3) {
                    Group {
                        if narrow || denseColumn {
                            Text(event.summary ?? "Untitled")
                        } else {
                            GlyphTitle(title: event.summary ?? "Untitled")
                        }
                    }
                    .font(isCompact ? .caption2.weight(.semibold) : .caption.weight(.semibold))
                    .lineLimit(height >= 64 ? 3 : (height >= 42 ? 2 : 1))
                    .allowsTightening(true)
                    .multilineTextAlignment(.leading)

                    if joinURL != nil && !showJoinPill {
                        Spacer(minLength: 2)
                        Image(systemName: "video.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.brass)
                    } else if showJoinPill {
                        Spacer(minLength: showJoinText ? 44 : 26)
                    }
                }

                if showTime, let start = event.startDate {
                    Text(timeRangeLabel(start: start, end: event.endDate, compact: height < 56))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(Color.parchment.opacity(0.76))
                        .lineLimit(1)
                }

                if showLocation, let loc = event.location?.trimmingCharacters(in: .whitespacesAndNewlines) {
                    Text(loc)
                        .font(.caption2)
                        .foregroundStyle(Color.parchment.opacity(0.64))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, narrow || denseColumn ? 3 : 6)
            .padding(.vertical, isCompact ? 3 : 5)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                ZStack {
                    Color.canvas
                    tint.opacity(event.isOOO ? 0.14 : 0.24)
                    if event.isOOO { Hatching() }
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(tint.opacity(0.46), lineWidth: 0.75)
            }
            .foregroundStyle(Color.parchment)
        }
        .buttonStyle(.plain)
        .opacity(isPast ? 0.62 : 1)
        .inviteStyle(event, radius: 7)
        .marks(event)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(event.accessibilitySummary(timeFormatter: { $0.clock }))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Opens event details")
        .clipShape(.rect(cornerRadius: 7))
        .onDrag {
            guard !event.isReadOnly, !isResizing else { return NSItemProvider() }
            store.draggingTask = nil
            store.draggingEvent = event
            return NSItemProvider(object: "event:\(event.account ?? "personal"):\(event.id)" as NSString)
        }
        .contextMenu { eventContextMenu(event, resizeDay: day, startMinutes: startMinutes, endMinutes: endMinutes) }

        let withResizeAction = Group {
            if !event.isReadOnly {
                baseTile.accessibilityAction(named: "Resize") {
                    armResize(event, on: day, fallbackStart: startMinutes, fallbackEnd: endMinutes)
                }
            } else {
                baseTile
            }
        }

        return ZStack(alignment: .topTrailing) {
            if let url = meetingURL {
                withResizeAction.accessibilityAction(named: event.meetingJoinLabel) { openURL(url) }
            } else {
                withResizeAction
            }
            if let url = joinURL, showJoinPill, !isResizing {
                Button { openURL(url) } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "video.fill").font(.caption2.weight(.semibold))
                        if showJoinText {
                            Text("Join").font(.caption2.weight(.semibold))
                        }
                    }
                    .foregroundStyle(Color.canvas)
                    .padding(.horizontal, showJoinText ? 7 : 6)
                    .padding(.vertical, 3)
                    .background(Color.brass, in: Capsule())
                    .padding(3)
                    .frame(minWidth: 44, minHeight: 44, alignment: .topTrailing)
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
                    coordinateSpaceName: "weekGrid",
                    compact: true,
                    onSnapTick: { resizeHapticTick += 1 },
                    onCommit: { edge, newStart, newEnd in
                        commitResize(event: event, day: day, edge: edge, startMinutes: newStart, endMinutes: newEnd)
                    },
                    onDismiss: { resizeSession = nil }
                )
            }
        }
    }

    /// Renders 1 or more timed reminders sharing a slot as full-width stacked rows (never squished side-by-side).
    private func reminderGroupTile(
        _ tasks: [TaskItem],
        day: Date,
        startMinutes: Int,
        height: CGFloat,
        narrow: Bool
    ) -> some View {
        let primaryTint = tasks.first?.tint ?? .reminder
        let allDone = tasks.allSatisfy(\.done)

        return Group {
            if tasks.count == 1, let task = tasks.first {
                Button { mobile.route = Route(task) } label: {
                    HStack(alignment: .center, spacing: 4) {
                        reminderDot(for: task)
                        Text(task.title)
                            .font(.caption2.weight(.semibold))
                            .strikethrough(task.done)
                            .lineLimit(height >= 40 ? 2 : 1)
                            .allowsTightening(true)
                            .multilineTextAlignment(.leading)
                    }
                    .padding(.horizontal, narrow ? 4 : 5)
                    .padding(.vertical, 3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button(task.checked ? "Reopen" : "Mark complete", systemImage: task.checked ? "arrow.uturn.backward" : "checkmark") {
                        Task { await mobile.toggle(task) }
                    }
                    let excluded = store.isUnplannable(title: task.title)
                    Button(excluded ? "Allow in Auto-Planning" : "Exclude from Auto-Planning",
                           systemImage: excluded ? "calendar.badge.plus" : "calendar.badge.minus") {
                        store.setUnplannable(title: task.title, !excluded, withUndo: true)
                    }
                }
            } else {
                let capacity = max(2, Int((height - 8) / 18))
                let maxVisible = tasks.count <= capacity ? tasks.count : max(1, capacity - 1)
                let shown = Array(tasks.prefix(maxVisible))
                let overflow = tasks.count - shown.count

                VStack(alignment: .leading, spacing: 2) {
                    ForEach(shown) { task in
                        Button { mobile.route = Route(task) } label: {
                            HStack(alignment: .center, spacing: 4) {
                                reminderDot(for: task)
                                Text(task.title)
                                    .font(.caption2.weight(.semibold))
                                    .strikethrough(task.done)
                                    .lineLimit(1)
                                    .allowsTightening(true)
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 1)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .opacity(task.done ? 0.55 : 1)
                        .contextMenu {
                            Button(task.checked ? "Reopen" : "Mark complete", systemImage: task.checked ? "arrow.uturn.backward" : "checkmark") {
                                Task { await mobile.toggle(task) }
                            }
                            let excluded = store.isUnplannable(title: task.title)
                            Button(excluded ? "Allow in Auto-Planning" : "Exclude from Auto-Planning",
                                   systemImage: excluded ? "calendar.badge.plus" : "calendar.badge.minus") {
                                store.setUnplannable(title: task.title, !excluded, withUndo: true)
                            }
                        }
                    }
                    if overflow > 0 {
                        Button {
                            expandedSlot = ReminderCluster(
                                id: "\(day.timeIntervalSince1970)-\(startMinutes)",
                                day: day,
                                startMinutes: startMinutes,
                                tasks: tasks
                            )
                        } label: {
                            Text("+\(overflow) more")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color.brass)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, narrow ? 4 : 5)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .background {
            ZStack {
                Color.canvas
                primaryTint.opacity(0.18)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(primaryTint.opacity(0.48), style: StrokeStyle(lineWidth: 0.75, dash: [3, 2]))
        }
        .foregroundStyle(Color.parchment)
        .opacity(allDone ? 0.55 : 1)
    }

    private func reminderDot(for task: TaskItem) -> some View {
        let isCard = { if case .card = task { return true }; return false }()
        return Group {
            if isCard {
                RoundedRectangle(cornerRadius: 2)
                    .strokeBorder(task.tint, lineWidth: 1.5)
                    .background(RoundedRectangle(cornerRadius: 2).fill(task.checked ? task.tint : .clear))
                    .frame(width: 7, height: 7)
            } else {
                Circle()
                    .strokeBorder(task.tint, lineWidth: 1.5)
                    .background(Circle().fill(task.checked ? task.tint : .clear))
                    .frame(width: 7, height: 7)
            }
        }
    }

    private func reminderClusterSheet(_ cluster: ReminderCluster) -> some View {
        NavigationStack {
            List {
                ForEach(cluster.tasks) { task in
                    TaskCell(task: task)
                }
            }
            .canvasBackground()
            .navigationTitle("\(cluster.day.formatted(.dateTime.weekday(.abbreviated).day())) · \(time(cluster.startMinutes))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { expandedSlot = nil }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func timeRangeLabel(start: Date, end: Date?, compact: Bool) -> String {
        if compact || end == nil { return start.clock }
        return "\(start.clock) – \(end!.clock)"
    }

    @ViewBuilder
    private func eventContextMenu(_ event: Event, resizeDay: Date? = nil, startMinutes: Int = 0, endMinutes: Int = 0) -> some View {
        if !event.isReadOnly && event.allDay != true {
            if let resizeDay {
                Button("Resize", systemImage: "arrow.up.and.down") {
                    armResize(event, on: resizeDay, fallbackStart: startMinutes, fallbackEnd: endMinutes)
                }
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
        if let url = event.meetingURL {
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

    private func push(_ event: Event, minutes: Int = 0, days: Int = 0) {
        guard let s = event.startDate, let e = event.endDate else { return }
        let by = DateComponents(day: days, minute: minutes)
        let cal = Calendar.current
        Task { await store.move(event, start: cal.date(byAdding: by, to: s)!, end: cal.date(byAdding: by, to: e)!) }
    }

    // MARK: - Agenda Mode

    /// Every day of the week, one full-width line per item.
    private func agenda(_ columns: [Column]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                    ForEach(columns) { column in
                        Section {
                            rows(column)
                        } header: {
                            dayHeader(column.day)
                        }
                        .id(column.day)
                    }
                }
                .padding(.bottom, 96)
            }
            .refreshable { await Task { await mobile.forceRefresh(showFeedback: true) }.value }
            .onAppear { proxy.scrollTo(mobile.day, anchor: .top) }
            .onChange(of: mobile.day) { _, day in proxy.scrollTo(day, anchor: .top) }
        }
        .contentShape(Rectangle())
        .sidewaysSwipe { step in
            withAnimation(.snappy) { mobile.step(days: step * 7) }
        }
    }

    private func dayHeader(_ day: Date) -> some View {
        let today = Calendar.current.isDateInToday(day)
        return Button {
            mobile.select(day)
            mobile.page = .today
        } label: {
            HStack(spacing: 6) {
                Text(day.formatted(.dateTime.weekday(.wide).month().day())).font(.subheadline.weight(.semibold))
                if today {
                    Text("Today")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.canvas)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.brass, in: .capsule)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Color.muted)
            }
            .foregroundStyle(today ? Color.brass : Color.parchment)
            .padding(.horizontal)
            .frame(minHeight: 44)
            .background(Color.surface)
            .overlay(alignment: .bottom) { Color.hairline.opacity(0.6).frame(height: 0.5) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens this day")
    }

    /// All-day items first, then everything with a time in order.
    @ViewBuilder private func rows(_ column: Column) -> some View {
        let timed = column.blocks.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        if column.allDay.isEmpty && column.above.isEmpty && timed.isEmpty {
            Text("Nothing scheduled").font(.footnote).foregroundStyle(Color.muted)
                .padding(.horizontal).frame(minHeight: 44)
        }
        ForEach(column.allDay, id: \.key) { eventRow($0, time: "All day") }
        ForEach(column.above) { taskRow($0, time: "") }
        ForEach(timed) { block in
            switch block.item {
            case .event(let event): eventRow(event, time: time(block.start))
            case .task(let task): taskRow(task, time: time(block.start))
            }
        }
    }

    private func time(_ minutes: Int) -> String {
        Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: mobile.day)!.clock
    }

    private func eventRow(_ event: Event, time: String) -> some View {
        Button { mobile.route = .event(event) } label: {
            line(time) {
                Group {
                    if event.copies != nil { ColorTabs(event: event) }
                    else { Circle().fill(event.tint).frame(width: 8, height: 8) }
                }
                .frame(width: 24)
                if event.isHiddenPreview == true { Image(systemName: "eye.slash") }
                GlyphTitle(title: event.summary ?? "Untitled").lineLimit(2).multilineTextAlignment(.leading)
            }
        }
        .buttonStyle(.plain)
        .opacity((event.endDate ?? .now) < .now ? 0.55 : 1)
        .inviteStyle(event)
        .opacity(event.isHiddenPreview == true ? 0.45 : 1)
        .contextMenu { eventContextMenu(event) }
    }

    private func taskRow(_ task: TaskItem, time: String) -> some View {
        let isCard = if case .card = task { true } else { false }
        return line(time) {
            Button { Task { await mobile.toggle(task) } } label: {
                Image(systemName: task.checked ? (isCard ? "checkmark.square.fill" : "checkmark.circle.fill")
                                               : (isCard ? "square" : "circle"))
                    .foregroundStyle(task.tint)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(task.checked ? "Reopen \(task.title)" : "Complete \(task.title)")
            Button { mobile.route = Route(task) } label: {
                GlyphTitle(title: task.title).strikethrough(task.done).lineLimit(2).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func line<Content: View>(_ time: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 6) {
            Text(time).font(.caption).monospacedDigit().foregroundStyle(Color.muted)
                .lineLimit(1).minimumScaleFactor(0.6)
                .frame(width: timeWidth, alignment: .trailing)
            content()
            Spacer(minLength: 0)
        }
        .font(.subheadline)
        .foregroundStyle(Color.parchment)
        .padding(.horizontal, 10).padding(.vertical, 2)
        .frame(minHeight: 40)
        .contentShape(Rectangle())
    }

    // MARK: - Data & 3-Day Cluster Layout Helpers

    private var title: String {
        let first = days.first!, last = days.last!
        let same = Calendar.current.isDate(first, equalTo: last, toGranularity: .month)
        return "\(first.formatted(.dateTime.month(.abbreviated).day())) – \(last.formatted(same ? .dateTime.day() : .dateTime.month(.abbreviated).day()))"
    }

    private func column(_ day: Date, _ tasks: [TaskItem]) -> Column {
        let next = Calendar.current.date(byAdding: .day, value: 1, to: day)!
        let events = store.events.filter {
            guard let s = $0.startDate, let e = $0.endDate else { return false }
            return s < next && e > day
        }
        let onGrid = { (task: TaskItem) -> Bool in !task.allDay }
        let timedEvents = events.filter { $0.allDay != true }
        let timedTasks = tasks.filter(onGrid)
        return Column(
            day: day,
            allDay: events.filter { $0.allDay == true },
            above: tasks.filter { !onGrid($0) },
            blocks: effectiveMode == .agenda ? layout(timedEvents, timedTasks, on: day) : [],
            weekBlocks: effectiveMode == .agenda ? [] : weekLayout(timedEvents, timedTasks, on: day)
        )
    }

    /// Clusters timed reminders in the same 30-minute slot into one vertically stacked card
    /// so narrow 3-day columns never split reminders into unreadable side-by-side slivers.
    private func weekLayout(_ events: [Event], _ reminders: [TaskItem], on day: Date) -> [WeekBlock] {
        let cal = Calendar.current
        let next = cal.date(byAdding: .day, value: 1, to: day)!
        func clock(_ date: Date) -> Int {
            cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date)
        }

        var blocks: [WeekBlock] = events.compactMap { e in
            guard let s = e.startDate, let f = e.endDate, s < next, f > day else { return nil }
            let from = s < day ? 0 : clock(s)
            let to = f >= next ? 24 * 60 : clock(f)
            return WeekBlock(id: "ev:\(e.key)", item: .event(e), start: from, end: max(to, from + 20))
        }

        // Group reminders due within the same 30-minute window into one full-width stacked card.
        var grouped: [Int: [(Int, TaskItem)]] = [:]
        for task in reminders {
            guard let due = task.due else { continue }
            let at = min(clock(due), 24 * 60 - 30)
            let bucket = at / 30
            grouped[bucket, default: []].append((at, task))
        }

        for bucket in grouped.keys.sorted() {
            let sorted = grouped[bucket]!.sorted { ($0.0, $0.1.done ? 1 : 0, $0.1.title) < ($1.0, $1.1.done ? 1 : 0, $1.1.title) }
            let start = sorted.first!.0
            let items = sorted.map(\.1)
            let duration: Int = items.count == 1 ? 30 : (items.count == 2 ? 46 : 62)
            let end = min(24 * 60, start + duration)
            blocks.append(
                WeekBlock(
                    id: "rem:\(day.timeIntervalSince1970):\(bucket):\(items.map(\.id).joined(separator: ","))",
                    item: .tasks(items),
                    start: start,
                    end: max(end, start + 28)
                )
            )
        }

        blocks.sort { ($0.start, $0.end) < ($1.start, $1.end) }
        for (i, place) in sideBySide(blocks.map { ($0.start, $0.end) }).enumerated() {
            blocks[i].column = place.column
            blocks[i].columns = place.columns
        }
        return blocks
    }

    /// All-day events over more than one day, shown as one bar across the days they cover.
    private func spans(_ columns: [Column]) -> [Event] {
        var seen = Set<String>()
        return DayRows.order(columns.flatMap(\.allDay).filter { isSpan($0) && seen.insert($0.key).inserted })
    }

    private func isSpan(_ event: Event) -> Bool {
        guard let first = event.startDate, let last = event.lastDay else { return false }
        return last > Calendar.current.startOfDay(for: first)
    }
}

private extension View {
    /// Calendar tabs and the hidden sign, in the corner: a 3-day column has no width for them beside the title.
    func marks(_ event: Event) -> some View {
        overlay(alignment: .bottomTrailing) {
            HStack(spacing: 2) {
                if event.copies != nil { ColorTabs(event: event) }
                if event.isHiddenPreview == true { Image(systemName: "eye.slash").font(.caption2) }
            }
            .padding(3)
            .allowsHitTesting(false)
        }
        .opacity(event.isHiddenPreview == true ? 0.45 : 1)
    }
}

/// Live 15-minute-snapped drop target delegate for dragging tasks or events across WeekView columns.
private struct WeekColumnDropDelegate: DropDelegate {
    let day: Date
    let firstHour: Int
    let lastHour: Int
    let hourHeight: CGFloat
    let store: Store
    @Binding var hoverDay: Date?
    @Binding var hoverMinutes: Int?
    @Binding var snapHapticTick: Int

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
        if let hDay = hoverDay, Calendar.current.isDate(hDay, inSameDayAs: day) {
            hoverDay = nil
            hoverMinutes = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        let mins = snappedMinutes(info.location.y)
        hoverDay = nil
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
                    if abs(targetDate.timeIntervalSince(oldStart)) >= 60 {
                        await targetStore.move(ev, start: targetDate, end: targetEnd)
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
        let sameDay = hoverDay.map { Calendar.current.isDate($0, inSameDayAs: day) } ?? false
        if !sameDay || hoverMinutes != mins {
            hoverDay = day
            hoverMinutes = mins
            snapHapticTick += 1
        }
    }
}
