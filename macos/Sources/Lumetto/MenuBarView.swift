import SwiftUI

/// The menu bar panel: the next meeting, what is due, and a line to capture something.
struct MenuBarView: View {
    @EnvironmentObject var store: Store
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL
    @AppStorage(Prefs.theme.key) private var theme = AppTheme.dark
    @StateObject private var capture = CaptureModel(kind: .quick, draft: EventDraft())
    /// Today's events, whichever week the window is showing.
    @StateObject private var today = Box<[Event]?>(nil)
    @SwiftUI.FocusState private var typing: Bool

    var body: some View {
        // The window may not have drawn yet.
        Palette.current = theme.appPalette
        return VStack(alignment: .leading, spacing: 10) {
            if store.needsSignIn {
                Button("Sign in to Lumetto…", action: openApp)
            }
            meeting
            Divider()
            tasks
            Divider()
            entry
            ToastView()
            HStack {
                Button("Open Lumetto", action: openApp)
                Spacer()
                Button {
                    Task {
                        await store.forceRefresh(showFeedback: false)
                        today.value = await store.glance()?.events ?? today.value
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .symbolEffect(.rotate, isActive: store.isRefreshing)
                }
                .disabled(store.isRefreshing)
                .keyboardShortcut("r", modifiers: [.command])
                .help("Force refresh (⌘R)")
                .accessibilityLabel("Force refresh")
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.link).font(.caption)
        }
        .padding(12)
        .frame(width: 320)
        .tint(.brass)
        .defaultFocus($typing, true)
        .onAppear {
            typing = true
            Task { await load() }
        }
    }

    private func load() async {
        today.value = await store.glance()?.events ?? today.value
        if !store.reminderListsReady { await store.startEventKit() }
        await store.refresh()
    }

    private func openApp() {
        openWindow(id: "main")
        NSApp.activate()
    }

    private var meeting: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = context.date
            if let event = today.value?.nextMeeting(after: now), let start = event.startDate, let end = event.endDate {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        GlyphTitle(title: event.summary ?? "Untitled").fontWeight(.semibold).lineLimit(1)
                        Text("\(start <= now ? "Now, until \(end.clock)" : "\(start.clock), in \(minutes(start.timeIntervalSince(now)))") · \(event.accountWord)")
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    if let url = event.meetingURL {
                        Button { openURL(url) } label: {
                            Label(event.meetingShortJoinLabel, systemImage: "video.fill")
                                .labelStyle(.titleAndIcon)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.brass)
                        .controlSize(.small)
                    }
                }
            } else {
                Text(today.value == nil ? "Loading…" : "No more meetings today").foregroundStyle(.secondary)
            }
        }
    }

    private func minutes(_ seconds: TimeInterval) -> String {
        let m = max(1, Int(seconds / 60))
        return m < 60 ? "\(m) min" : "\(m / 60)h \(m % 60)m"
    }

    @ViewBuilder private var tasks: some View {
        let due = (store.reminders.map(TaskItem.reminder) + store.cards.map(TaskItem.card)).dueByToday()
        if due.isEmpty {
            Text("Nothing due today").foregroundStyle(.secondary)
        }
        ForEach(due.prefix(3)) { task in
            HStack(spacing: 8) {
                CheckButton(task: task)
                GlyphTitle(title: task.title).lineLimit(1)
            }
        }
        if due.count > 3 {
            Text("\(due.count - 3) more in Lumetto").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var entry: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Capture", text: $capture.line, prompt: Text("Dentist Tuesday at 3"))
                .labelsHidden()
                .focused($typing)
                .onChange(of: capture.line) { capture.lineChanged() }
                .task(id: capture.line) { if !capture.smart { await capture.readBack() } }
                .onSubmit(save)
                .accessibilityLabel("Quick capture")
            // What is about to be saved, as in the capture sheet.
            ForEach(capture.review) { item in
                Text("\(item.kind.rawValue): \(item.title)" + (item.hasDate ? ", \(item.start.formatted(.dateTime.weekday().month().day()))" + (item.allDay ? "" : " \(item.start.clock)") : ""))
                    .font(.caption)
            }
            if !capture.preview.isEmpty { Text(capture.preview).font(.caption).foregroundStyle(.secondary) }
            if !capture.line.isEmpty {
                Button(capture.saveLabel, action: save).disabled(!capture.ready)
            }
        }
    }

    private func save() {
        guard capture.ready else { return }
        capture.save(store) {
            capture.line = ""
            capture.lineChanged()
        }
    }
}
