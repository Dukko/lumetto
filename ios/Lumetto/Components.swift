import SwiftUI
import UniformTypeIdentifiers
import WebKit

extension TaskItem {
    var dueLabel: String? {
        guard let due else { return nil }
        let cal = Calendar.current
        let day = cal.isDateInToday(due) ? "Today" : cal.isDateInTomorrow(due) ? "Tomorrow"
            : cal.isDateInYesterday(due) ? "Yesterday" : due.formatted(.dateTime.month(.abbreviated).day())
        return allDay ? day : "\(day) \(due.clock)"
    }
}

/// A task with a thumb-sized check box, swipe actions and a tap for details.
struct TaskCell: View {
    let task: TaskItem
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var sparkTick = 0
    @State private var pendingDone = false
    @State private var flashRow = false

    var body: some View {
        let overdue = !task.done && task.due.map { Bucket.of($0) == .overdue } == true
        let isCard = { if case .card = task { return true }; return false }()
        let visuallyChecked = task.checked || pendingDone
        HStack(spacing: 4) {
            Button {
                if !task.checked && !pendingDone {
                    sparkTick += 1
                    pendingDone = true
                    withAnimation(.easeOut(duration: 0.14)) { flashRow = true }
                    Task { @MainActor in
                        if !store.showDone && !reduceMotion {
                            try? await Task.sleep(for: .milliseconds(210))
                        }
                        await mobile.toggle(task)
                        pendingDone = false
                        withAnimation(.easeOut(duration: 0.25)) { flashRow = false }
                    }
                } else if !pendingDone {
                    Task { await mobile.toggle(task) }
                }
            } label: {
                Image(systemName: visuallyChecked ? (isCard ? "checkmark.square.fill" : "checkmark.circle.fill") : (isCard ? "square" : "circle"))
                    .font(.title2)
                    .foregroundStyle(visuallyChecked ? Color.personal : overdue ? Color.danger : task.tint)
                    .scaleEffect(pendingDone && !reduceMotion ? 1.18 : 1.0)
                    .animation(.spring(response: 0.24, dampingFraction: 0.62), value: pendingDone)
                    .overlay { TaskSparkBurst(trigger: sparkTick) }
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(task.checked ? "Reopen \(task.title)" : "Complete \(task.title)")
            Button { mobile.openTask(task, regularWidth: horizontalSizeClass == .regular && mobile.page != .tasks) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    GlyphTitle(title: task.title).strikethrough(task.done || pendingDone).lineLimit(2).multilineTextAlignment(.leading)
                    HStack(spacing: 6) {
                        if let due = task.dueLabel { Text(due).foregroundStyle(overdue ? Color.danger : .secondary).monospacedDigit() }
                        Text(task.context).lineLimit(1)
                        if case .card(let c) = task, let total = c.checkTotal, total > 0 {
                            Label("\(c.checkDone ?? 0)/\(total)", systemImage: "checklist").labelStyle(.titleAndIcon)
                        }
                        if case .reminder(let r) = task, let rec = r.recurrence {
                            HStack(spacing: 3) { Image(systemName: "repeat"); Text(rec.shortLabel) }.lineLimit(1)
                        }
                        if case .reminder(let r) = task, r.flagged == true { Image(systemName: "flag.fill").foregroundStyle(Color.brass) }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .tint(.parchment)
        }
        .listRowBackground(Color.surface.overlay(Color.brass.opacity(flashRow ? 0.14 : 0)))
        // The check box already pads the row, so the list's own insets can be small.
        .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 16))
        .onDrag {
            store.draggingEvent = nil
            store.draggingTask = task
            return NSItemProvider(object: task.id as NSString)
        }
        .swipeActions(edge: .leading) {
            Button(task.checked ? "Reopen" : "Done", systemImage: "checkmark") { Task { await mobile.toggle(task) } }
                .tint(.personal)
            if !task.done {
                Button("Find time", systemImage: "calendar.badge.clock") { mobile.route = .findTime(task) }
                    .tint(.brass)
                Button("Auto-schedule", systemImage: "wand.and.stars") { mobile.route = .plan(.task(task)) }
                    .tint(.reminder)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if store.canReschedule(task) {
                Button("Tomorrow", systemImage: "sunrise") { move(1) }.tint(.brass)
                Button("Today", systemImage: "sun.max") { move(0) }.tint(.reminder)
                Button("Next week", systemImage: "calendar") { move(7) }.tint(.muted)
            }
        }
    }

    private func move(_ days: Int) {
        Task { await store.push(task, daysFromToday: days) }
    }
}

/// Anything wrong with loading, in the words the server used.
struct Notices: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile

    var body: some View {
        let messages = [store.error, store.data.errors?["calendar"].map { "Calendar: \($0)" },
                        store.data.reminders?.error, store.data.trello?.error,
                        store.data.calendar?.sources?.values.contains("disconnected") == true
                            ? "Showing read-only events. Sign in with Google to edit them." : nil].compactMap { $0 }
        if !store.pending.isEmpty {
            Section { OutboxStatus().font(.footnote) }
                .listRowBackground(Color.brass.opacity(0.12))
        }
        if !messages.isEmpty {
            Section {
                ForEach(messages, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.footnote) }
                Button("Open Settings") { mobile.route = .settings }
                    .font(.footnote.weight(.semibold))
            }
            .foregroundStyle(Color.brass)
            .listRowBackground(Color.brass.opacity(0.12))
        }
    }
}

struct AddButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus").font(.title2.weight(.semibold)).frame(width: 44, height: 44)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.circle)
        .padding(20)
        .accessibilityLabel("Quick capture")
    }
}

/// Toolbar Quick Capture control replacing overlapping floating FAB buttons across Today, Week, and Tasks.
struct CaptureToolbarButton: View {
    var kind: CaptureKind = .quick
    var day: Date? = nil
    var showLabel: Bool = false
    @EnvironmentObject var mobile: Mobile

    var body: some View {
        Button {
            mobile.route = .capture(kind, day: day ?? mobile.day)
        } label: {
            if showLabel {
                Label("New", systemImage: "plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.canvas)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.brass, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            } else {
                Image(systemName: "plus")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.brass)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("New item")
        .accessibilityHint("Opens quick capture. Touch and hold for more types.")
        .contextMenu {
            Button("Quick Capture", systemImage: "sparkles") {
                mobile.route = .capture(.quick, day: day ?? mobile.day)
            }
            Button("New Event", systemImage: "calendar.badge.plus") {
                mobile.route = .capture(.event, day: day ?? mobile.day)
            }
            Button("New Reminder", systemImage: "checklist") {
                mobile.route = .capture(.reminder, day: nil)
            }
            Button("New Trello Card", systemImage: "rectangle.stack.badge.plus") {
                mobile.route = .capture(.card, day: nil)
            }
            Button("Out of Office", systemImage: "airplane") {
                mobile.route = .capture(.ooo, day: day ?? mobile.day)
            }
        }
    }
}

/// Explicit text badge fulfilling the Account Hue Rule on timeline tiles and inspectors.
struct AccountBadgePill: View {
    let event: Event
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let ink = event.badgeTextTint(dark: scheme == .dark)
        Text(event.accountBadgeLabel)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(ink)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(event.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(event.tint.opacity(0.45), lineWidth: 0.75))
    }
}

private struct ToastOverlay: ViewModifier {
    /// How far above the bottom edge, to clear what sits there.
    let lift: CGFloat
    @EnvironmentObject var store: Store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let toast = store.toast {
                HStack(spacing: 12) {
                    if toast.isError { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.danger) }
                    Text(toast.message).font(.subheadline).lineLimit(2)
                    if let undo = toast.undo {
                        Button("Undo") {
                            store.toast = nil
                            Task { await undo() }
                        }
                        .bold()
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                        .padding(.vertical, -12)
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 12)
                .glassEffect(.regular.interactive(), in: .capsule)
                .padding(.horizontal)
                .padding(.bottom, lift)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : .snappy, value: store.toast?.id)
    }
}

extension View {
    /// Within thumb's reach. The root view lifts it over the tab bar and what sits above it.
    func toastOverlay(lift: CGFloat = 8) -> some View { modifier(ToastOverlay(lift: lift)) }

    /// The warm dark canvas behind a list.
    func canvasBackground() -> some View { scrollContentBackground(.hidden).background(Color.canvas) }
}

/// Cloudflare Access sign-in. The session cookie stays in the app's WebKit data store.
struct SignInView: UIViewRepresentable {
    let onSignedIn: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onSignedIn: onSignedIn) }

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView()
        web.navigationDelegate = context.coordinator
        web.load(URLRequest(url: serverURL))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onSignedIn: () -> Void
        init(onSignedIn: @escaping () -> Void) { self.onSignedIn = onSignedIn }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if webView.url?.host() == serverURL.host() { onSignedIn() }
        }
    }
}

/// Settings and the less frequent tools, on every main tab.
struct MoreMenu: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @ObservedObject private var entitlements = EntitlementStore.shared

    var body: some View {
        Menu("More", systemImage: "ellipsis") {
            Button("Refresh now", systemImage: "arrow.clockwise") {
                Task { await mobile.forceRefresh(showFeedback: true) }
            }
            .disabled(store.isRefreshing)
            Divider()
            Button("Got time?", systemImage: "hourglass") {
                mobile.route = .gotTime
            }
            Button(entitlements.has(.smartScheduling) ? "Organize my day" : "Organize my day (Pro)", systemImage: "wand.and.stars") {
                mobile.route = .plan(.day(window: nil))
            }
            Button(entitlements.has(.aiAssistant) ? "Assistant" : "Assistant (Pro)", systemImage: "bubble.left.and.text.bubble.right") {
                mobile.route = .agent
            }
            Button(entitlements.has(.busyMirroring) ? "Busy mirroring" : "Busy mirroring (Pro)", systemImage: "eye.slash") {
                mobile.route = .mirror
            }
            if !entitlements.isPro {
                Divider()
                Button("Upgrade to Lumetto Pro", systemImage: "sun.horizon.fill") {
                    entitlements.paywallFeature = .smartScheduling
                }
            }
            Divider()
            Button("Settings", systemImage: "gearshape") { mobile.route = .settings }
        }
    }
}

/// Keeps a swipe from throwing away what was typed, and asks before Close does.
private struct EditGuard: ViewModifier {
    let dirty: Bool
    @Binding var asking: Bool
    let discard: () -> Void

    func body(content: Content) -> some View {
        content
            .interactiveDismissDisabled(dirty)
            .confirmationDialog("Discard your changes?", isPresented: $asking, titleVisibility: .visible) {
                Button("Discard changes", role: .destructive, action: discard)
                Button("Keep editing", role: .cancel) {}
            }
    }
}

extension View {
    func guardsEdits(_ dirty: Bool, asking: Binding<Bool>, discard: @escaping () -> Void) -> some View {
        modifier(EditGuard(dirty: dirty, asking: asking, discard: discard))
    }
}

/// Adaptive two-pane layout backed by SwiftUI ArrangementView on foldable iPhones (iOS 27.1+)
/// and a persistent, draggable split column on iPad (and iOS 26 regular-width layouts).
struct DuoSplitContainer<Primary: View, Secondary: View>: View {
    let storageKey: String
    let primaryRatio: CGFloat
    let minPaneWidth: CGFloat
    @ViewBuilder let primary: () -> Primary
    @ViewBuilder let secondary: () -> Secondary

    @AppStorage private var storedRatio: Double
    @State private var isDragging = false
    @State private var dragStartRatio: CGFloat?
    @State private var hitBound = false
    @State private var snapTick = 0

    init(
        storageKey: String,
        primaryRatio: CGFloat = 0.60,
        minPaneWidth: CGFloat = 240,
        @ViewBuilder primary: @escaping () -> Primary,
        @ViewBuilder secondary: @escaping () -> Secondary
    ) {
        self.storageKey = storageKey
        self.primaryRatio = primaryRatio
        self.minPaneWidth = minPaneWidth
        self.primary = primary
        self.secondary = secondary
        _storedRatio = AppStorage(wrappedValue: Double(primaryRatio), storageKey)
    }

    var body: some View {
        #if os(iOS)
        if #available(iOS 27.1, *), UIDevice.current.userInterfaceIdiom == .phone {
            ArrangementView {
                primary()
            } secondary: {
                secondary()
            }
            .arrangementViewStyle(.split)
            .splitArrangementLayoutRatio(
                minHorizontal: max(0.45, primaryRatio - 0.08),
                idealHorizontal: primaryRatio,
                maxHorizontal: min(0.74, primaryRatio + 0.08),
                minVertical: 0.52,
                idealVertical: 0.58,
                maxVertical: 0.68
            )
        } else {
            draggableSplit
        }
        #else
        draggableSplit
        #endif
    }

    private var draggableSplit: some View {
        GeometryReader { geo in
            let totalWidth = max(1, geo.size.width)
            let minRatio = min(0.48, max(0.25, minPaneWidth / totalWidth))
            let maxRatio = max(0.52, min(0.78, 1 - minPaneWidth / totalWidth))
            let ratio = min(maxRatio, max(minRatio, CGFloat(storedRatio)))
            let leftWidth = (totalWidth * ratio).rounded()
            let rightWidth = max(0, totalWidth - leftWidth)

            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    primary()
                        .frame(width: leftWidth)
                        .clipped()
                    secondary()
                        .frame(width: rightWidth)
                        .clipped()
                }

                splitHandle(
                    ratio: ratio,
                    totalWidth: totalWidth,
                    minRatio: minRatio,
                    maxRatio: maxRatio
                )
                .offset(x: leftWidth - 22)
            }
            .coordinateSpace(name: "duoSplit")
        }
        .sensoryFeedback(.selection, trigger: snapTick)
    }

    private func splitHandle(
        ratio: CGFloat,
        totalWidth: CGFloat,
        minRatio: CGFloat,
        maxRatio: CGFloat
    ) -> some View {
        ZStack {
            Rectangle()
                .fill(isDragging ? Color.brass.opacity(0.75) : Color.hairline)
                .frame(width: isDragging ? 2 : 1)
                .frame(maxHeight: .infinity)

            Capsule()
                .fill(Color.surface.opacity(0.92))
                .frame(width: 10, height: isDragging ? 54 : 46)
                .overlay {
                    Capsule()
                        .strokeBorder(isDragging ? Color.brass.opacity(0.45) : Color.hairline, lineWidth: 0.75)
                }

            Capsule()
                .fill(isDragging ? Color.brass : Color.muted.opacity(0.65))
                .frame(width: isDragging ? 5 : 4, height: isDragging ? 44 : 36)
        }
        .frame(width: 44)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .hoverEffect(.highlight)
        .highPriorityGesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .named("duoSplit"))
                .onChanged { value in
                    if dragStartRatio == nil {
                        dragStartRatio = ratio
                        isDragging = true
                        hitBound = false
                    }
                    guard let start = dragStartRatio else { return }
                    let proposed = start + value.translation.width / totalWidth
                    let clamped = min(maxRatio, max(minRatio, proposed))
                    let atBound = proposed <= minRatio || proposed >= maxRatio
                    if atBound && !hitBound {
                        hitBound = true
                        snapTick += 1
                    } else if !atBound {
                        hitBound = false
                    }
                    storedRatio = Double(clamped)
                }
                .onEnded { _ in
                    dragStartRatio = nil
                    isDragging = false
                    hitBound = false
                    snapTick += 1
                }
        )
        .onTapGesture(count: 2) {
            withAnimation(.snappy) {
                storedRatio = Double(primaryRatio)
            }
            snapTick += 1
        }
        .accessibilityElement()
        .accessibilityLabel("Resize columns")
        .accessibilityValue("\(Int((ratio * 100).rounded())) percent")
        .accessibilityHint("Drag left or right to resize, or double tap to reset.")
        .accessibilityAdjustableAction { direction in
            let step: CGFloat = 0.05
            switch direction {
            case .increment:
                storedRatio = Double(min(maxRatio, ratio + step))
            case .decrement:
                storedRatio = Double(max(minRatio, ratio - step))
            @unknown default:
                break
            }
            snapTick += 1
        }
    }
}

/// Active resize state for an event equipped with draggable top & bottom lips.
struct EventResizeSession: Equatable {
    var eventKey: String
    var day: Date
    var startMinutes: Int
    var endMinutes: Int
    var anchorStart: Int
    var anchorEnd: Int
    var activeEdge: EventResizeEdge? = nil

    static func armed(for event: Event, on day: Date, startMinutes: Int, endMinutes: Int) -> EventResizeSession {
        EventResizeSession(
            eventKey: event.key,
            day: Calendar.current.startOfDay(for: day),
            startMinutes: startMinutes,
            endMinutes: endMinutes,
            anchorStart: startMinutes,
            anchorEnd: endMinutes,
            activeEdge: nil
        )
    }
}

/// Tactile Brass-accented top & bottom resize lips with non-overlapping 44×44 pt touch targets
/// and a live tabular-nums time/duration pill.
struct EventResizeOverlay: View {
    @Binding var session: EventResizeSession?
    let event: Event
    let day: Date
    let firstHour: Int
    let lastHour: Int
    let hourHeight: CGFloat
    let tileWidth: CGFloat
    let coordinateSpaceName: String
    let compact: Bool
    let onSnapTick: () -> Void
    let onCommit: (EventResizeEdge, Int, Int) -> Void
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let active = session, active.eventKey == event.key {
            let showBelow = active.startMinutes <= firstHour * 60 + 30
            let lipWidth = max(20, min(36, tileWidth * 0.52))
            let hitWidth = max(44, tileWidth * 0.65)
            let isDragging = active.activeEdge != nil
            let isTopActive = active.activeEdge == .top
            let isBottomActive = active.activeEdge == .bottom
            let durationMins = max(EventResizeMath.minDurationMinutes, active.endMinutes - active.startMinutes)

            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(Color.brass, lineWidth: 2)
                .shadow(color: Color.black.opacity(0.18), radius: 8, x: 0, y: 4)
                .allowsHitTesting(false)
                .overlay(alignment: .top) {
                    lipHandle(edge: .top, lipWidth: lipWidth, hitWidth: hitWidth, isActive: isTopActive)
                        .offset(y: -3.5)
                }
                .overlay(alignment: .bottom) {
                    lipHandle(edge: .bottom, lipWidth: lipWidth, hitWidth: hitWidth, isActive: isBottomActive)
                        .offset(y: 3.5)
                }
                .overlay(alignment: showBelow ? .bottom : .top) {
                    floatingPill(
                        startMinutes: active.startMinutes,
                        endMinutes: active.endMinutes,
                        durationMinutes: durationMins,
                        isDragging: isDragging
                    )
                    .offset(y: showBelow ? 28 : -28)
                }
                .accessibilityElement(children: .contain)
                .accessibilityAction(named: "Done resizing") { onDismiss() }
                .accessibilityAdjustableAction { direction in
                    guard var current = session, current.eventKey == event.key else { return }
                    let step = direction == .increment ? EventResizeMath.snapMinutes : -EventResizeMath.snapMinutes
                    let lower = min(lastHour * 60, current.startMinutes + EventResizeMath.minDurationMinutes)
                    let nextEnd = max(lower, min(lastHour * 60, current.endMinutes + step))
                    guard nextEnd != current.endMinutes else { return }
                    current.endMinutes = nextEnd
                    current.anchorEnd = nextEnd
                    session = current
                    onSnapTick()
                    onCommit(.bottom, current.startMinutes, nextEnd)
                }
        }
    }

    private func lipHandle(edge: EventResizeEdge, lipWidth: CGFloat, hitWidth: CGFloat, isActive: Bool) -> some View {
        let visualOffsetY: CGFloat = 0
        let hitBiasY: CGFloat = edge == .top ? -10 : 10
        let activeLipWidth = isActive ? min(44, lipWidth + 6) : lipWidth
        return ZStack {
            Color.clear
                .frame(width: hitWidth, height: 44)
                .offset(y: hitBiasY)
                .contentShape(Rectangle())
            Capsule()
                .fill(isActive ? Color.brass : Color.surface)
                .frame(width: activeLipWidth, height: isActive ? 9 : 7)
                .overlay(Capsule().strokeBorder(Color.brass, lineWidth: 1.75))
                .overlay {
                    Capsule()
                        .fill(isActive ? Color.canvas : Color.brass)
                        .frame(width: min(14, activeLipWidth - 8), height: 2)
                }
                .shadow(color: Color.black.opacity(0.22), radius: 3, x: 0, y: 1)
                .offset(y: visualOffsetY)
                .animation(reduceMotion ? nil : .snappy(duration: 0.14), value: isActive)
        }
        .frame(width: hitWidth, height: 7)
        .highPriorityGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(coordinateSpaceName))
                .onChanged { value in
                    guard var current = session, current.eventKey == event.key else { return }
                    if current.activeEdge == nil {
                        current.activeEdge = edge
                        current.anchorStart = current.startMinutes
                        current.anchorEnd = current.endMinutes
                        session = current
                    }
                    let range = EventResizeMath.resizedRange(
                        edge: edge,
                        originalStartMinutes: current.anchorStart,
                        originalEndMinutes: current.anchorEnd,
                        deltaY: Double(value.translation.height),
                        hourHeight: Double(hourHeight),
                        minMinute: firstHour * 60,
                        maxMinute: lastHour * 60
                    )
                    if range.start != current.startMinutes || range.end != current.endMinutes {
                        current.startMinutes = range.start
                        current.endMinutes = range.end
                        session = current
                        onSnapTick()
                    }
                }
                .onEnded { _ in
                    guard var current = session, current.eventKey == event.key else { return }
                    let finalStart = current.startMinutes
                    let finalEnd = current.endMinutes
                    let changed = finalStart != current.anchorStart || finalEnd != current.anchorEnd
                    current.activeEdge = nil
                    current.anchorStart = finalStart
                    current.anchorEnd = finalEnd
                    session = current
                    if changed {
                        onCommit(edge, finalStart, finalEnd)
                    }
                }
        )
        .accessibilityLabel(edge == .top ? "Resize start time" : "Resize end time")
        .accessibilityAddTraits(.isButton)
    }

    private func clockLabel(_ minutes: Int) -> String {
        let dayStart = Calendar.current.startOfDay(for: day)
        let date = Calendar.current.date(byAdding: .minute, value: minutes, to: dayStart) ?? day
        return date.clock
    }

    private func pillText(startMinutes: Int, endMinutes: Int, durationMinutes: Int) -> String {
        let startText = clockLabel(startMinutes)
        let endText = clockLabel(endMinutes)
        let duration = EventResizeMath.durationLabel(minutes: durationMinutes)
        if compact {
            let trimmedStart = startText.replacingOccurrences(of: " AM", with: "").replacingOccurrences(of: " PM", with: "")
            let sameHalf = (startMinutes < 12 * 60) == (endMinutes < 12 * 60)
            return "\(sameHalf ? trimmedStart : startText)–\(endText) · \(duration)"
        }
        return "\(startText) – \(endText) · \(duration)"
    }

    @ViewBuilder
    private func floatingPill(startMinutes: Int, endMinutes: Int, durationMinutes: Int, isDragging: Bool) -> some View {
        let label = pillText(startMinutes: startMinutes, endMinutes: endMinutes, durationMinutes: durationMinutes)
        if isDragging {
            Text(label)
                .font(.caption2.weight(.bold))
                .monospacedDigit()
                .fixedSize()
                .foregroundStyle(Color.canvas)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.brass, in: Capsule())
                .shadow(color: Color.black.opacity(0.24), radius: 5, x: 0, y: 2)
                .allowsHitTesting(false)
        } else {
            HStack(spacing: 6) {
                if !compact {
                    Text(label)
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.parchment)
                } else {
                    Text(EventResizeMath.durationLabel(minutes: durationMinutes))
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.parchment)
                }
                Button {
                    onDismiss()
                } label: {
                    Text("Done")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.canvas)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.brass, in: Capsule())
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                        .padding(.vertical, -10)
                }
                .buttonStyle(.plain)
            }
            .fixedSize()
            .padding(.leading, 9)
            .padding(.trailing, 4)
            .padding(.vertical, 3)
            .background(Color.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.brass, lineWidth: 1.25))
            .shadow(color: Color.black.opacity(0.2), radius: 5, x: 0, y: 2)
        }
    }
}

/// Shared Duration quick-adjust menu for timed writable events in context menus.
struct EventDurationMenu: View {
    let event: Event
    @EnvironmentObject var store: Store

    var body: some View {
        if let start = event.startDate, let end = event.endDate {
            let durationMins = max(15, Int((end.timeIntervalSince(start) / 60).rounded()))
            Menu("Duration", systemImage: "timer") {
                Button("+15 min") { adjust(start: start, end: end, deltaMinutes: 15) }
                Button("+30 min") { adjust(start: start, end: end, deltaMinutes: 30) }
                Button("+1 hour") { adjust(start: start, end: end, deltaMinutes: 60) }
                if durationMins >= 30 {
                    Divider()
                    Button("−15 min") { adjust(start: start, end: end, deltaMinutes: -15) }
                }
            }
        }
    }

    private func adjust(start: Date, end: Date, deltaMinutes: Int) {
        let nextEnd = max(start.addingTimeInterval(TimeInterval(EventResizeMath.minDurationMinutes * 60)),
                          end.addingTimeInterval(TimeInterval(deltaMinutes * 60)))
        guard nextEnd != end else { return }
        Task { await store.move(event, start: start, end: nextEnd, verb: "Resized") }
    }
}

// MARK: - Shared Task Controls & iPad Evening Study Desk Rails

/// Dismissible strip showing active filters in TasksView and the iPad Tasks rail so filtered queues never hide state.
struct ActiveTaskFilterChips: View {
    @EnvironmentObject var store: Store

    private var scopeLabel: String? {
        guard store.scope != "all" else { return nil }
        if store.scope.hasPrefix("rem:") {
            let id = String(store.scope.dropFirst(4))
            return store.lists.first(where: { $0.id == id })?.title ?? "Reminders list"
        }
        if store.scope.hasPrefix("board:") {
            let id = String(store.scope.dropFirst(6))
            return store.boards.first(where: { $0.id == id })?.name ?? "Trello board"
        }
        if store.scope.hasPrefix("list:") {
            let id = String(store.scope.dropFirst(5))
            for board in store.boards {
                if let list = board.lists?.first(where: { $0.id == id }) {
                    return "\(board.name) · \(list.name)"
                }
            }
            return "Trello list"
        }
        return nil
    }

    var hasActiveFilters: Bool {
        scopeLabel != nil || store.undatedOnly || store.showDone
    }

    private var activeCount: Int {
        (scopeLabel != nil ? 1 : 0) + (store.undatedOnly ? 1 : 0) + (store.showDone ? 1 : 0)
    }

    var body: some View {
        if hasActiveFilters {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if let label = scopeLabel {
                        chip(label) { store.scope = "all" }
                    }
                    if store.undatedOnly {
                        chip("Undated only") { store.undatedOnly = false }
                    }
                    if store.showDone {
                        chip("Show done") { store.showDone = false }
                    }
                    if activeCount >= 2 {
                        Button("Clear") {
                            store.scope = "all"
                            store.undatedOnly = false
                            store.showDone = false
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.muted)
                        .frame(minHeight: 44)
                        .padding(.horizontal, 6)
                        .contentShape(Rectangle())
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
            .frame(minHeight: 44)
        }
    }

    private func chip(_ label: String, dismiss: @escaping () -> Void) -> some View {
        Button(action: dismiss) {
            HStack(spacing: 5) {
                Text(label)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
            }
            .foregroundStyle(Color.brass)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.brass.opacity(0.14), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.brass.opacity(0.45), lineWidth: 0.75))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Remove filter \(label)")
    }
}

/// Inline single-line task creator for TasksView and the iPad Tasks rail.
struct InlineQuickAddRow: View {
    @EnvironmentObject var store: Store
    @State private var text = ""
    @State private var dueToday = false
    @State private var saving = false
    @FocusState private var focused: Bool

    private var createsCard: Bool {
        store.railSource == .trello || store.scope.hasPrefix("board:") || store.scope.hasPrefix("list:")
    }

    private var canSubmit: Bool {
        !saving && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: createsCard ? "rectangle.stack.badge.plus" : "plus.circle.fill")
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.brass)
                .frame(width: 22)

            TextField(
                createsCard ? "Add Trello card…" : "Add reminder…",
                text: $text
            )
            .textFieldStyle(.plain)
            .font(.subheadline)
            .foregroundStyle(Color.parchment)
            .submitLabel(.done)
            .focused($focused)
            .onSubmit(submit)

            Button {
                dueToday.toggle()
            } label: {
                Text(dueToday ? "Today" : "No date")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(dueToday ? Color.canvas : Color.muted)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(dueToday ? Color.brass : Color.canvas, in: Capsule())
                    .overlay(Capsule().strokeBorder(dueToday ? Color.brass : Color.hairline, lineWidth: 0.75))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(dueToday ? "Due today. Tap to remove due date." : "No due date. Tap to set due today.")

            if canSubmit {
                Button(action: submit) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color.brass)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add task")
            }
        }
        .padding(.horizontal, 12)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(focused ? Color.brass.opacity(0.6) : Color.hairline, lineWidth: 0.75))
        .disabled(saving)
    }

    private func submit() {
        let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !saving else { return }
        saving = true
        let due: Date? = dueToday ? Calendar.current.startOfDay(for: .now) : nil
        Task {
            defer { saving = false }
            if createsCard {
                let listID: String? = {
                    if store.scope.hasPrefix("list:") { return String(store.scope.dropFirst(5)) }
                    if store.scope.hasPrefix("board:") {
                        let boardID = String(store.scope.dropFirst(6))
                        return store.boards.first(where: { $0.id == boardID })?.lists?.first?.id
                    }
                    return store.defaultTrelloListID
                }()
                guard let listID else {
                    store.show("Pick a Trello list first.", isError: true)
                    return
                }
                var body: [String: Any] = ["name": title, "listId": listID]
                if let due { body["due"] = due.ISO8601Format() }
                if await store.write("POST", "/trello/cards", body, success: "Added “\(title)”") {
                    text = ""
                }
            } else {
                let listID: String? = store.scope.hasPrefix("rem:")
                    ? String(store.scope.dropFirst(4))
                    : NewItemDefaults.reminderList
                if store.usingEventKit {
                    if await store.createReminder(title: title, listId: listID, due: due, allDay: due != nil) {
                        text = ""
                    }
                } else {
                    var body: [String: Any] = ["title": title]
                    if let listID, !listID.isEmpty { body["listId"] = listID }
                    if let due { body["due"] = due.ISO8601Format() }
                    if await store.write("POST", "/reminders", body, success: "Added “\(title)”") {
                        text = ""
                    }
                }
            }
        }
    }
}

/// Collapsible iPad left sidebar with interactive mini-month, source filters, and sync status.
struct DeskLeftSidebar: View {
    let visibleRange: ClosedRange<Date>
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @Environment(\.lumettoTheme) private var activeTheme
    @State private var displayMonth = Date.now

    var body: some View {
        let _ = activeTheme
        let cal = Calendar.current
        let month = cal.dateInterval(of: .month, for: displayMonth)!
        let lead = (cal.component(.weekday, from: month.start) - cal.firstWeekday + 7) % 7
        let start = cal.date(byAdding: .day, value: -lead, to: month.start)!
        let length = cal.range(of: .day, in: .month, for: displayMonth)!.count
        let rows = (lead + length + 6) / 7
        let symbols = cal.veryShortWeekdaySymbols

        VStack(alignment: .leading, spacing: 16) {
            // Mini-Month
            VStack(spacing: 8) {
                HStack {
                    Text(displayMonth.formatted(.dateTime.month(.wide).year()))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.parchment)
                    Spacer()
                    Button {
                        displayMonth = cal.date(byAdding: .month, value: -1, to: displayMonth) ?? displayMonth
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.muted)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Previous month")

                    Button {
                        displayMonth = cal.date(byAdding: .month, value: 1, to: displayMonth) ?? displayMonth
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.muted)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Next month")
                }

                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { i in
                        Text(symbols[(cal.firstWeekday - 1 + i) % 7])
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.muted)
                            .frame(maxWidth: .infinity)
                    }
                }

                VStack(spacing: 2) {
                    ForEach(0..<rows, id: \.self) { week in
                        HStack(spacing: 0) {
                            ForEach(0..<7, id: \.self) { col in
                                let date = cal.date(byAdding: .day, value: week * 7 + col, to: start)!
                                let dayStart = cal.startOfDay(for: date)
                                let inMonth = month.contains(date) && date < month.end
                                let isToday = cal.isDateInToday(dayStart)
                                let inRange = visibleRange.contains(dayStart)
                                Button {
                                    mobile.select(dayStart)
                                    displayMonth = dayStart
                                } label: {
                                    Text(dayStart.formatted(.dateTime.day()))
                                        .font(.caption2.weight(isToday || inRange ? .semibold : .regular))
                                        .monospacedDigit()
                                        .foregroundStyle(
                                            isToday ? Color.canvas
                                                : inMonth ? Color.parchment : Color.muted.opacity(0.45)
                                        )
                                        .frame(maxWidth: .infinity, minHeight: 28)
                                        .background {
                                            if isToday {
                                                Circle().fill(Color.brass)
                                            } else if inRange {
                                                RoundedRectangle(cornerRadius: 6).fill(Color.surface)
                                            }
                                        }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            Divider().overlay(Color.hairline)

            // Sources
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Text("SOURCES")
                        .font(.caption2.weight(.semibold))
                        .tracking(0.8)
                        .foregroundStyle(Color.muted)
                        .padding(.horizontal, 4)

                    if store.isLocalMode {
                        ForEach(store.accountGroups) { group in
                            let visible = !store.hiddenAccounts.contains(group.slug)
                            let tint = group.calendars.first.map { store.color(account: $0.account, calendar: $0.id) } ?? .personal
                            sourceButton(
                                title: group.title,
                                count: "\(group.calendars.count) cal\(group.calendars.count == 1 ? "" : "s")",
                                tint: tint,
                                active: visible
                            ) {
                                if visible { store.hiddenAccounts.insert(group.slug) } else { store.hiddenAccounts.remove(group.slug) }
                            }
                        }
                    } else {
                        sourceButton(
                            title: "Work",
                            count: "\(store.calendars.filter { $0.account == "work" }.count) cals",
                            tint: .work,
                            active: !store.hidden.contains(.work)
                        ) { mobile.show(.work, store.hidden.contains(.work)) }

                        sourceButton(
                            title: "Personal",
                            count: "\(store.calendars.filter { $0.account == "personal" }.count) cals",
                            tint: .personal,
                            active: !store.hidden.contains(.personal)
                        ) { mobile.show(.personal, store.hidden.contains(.personal)) }

                        if store.useICloud {
                            sourceButton(
                                title: "iCloud",
                                count: "\(store.iCloudCalendars.count) cals",
                                tint: .reminder,
                                active: true
                            ) {}
                        }
                    }

                    Divider().overlay(Color.hairline).padding(.vertical, 4)

                    let openRemCount = store.reminders.filter { $0.completed != true }.count
                    sourceButton(
                        title: "Reminders",
                        count: "\(openRemCount) open",
                        tint: .reminder,
                        active: !store.hidden.contains(.reminders)
                    ) { mobile.show(.reminders, store.hidden.contains(.reminders)) }

                    let openBoardCount = store.shownBoards.count
                    sourceButton(
                        title: "Trello",
                        count: "\(openBoardCount) board\(openBoardCount == 1 ? "" : "s")",
                        tint: .brass,
                        active: !store.hidden.contains(.trello)
                    ) { mobile.show(.trello, store.hidden.contains(.trello)) }
                }
            }

            Spacer(minLength: 0)

            // Sync status card
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(store.pending.isEmpty ? Color.personal : Color.brass)
                        .frame(width: 7, height: 7)
                    Text(store.pending.isEmpty ? (store.isLocalMode ? "iCloud Ready" : "Server Synced") : "\(store.pending.count) pending")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.parchment)
                }
                Text(store.isLocalMode ? "EventKit · Private CloudKit" : (API.credentials.server ?? "Self-hosted"))
                    .font(.caption2)
                    .foregroundStyle(Color.muted)
                    .lineLimit(1)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.hairline, lineWidth: 0.75))
        }
        .padding(12)
        .frame(maxHeight: .infinity)
        .background(Color.canvas)
        .onChange(of: mobile.day) { _, newDay in
            if !Calendar.current.isDate(newDay, equalTo: displayMonth, toGranularity: .month) {
                displayMonth = newDay
            }
        }
    }

    private func sourceButton(title: String, count: String, tint: Color, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Circle()
                    .fill(active ? tint : tint.opacity(0.25))
                    .frame(width: 8, height: 8)
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(active ? Color.parchment : Color.muted)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(count)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(Color.muted)
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 40)
            .background(active ? Color.surface : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(active ? Color.hairline : Color.clear, lineWidth: 0.75))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Shared iPad right rail offering inline Tasks (with quick-add & filter chips), Inspector, and AI Assistant.
struct DeskRightRail: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @Environment(\.lumettoTheme) private var activeTheme
    @State private var search = ""

    var body: some View {
        let _ = activeTheme
        VStack(spacing: 0) {
            Picker("Rail", selection: $mobile.rightRailMode) {
                ForEach(RightRailMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.surface)

            Divider().overlay(Color.hairline)

            switch mobile.rightRailMode {
            case .tasks:
                tasksContent
            case .inspector:
                inspectorContent
            case .assistant:
                AgentView()
                    .background(Color.canvas)
                    .onAppear { AgentModel.shared.day = mobile.day }
            }
        }
        .background(Color.canvas)
    }

    private var tasksContent: some View {
        let cal = Calendar.current
        let day = mobile.day
        let isToday = cal.isDateInToday(day)
        let queue = store.queue(matching: search)
        let overdue = isToday
            ? queue.filter { !$0.done && $0.due.map { $0 < day } == true }.sorted { $0.due! > $1.due! }
            : []
        let dueOnDay = queue.filter {
            guard let due = $0.due, store.showDone || !$0.done else { return false }
            return cal.isDate(due, inSameDayAs: day)
        }
        let excludedIDs = Set(overdue.map(\.id) + dueOnDay.map(\.id))
        let allUpNext = queue
            .filter { !excludedIDs.contains($0.id) && (store.showDone || !$0.done) }
            .sorted { lhs, rhs in
                switch (lhs.due, rhs.due) {
                case (let l?, let r?): return l < r
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return lhs.title < rhs.title
                }
            }
        let upNext = Array(allUpNext.prefix(18))

        return VStack(spacing: 0) {
            VStack(spacing: 8) {
                Picker("Source", selection: $store.railSource) {
                    ForEach(RailSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)

                InlineQuickAddRow()
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)

            ActiveTaskFilterChips()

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
                        if allUpNext.count > 18 {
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
            .contentMargins(.bottom, 64, for: .scrollContent)
            .refreshable {
                await Task { await mobile.forceRefresh(showFeedback: true) }.value
            }
            .overlay {
                if overdue.isEmpty && dueOnDay.isEmpty && upNext.isEmpty {
                    AllClearLampView()
                }
            }
        }
    }

    @ViewBuilder
    private var inspectorContent: some View {
        switch mobile.inspectorItem {
        case .event(let event):
            let current = store.find(event) ?? event
            NavigationStack {
                Form {
                    EventDetailSections(event: current, onDismiss: { mobile.inspectorItem = nil })
                }
                .canvasBackground()
                .toolbar {
                    if !current.isReadOnly {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Edit") { mobile.route = .event(current) }
                        }
                    }
                }
            }
            .id(current.key)
        case .reminder(let reminder):
            let current = store.allReminders.first(where: { $0.id == reminder.id }) ?? reminder
            taskInspector(task: .reminder(current), notes: current.notes)
        case .card(let card):
            let current = store.allCards.first(where: { $0.id == card.id }) ?? card
            taskInspector(task: .card(current), notes: current.desc)
        case nil:
            ContentUnavailableView(
                "Select an item",
                systemImage: "sidebar.right",
                description: Text("Tap any event or task on your calendar to inspect and adjust it inline.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.canvas)
        }
    }

    private func taskInspector(task: TaskItem, notes: String?) -> some View {
        let overdue = !task.done && task.due.map { Bucket.of($0) == .overdue } == true
        return Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(task.context)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(task.tint)
                    Text(task.title)
                        .font(.title3.weight(.bold))
                        .strikethrough(task.done)
                    if let due = task.dueLabel {
                        Label(due, systemImage: "calendar")
                            .font(.subheadline)
                            .foregroundStyle(overdue ? Color.danger : .secondary)
                    }
                }
                Button(task.checked ? "Reopen" : "Mark Complete",
                       systemImage: task.checked ? "arrow.uturn.backward" : "checkmark.circle") {
                    Task { await mobile.toggle(task) }
                }
                .frame(minHeight: 44)
            }
            if store.canReschedule(task) {
                Section("Reschedule") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            rescheduleChip("Today", days: 0, task: task)
                            rescheduleChip("Tomorrow", days: 1, task: task)
                            rescheduleChip("Next week", days: 7, task: task)
                        }
                    }
                }
            }
            if case .card(let card) = task, let checklists = card.checklists, !checklists.isEmpty {
                ForEach(checklists) { list in
                    Section(list.name ?? "Checklist") {
                        ForEach(list.items ?? []) { item in
                            Button { Task { await mobile.toggle(item, on: card) } } label: {
                                Label {
                                    Text(item.name ?? "").strikethrough(item.complete == true).foregroundStyle(Color.parchment)
                                } icon: {
                                    Image(systemName: item.complete == true ? "checkmark.square.fill" : "square")
                                        .foregroundStyle(item.complete == true ? Color.personal : .brass)
                                }
                                .frame(minHeight: 44, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            if let notes, !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Section("Notes") {
                    Text(notes).font(.callout).textSelection(.enabled)
                }
            }
            Section {
                Button("Open Full Editor", systemImage: "square.and.pencil") {
                    mobile.route = Route(task)
                }
                if !task.done {
                    Button("Find Time", systemImage: "calendar.badge.clock") {
                        mobile.route = .findTime(task)
                    }
                }
            }
        }
        .canvasBackground()
    }

    private func rescheduleChip(_ title: String, days: Int, task: TaskItem) -> some View {
        Button(title) {
            Task { await store.push(task, daysFromToday: days) }
        }
        .buttonStyle(.bordered)
        .frame(minHeight: 44)
    }
}
