import SwiftUI

/// The day on an hour grid with what's due, under a week that pulls down into a month.
struct TodayView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.lumettoTheme) private var activeTheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingDatePicker = false

    var body: some View {
        let _ = activeTheme
        let isRegular = horizontalSizeClass == .regular
        NavigationStack {
            Group {
                if isRegular && mobile.showIpadRightRail {
                    DuoSplitContainer(storageKey: "splitRatio.today", primaryRatio: 0.62, minPaneWidth: 260) {
                        dayColumn
                    } secondary: {
                        DeskRightRail()
                    }
                } else {
                    dayColumn
                }
            }
            .background(Color.canvas)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 8) {
                        Button {
                            showingDatePicker = true
                        } label: {
                            HStack(spacing: 4) {
                                Text(mobile.day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                                    .font(.headline)
                                    .foregroundStyle(Color.parchment)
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

                        if !Calendar.current.isDateInToday(mobile.day) {
                            Button("Today") { mobile.select(.now) }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.brass)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.brass.opacity(0.14), in: Capsule())
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                                .buttonStyle(.plain)
                        }
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        let apply = {
                            store.toggleLampFocus()
                            if store.lampFocus && !Calendar.current.isDateInToday(mobile.day) {
                                mobile.select(.now)
                            }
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

                if isRegular {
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

/// One week of days. Pull down for the month, push up to put it away; swipe for the next one.
struct DayStrip: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var monthEvents: [Event] = []
    @State private var shownMonthEvents: [Event] = []
    @State private var cachedEventsByDay: [Date: [Event]] = [:]
    @State private var loadedMonth: Date?
    @GestureState(resetTransaction: Transaction(animation: .snappy)) private var pull = Pull()

    private struct Pull {
        var vertical: Bool?
        var y: CGFloat = 0
    }

    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 48

    private func rebuildCache(start: Date, rows: Int, monthStart: Date) {
        let cal = Calendar.current
        let activeEvents = (loadedMonth == monthStart ? shownMonthEvents : store.events)
            .filter { $0.isHiddenPreview != true }
        let dates = (0..<rows * 7).map { cal.date(byAdding: .day, value: $0, to: start)! }
        cachedEventsByDay = activeEvents.byDay(dates)
    }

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
        let tasks = store.tasksByDay
        let eventsByDay = cachedEventsByDay
        let symbols = cal.veryShortWeekdaySymbols
        let cacheKey = "\(month.start.timeIntervalSince1970)-\(rows)-\(loadedMonth?.timeIntervalSince1970 ?? 0)-\(shownMonthEvents.count)-\(store.events.count)-\(store.refreshCount)"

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
            Button {
                if reduceMotion {
                    expanded.toggle()
                } else {
                    withAnimation(.snappy) { expanded.toggle() }
                }
            } label: {
                Capsule().fill(Color.muted.opacity(0.6)).frame(width: 36, height: 5)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(expanded ? "Show one week" : "Show the month")
        }
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .highPriorityGesture(swipe)
        .onAppear { rebuildCache(start: start, rows: rows, monthStart: month.start) }
        .onChange(of: cacheKey) { _, _ in rebuildCache(start: start, rows: rows, monthStart: month.start) }
        .task(id: "\(month.start.timeIntervalSince1970)-\(store.refreshCount)") {
            await load(from: start, days: rows * 7, month: month.start)
            rebuildCache(start: start, rows: rows, monthStart: month.start)
        }
        .onChange(of: store.hidden) { _, _ in shownMonthEvents = store.shown(monthEvents); rebuildCache(start: start, rows: rows, monthStart: month.start) }
        .onChange(of: store.hiddenAccounts) { _, _ in shownMonthEvents = store.shown(monthEvents); rebuildCache(start: start, rows: rows, monthStart: month.start) }
        .onChange(of: store.hiddenLists) { _, _ in shownMonthEvents = store.shown(monthEvents); rebuildCache(start: start, rows: rows, monthStart: month.start) }
        .onChange(of: store.hiddenEvents) { _, _ in shownMonthEvents = store.shown(monthEvents); rebuildCache(start: start, rows: rows, monthStart: month.start) }
        .onChange(of: store.showHidden) { _, _ in shownMonthEvents = store.shown(monthEvents); rebuildCache(start: start, rows: rows, monthStart: month.start) }
        .onChange(of: store.hideWorkLocations) { _, _ in shownMonthEvents = store.shown(monthEvents); rebuildCache(start: start, rows: rows, monthStart: month.start) }
    }

    private func cell(_ date: Date, events mine: [Event], tasks: [TaskItem]) -> some View {
        let cal = Calendar.current
        let selected = cal.isDate(date, inSameDayAs: mobile.day)
        return Button {
            mobile.select(date)
            if reduceMotion { expanded = false } else { withAnimation(.snappy) { expanded = false } }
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
                    if abs(end) > 60 {
                        if reduceMotion { expanded = end > 0 } else { withAnimation(.snappy) { expanded = end > 0 } }
                    }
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
