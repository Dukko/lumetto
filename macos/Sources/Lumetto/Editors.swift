import SwiftUI

struct EditorSheet: View {
    let editor: Editor
    @EnvironmentObject var store: Store

    var body: some View {
        switch editor {
        case .event(let e): EventCopies(event: e)
        case .reminder(let r): ReminderDetail(reminder: r)
        case .card(let c): CardEditor(card: c)
        case .capture(let kind, let title, let start): CaptureView(kind: kind, title: title, start: start)
        case .vault: VaultView()
        case .plan(let request): PlanSheet(request: request)
        case .gotTime: GotTimeView()
        case .findTime(let task): FindTimeView(task: task)
        case .shortcuts: ShortcutsView()
        case .search: CalendarSearchView()
        case .mirror: MirrorView()
        case .icon(let title): IconPicker(title: title, inSheet: true)
        case .paywall(let feature): PaywallSheet(highlightedFeature: feature)
        case .manageCalendars: CalendarManagerView()
        case .subscribeCalendar: SubscribeCalendarView()
        case .newCalendar: NewCalendarView()
        case .editCalendar(let cal): EditCalendarView(calendar: cal)
        case .changelog:
            ChangelogView(
                onShowWhatsNew: { store.editor = .whatsNew($0) },
                onClose: { store.editor = nil }
            )
            .frame(width: 500, height: 540)
        case .whatsNew(let release):
            WhatsNewView(
                release: release,
                onTryAction: { action in
                    WhatsNewState.markSeen(build: release.build)
                    store.editor = nil
                    if action == "lampFocus" && !store.lampFocus {
                        withAnimation(.snappy) { store.toggleLampFocus() }
                    }
                },
                onOpenChangelog: {
                    WhatsNewState.markSeen(build: release.build)
                    store.editor = .changelog
                },
                onDismiss: {
                    WhatsNewState.markSeen(build: release.build)
                    store.editor = nil
                }
            )
            .frame(width: 480)
            .frame(minHeight: 360, maxHeight: 620)
        case .setupAssistant:
            MacSetupAssistantView(onClose: { store.editor = nil })
                .environmentObject(store)
        case .importICS(let result):
            ICSImportSheet(result: result) { importedDate in
                store.jump(to: importedDate)
            }
            .environmentObject(store)
        }
    }
}

/// A grouped form with its buttons pinned underneath.
struct SheetShell<Fields: View, Actions: View>: View {
    let title: String
    @ViewBuilder var fields: Fields
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            Text(title).font(.headline).lineLimit(2).padding(.top, 16).padding(.horizontal)
            Form { fields }.formStyle(.grouped)
                // The window's toast sits behind a sheet, so failures show here, above the buttons.
                .overlay(alignment: .bottom) { ToastView().padding(8) }
            // Marks where the scrolling stops, so text isn't cut off against the buttons.
            Divider()
            HStack { actions }.padding([.horizontal, .bottom], 16).padding(.top, 12)
        }
        .frame(width: 460)
        .frame(minHeight: 340, maxHeight: 640)
    }
}

/// Suggested blocks of time, to book what's ticked.
struct PlanSheet: View {
    @StateObject private var model: PlanModel
    @ObservedObject private var entitlements = EntitlementStore.shared
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss

    init(request: PlanRequest) { _model = StateObject(wrappedValue: PlanModel(request)) }

    var body: some View {
        if !entitlements.has(.smartScheduling) {
            PaywallSheet(highlightedFeature: .smartScheduling)
        } else {
            SheetShell(title: model.request.title) {
                PlanSections(model: model)
            } actions: {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(model.bookLabel(in: store)) { Task { if await model.book(store) { dismiss() } } }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(model.picked.isEmpty || model.booking)
            }
            .frame(height: 620)
            .interactiveDismissDisabled(model.booking)
            .task(id: model.key) { await model.load(store) }
        }
    }
}

/// A button that plans time for one task, over whatever sheet it is on.
struct AutoScheduleButton: View {
    let task: TaskItem
    @StateObject private var open = Box(false)
    @EnvironmentObject var store: Store

    var body: some View {
        Button { open.value = true } label: {
            HStack(spacing: 6) {
                Label("Auto-Schedule in Blocks…", systemImage: "calendar.badge.clock")
                ProBadge(feature: .smartScheduling)
            }
        }
        .sheet(isPresented: $open.value) { PlanSheet(request: .task(task)).environmentObject(store) }
    }
}

/// A labelled text field for sheets. A grouped form right-aligns a TextField's text, which hides typed
/// spaces until another character follows, and only a field without its own label can be left-aligned.
struct SheetField: View {
    let label: String
    @Binding var text: String
    var prompt: Text? = nil
    var axis: Axis = .horizontal

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(label).fixedSize().accessibilityHidden(true)
            TextField(label, text: $text, prompt: prompt, axis: axis)
                .labelsHidden().multilineTextAlignment(.leading)
        }
    }
}

private struct EventFields: View {
    @Binding var draft: EventDraft
    let ooo: Bool
    let isNew: Bool
    @EnvironmentObject var store: Store

    var body: some View {
        SheetField(label: "Title", text: $draft.title)
        if store.isLocalMode {
            if isNew && !store.writableCalendars.isEmpty {
                Picker("Calendar", selection: $draft.calendarID) {
                    ForEach(store.writableCalendars) { cal in
                        Text("\(cal.name) (\(cal.sourceTitle ?? cal.account.capitalized))").tag(cal.id)
                    }
                }
                .onAppear {
                    if draft.calendarID.isEmpty,
                       let def = store.defaultCalendar(for: ooo || draft.account == "work" ? .work : .personal) ?? store.writableCalendars.first {
                        draft.calendarID = def.id
                        draft.account = def.account
                    }
                }
                .onChange(of: draft.calendarID) { _, newId in
                    if let chosen = store.writableCalendars.first(where: { $0.id == newId }) {
                        draft.account = chosen.account
                    }
                }
            }
        } else {
            Picker("Account", selection: $draft.account) {
                Text("Work").tag("work")
                Text("Personal").tag("personal")
                if !store.iCloudTargets.isEmpty || draft.account == ICloudCalendars.account {
                    Text("iCloud").tag(ICloudCalendars.account)
                }
            }
            .disabled(!isNew || ooo)
            if isNew && !ooo && draft.account == ICloudCalendars.account {
                Picker("Calendar", selection: $draft.calendarID) {
                    ForEach(store.iCloudTargets) { Text($0.name).tag($0.id) }
                }
                .onAppear {
                    if draft.calendarID.isEmpty { draft.calendarID = store.iCloudTargets.first?.id ?? "" }
                }
            }
        }
        if !ooo { SheetField(label: "Location", text: $draft.location) }
        Toggle("All day", isOn: $draft.wholeDay)
        DatePicker("Start", selection: $draft.movingStart, displayedComponents: draft.allDay ? .date : [.date, .hourAndMinute])
        DatePicker(draft.allDay ? "End (inclusive)" : "End", selection: $draft.end,
                   displayedComponents: draft.allDay ? .date : [.date, .hourAndMinute])
        if ooo {
            Picker("Auto-decline", selection: $draft.declineMode) {
                ForEach(declineModes, id: \.0) { Text($0.1).tag($0.0) }
            }
            SheetField(label: "Decline message", text: $draft.declineMessage, axis: .vertical)
        } else {
            SheetField(label: "Notes", text: $draft.notes, axis: .vertical).lineLimit(3...8)
        }
    }
}

/// A meeting on several calendars opens with a picker for which copy to look at.
private struct EventCopies: View {
    let event: Event
    @StateObject private var index = Box(0)

    var body: some View {
        let copies = event.copies ?? [event]
        EventEditor(event: copies[index.value], shown: event, index: $index.value).id(index.value)
    }
}

/// Guards macOS sheets against silently discarding unsaved edits on Close/Cancel/Esc.
private struct MacEditGuard: ViewModifier {
    let dirty: Bool
    @Binding var asking: Bool
    let discard: () -> Void

    func body(content: Content) -> some View {
        content
            .interactiveDismissDisabled(dirty)
            .confirmationDialog("Discard your changes?", isPresented: $asking, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive, action: discard)
                Button("Keep Editing", role: .cancel) {}
            }
    }
}

private extension View {
    func guardsMacEdits(_ dirty: Bool, asking: Binding<Bool>, discard: @escaping () -> Void) -> some View {
        modifier(MacEditGuard(dirty: dirty, asking: asking, discard: discard))
    }
}

private struct EventEditor: View {
    let event: Event
    /// The event as drawn on the calendar, with its copies.
    let shown: Event
    @Binding var index: Int
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @StateObject private var draft: Box<EventDraft>
    @StateObject private var confirmDelete = Box(false)
    @StateObject private var confirmDiscard = Box(false)
    @StateObject private var copiedLink = Box(false)

    init(event: Event, shown: Event, index: Binding<Int>) {
        self.event = event
        self.shown = shown
        _index = index
        _draft = StateObject(wrappedValue: Box(EventDraft(event)))
    }

    private var dirty: Bool {
        !event.isReadOnly && !NSDictionary(dictionary: draft.value.body(ooo: event.isOOO))
            .isEqual(to: EventDraft(event).body(ooo: event.isOOO))
    }

    private var titleEmpty: Bool {
        draft.value.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func nudge(_ label: String, start: Int, end: Int) -> some View {
        Button(label) {
            let cal = Calendar.current
            if let nextStart = cal.date(byAdding: .minute, value: start, to: draft.value.start),
               let nextEnd = cal.date(byAdding: .minute, value: end, to: draft.value.end),
               nextEnd > nextStart {
                draft.value.start = nextStart
                draft.value.end = nextEnd
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    var body: some View {
        SheetShell(title: event.summary ?? "Event") {
            if let copies = shown.copies {
                Picker("Appears in \(copies.count) calendars", selection: $index) {
                    ForEach(copies.indices, id: \.self) { i in
                        Text(copies[i].calendarName ?? copies[i].account ?? "Calendar").tag(i)
                    }
                }
            }
            if store.isHidden(event) {
                Text("Hidden from Lumetto. It is still on your calendar.").foregroundStyle(.secondary)
            }
            if let url = event.meetingURL {
                HStack(spacing: 8) {
                    Button {
                        openURL(url)
                    } label: {
                        Label(event.meetingJoinLabel, systemImage: "video.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.brass)

                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url.absoluteString, forType: .string)
                        copiedLink.value = true
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(1500))
                            copiedLink.value = false
                        }
                    } label: {
                        Label(copiedLink.value ? "Copied" : "Copy link", systemImage: copiedLink.value ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Spacer(minLength: 0)

                    if let host = url.host, !host.isEmpty {
                        Text(host)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            InviteSection(event: event)
            if let block = store.timeblock(for: event) {
                LinkedItemSection(block: block, open: { store.editor = .card($0) },
                                  markDone: { Task { if await store.complete(block) { dismiss() } } })
            }
            if let calendar = event.calendarName { LabeledContent("Calendar", value: calendar) }
            if event.isReadOnly { Text("Read-only: this event can't be edited or deleted here.").foregroundStyle(.secondary) }
            EventFields(draft: $draft.value, ooo: event.isOOO, isNew: false).disabled(event.isReadOnly)
            if !event.isReadOnly && !draft.value.allDay {
                LabeledContent("Adjust") {
                    HStack(spacing: 6) {
                        nudge("−15m", start: -15, end: -15)
                        nudge("+15m", start: 15, end: 15)
                        nudge("+1h", start: 60, end: 60)
                        nudge("+1d", start: 1440, end: 1440)
                    }
                }
            }
            IconRow(title: draft.value.title)
            if !event.isOOO {
                // Leaves the sheet, so not while there are edits to lose.
                Button {
                    dismiss()
                    store.showPanel(agent: true)
                    AgentModel.shared.prep(event, store: store)
                } label: {
                    HStack(spacing: 6) {
                        Label("Prep with Assistant", systemImage: "bubble.left.and.text.bubble.right")
                        ProBadge(feature: .aiAssistant)
                    }
                }
                .disabled(dirty)
                ObsidianSection(target: PinTarget(itemKey: "event:\(event.account ?? "personal"):\(event.id)", label: event.summary ?? "Event"),
                                title: event.summary ?? "", date: event.start ?? "", account: event.account ?? "work", isEvent: true)
            }
        } actions: {
            if !event.isReadOnly { Button("Delete", role: .destructive) { confirmDelete.value = true } }
            Menu(store.isHidden(event) ? "Hidden" : "Hide") {
                HideButtons(event: shown, copy: event) { dismiss() }
            }
            .fixedSize()
            Spacer()
            Button("Close") { if dirty { confirmDiscard.value = true } else { dismiss() } }.keyboardShortcut(.cancelAction)
            if !event.isReadOnly {
                Button("Save Changes") {
                    Task { if await store.write("PATCH", store.eventPath(event), draft.value.body(ooo: event.isOOO), success: "Event updated") { dismiss() } }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(!dirty || titleEmpty)
            }
        }
        .guardsMacEdits(dirty, asking: $confirmDiscard.value) { dismiss() }
        .confirmationDialog(
            event.isInSeries ? "Delete recurring event “\(event.summary ?? "event")”?" : "Delete “\(event.summary ?? "event")”?",
            isPresented: $confirmDelete.value
        ) {
            if event.isInSeries {
                Button("Delete This Event", role: .destructive) {
                    Task { if await store.deleteEvent(event, scope: .thisEvent) { dismiss() } }
                }
                Button("Delete Entire Series", role: .destructive) {
                    Task { if await store.deleteEvent(event, scope: .allEvents) { dismiss() } }
                }
            } else {
                Button("Delete", role: .destructive) {
                    Task { if await store.deleteEvent(event, scope: .thisEvent) { dismiss() } }
                }
            }
        }
    }
}

private struct ReminderDetail: View {
    let reminder: Reminder
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @StateObject private var title: Box<String>
    @StateObject private var listID: Box<String>
    @StateObject private var hasDue: Box<Bool>
    @StateObject private var allDay: Box<Bool>
    @StateObject private var due: Box<Date>
    @StateObject private var recurrence: Box<ReminderRecurrence?>
    @StateObject private var notes: Box<String>
    @StateObject private var completed: Box<Bool>
    @StateObject private var confirmDelete = Box(false)
    @StateObject private var confirmDiscard = Box(false)

    private var dirty: Bool {
        store.usingEventKit && !EventKitReminders.Changes.from(
            reminder,
            title: title.value,
            listId: listID.value.isEmpty ? nil : listID.value,
            due: hasDue.value ? due.value : nil,
            allDay: allDay.value,
            notes: notes.value,
            completed: completed.value,
            recurrence: hasDue.value ? recurrence.value : nil
        ).isEmpty
    }

    init(reminder: Reminder) {
        self.reminder = reminder
        _title = StateObject(wrappedValue: Box(reminder.title ?? ""))
        _listID = StateObject(wrappedValue: Box(reminder.listId ?? ""))
        _hasDue = StateObject(wrappedValue: Box(DateParser.parse(reminder.due) != nil))
        _allDay = StateObject(wrappedValue: Box(reminder.allDay == true))
        _due = StateObject(wrappedValue: Box(DateParser.parse(reminder.due) ?? .now))
        _recurrence = StateObject(wrappedValue: Box(reminder.recurrence))
        _notes = StateObject(wrappedValue: Box(reminder.notes ?? ""))
        _completed = StateObject(wrappedValue: Box(reminder.completed == true))
    }

    var body: some View {
        if store.usingEventKit {
            SheetShell(title: reminder.title ?? "Reminder") {
                SheetField(label: "Title", text: $title.value)
                IconRow(title: title.value)
                Picker("List", selection: $listID.value) {
                    ForEach(store.lists) { Text($0.title).tag($0.id) }
                }
                Toggle("Due date", isOn: $hasDue.value)
                    .onChange(of: hasDue.value) { _, on in if !on { recurrence.value = nil } }
                if hasDue.value {
                    Toggle("All day", isOn: $allDay.value)
                    DatePicker("Due", selection: $due.value,
                               displayedComponents: allDay.value ? .date : [.date, .hourAndMinute])
                }
                if hasDue.value || recurrence.value != nil {
                    RecurrenceEditor(recurrence: $recurrence.value)
                }
                Toggle("Completed", isOn: $completed.value)
                Toggle("Exclude from auto-planning", isOn: Binding(
                    get: { store.isUnplannable(title: title.value.isEmpty ? (reminder.title ?? "") : title.value) },
                    set: { store.setUnplannable(title: title.value.isEmpty ? (reminder.title ?? "") : title.value, $0) }
                ))
                if reminder.completed != true { AutoScheduleButton(task: .reminder(reminder)) }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Notes").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $notes.value).frame(minHeight: 80).accessibilityLabel("Notes")
                }
            } actions: {
                Button("Delete", role: .destructive) { confirmDelete.value = true }
                Spacer()
                Button("Cancel") { if dirty { confirmDiscard.value = true } else { dismiss() } }.keyboardShortcut(.cancelAction)
                Button("Save Changes") {
                    Task {
                        let ok = await store.updateReminder(
                            reminder,
                            title: title.value,
                            listId: listID.value.isEmpty ? nil : listID.value,
                            due: hasDue.value ? due.value : nil,
                            allDay: allDay.value,
                            notes: notes.value,
                            completed: completed.value,
                            recurrence: hasDue.value ? recurrence.value : nil
                        )
                        if ok { dismiss() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!dirty || title.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .guardsMacEdits(dirty, asking: $confirmDiscard.value) { dismiss() }
            .confirmationDialog(
                reminder.recurrence != nil
                    ? "Delete recurring reminder “\(reminder.title ?? "reminder")”?"
                    : "Delete “\(reminder.title ?? "reminder")”?",
                isPresented: $confirmDelete.value
            ) {
                Button("Delete", role: .destructive) {
                    Task {
                        if await store.deleteReminder(reminder) { dismiss() }
                    }
                }
            } message: {
                if reminder.recurrence != nil {
                    Text("This removes the reminder and stops all future repeats.")
                }
            }
        } else {
            SheetShell(title: reminder.title ?? "Reminder") {
                Text("Connect Apple Reminders on this Mac to edit titles, dates, notes, and lists directly.")
                    .foregroundStyle(.secondary)
                Button("Connect Apple Reminders") {
                    Task { await store.enableEventKit(requestIfUndetermined: true) }
                }
                LabeledContent("List", value: reminder.listTitle ?? "Reminders")
                IconRow(title: reminder.title ?? "")
                if let due = DateParser.parse(reminder.due) {
                    LabeledContent("Due", value: due.formatted(date: .abbreviated, time: reminder.allDay == true ? .omitted : .shortened))
                }
                if let rec = reminder.recurrence {
                    LabeledContent("Repeat", value: rec.summary)
                }
                if let notes = reminder.notes, !notes.isEmpty { Text(notes).textSelection(.enabled) }
                Toggle("Exclude from auto-planning", isOn: Binding(
                    get: { store.isUnplannable(title: reminder.title ?? "") },
                    set: { store.setUnplannable(title: reminder.title ?? "", $0) }
                ))
                if reminder.completed != true { AutoScheduleButton(task: .reminder(reminder)) }
            } actions: {
                Button(reminder.completed == true ? "Reopen" : "Mark Complete") {
                    Task { await store.toggle(.reminder(reminder)) }
                    dismiss()
                }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
    }
}

private struct CardEditor: View {
    let card: Card
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @StateObject private var name: Box<String>
    @StateObject private var listID: Box<String>
    @StateObject private var hasDue: Box<Bool>
    @StateObject private var due: Box<Date>
    @StateObject private var complete: Box<Bool>
    @StateObject private var desc: Box<String>
    @StateObject private var confirmArchive = Box(false)
    @StateObject private var confirmDiscard = Box(false)

    private var dirty: Bool {
        let oldDue = DateParser.parse(card.due)
        let dueChanged = (hasDue.value != (oldDue != nil)) || (hasDue.value && due.value != oldDue)
        let doneChanged = (hasDue.value && complete.value) != (card.dueComplete == true)
        return name.value != (card.name ?? "")
            || listID.value != (card.listId ?? "")
            || desc.value != (card.desc ?? "")
            || dueChanged
            || doneChanged
    }

    init(card: Card) {
        self.card = card
        _name = StateObject(wrappedValue: Box(card.name ?? ""))
        _listID = StateObject(wrappedValue: Box(card.listId ?? ""))
        _hasDue = StateObject(wrappedValue: Box(DateParser.parse(card.due) != nil))
        _due = StateObject(wrappedValue: Box(DateParser.parse(card.due) ?? .now))
        _complete = StateObject(wrappedValue: Box(card.dueComplete == true))
        _desc = StateObject(wrappedValue: Box(card.desc ?? ""))
    }

    private var path: String { "/trello/cards/\(API.escape(card.id))" }
    /// The freshest copy, so checklist ticks show after a reload.
    private var current: Card { store.allCards.first { $0.id == card.id } ?? card }

    var body: some View {
        SheetShell(title: "Trello card") {
            SheetField(label: "Card title", text: $name.value)
            IconRow(title: name.value)
            // Checklists come first: ticking them off is the usual reason to open a card.
            ForEach(current.checklists ?? []) { list in
                Section(list.name ?? "Checklist") {
                    ForEach(list.items ?? []) { item in
                        Toggle(item.name ?? "", isOn: Binding(get: { item.complete == true }, set: { on in
                            Task { await store.write("PATCH", path + "/checkItem/\(API.escape(item.id))", ["complete": on]) }
                        }))
                        .toggleStyle(.checkbox)
                    }
                }
            }
            Picker("Board & list", selection: $listID.value) {
                ForEach(store.boards) { board in
                    ForEach(board.lists ?? []) { Text("\(board.name) — \($0.name)").tag($0.id) }
                }
            }
            Toggle("Has due date", isOn: $hasDue.value)
            if hasDue.value {
                DatePicker("Due", selection: $due.value)
                Toggle("Mark due date complete", isOn: $complete.value)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Description").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $desc.value).frame(minHeight: 90, maxHeight: 180).accessibilityLabel("Description")
            }
            TimeblockSection(card: current)
            Toggle("Exclude from auto-planning", isOn: Binding(
                get: { store.isUnplannable(title: name.value.isEmpty ? (card.name ?? "") : name.value) },
                set: { store.setUnplannable(title: name.value.isEmpty ? (card.name ?? "") : name.value, $0) }
            ))
            if current.dueComplete != true { Section { AutoScheduleButton(task: .card(current)) } }
            ObsidianSection(target: PinTarget(itemKey: "card:\(card.id)", label: card.name ?? "Card"),
                            title: card.name ?? "", date: card.due ?? "", account: "work", isEvent: false)
        } actions: {
            Button("Archive", role: .destructive) { confirmArchive.value = true }
            if let url = card.shortUrl.flatMap(URL.init(string:)) { Link("Open in Trello", destination: url) }
            Spacer()
            Button("Cancel") { if dirty { confirmDiscard.value = true } else { dismiss() } }.keyboardShortcut(.cancelAction)
            Button("Save", action: save).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(!dirty || name.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .guardsMacEdits(dirty, asking: $confirmDiscard.value) { dismiss() }
        .confirmationDialog("Archive this card?", isPresented: $confirmArchive.value) {
            Button("Archive", role: .destructive) {
                Task { if await store.write("PATCH", path, ["closed": true], success: "Card archived") { dismiss() } }
            }
        }
    }

    /// Only what was edited, so saving never undoes a change made elsewhere.
    private func save() {
        var body: [String: Any] = [:]
        if name.value != (card.name ?? "") { body["name"] = name.value }
        if listID.value != (card.listId ?? "") { body["listId"] = listID.value }
        if desc.value != (card.desc ?? "") { body["desc"] = desc.value }
        let old = DateParser.parse(card.due)
        if hasDue.value && due.value != old { body["due"] = due.value.ISO8601Format() }
        if !hasDue.value && old != nil { body["due"] = NSNull() }
        let done = hasDue.value && complete.value
        if done != (card.dueComplete == true) { body["dueComplete"] = done }
        guard !body.isEmpty else { return dismiss() }
        Task { if await store.write("PATCH", path, body, success: "Card updated") { dismiss() } }
    }
}

/// Quick capture: a new event, Out of Office, reminder or Trello card.
private struct CaptureView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: CaptureModel
    /// The first field, so typing can start as soon as the sheet opens.
    @SwiftUI.FocusState private var typing: Bool
    @StateObject private var confirmDiscard = Box(false)

    private var dirty: Bool {
        !model.review.isEmpty
            || !model.line.isEmpty
            || !model.draft.title.isEmpty
            || !model.draft.location.isEmpty
            || !model.draft.notes.isEmpty
    }

    init(kind: CaptureKind, title: String, start: Date?) {
        var d = EventDraft()
        d.title = title
        d.account = NewItemDefaults.account
        let length = TimeInterval(NewItemDefaults.minutes * 60)
        let cal = Calendar.current
        d.start = start ?? cal.nextDate(after: .now, matching: DateComponents(minute: 0), matchingPolicy: .nextTime)!
        d.end = (start == nil ? nil : CaptureDefaults.end) ?? d.start.addingTimeInterval(length)
        if kind == .ooo { d.allDay = true; d.end = d.start; d.title = "Out of Office"; d.account = "work" }
        _model = StateObject(wrappedValue: CaptureModel(kind: kind, draft: d, line: kind == .quick ? d.title : ""))
    }

    var body: some View {
        SheetShell(title: "Quick Capture") {
            Picker("Type", selection: Binding(get: { model.kind }, set: { new in
                // One field on the Mac: what was typed follows the type.
                if model.kind == .quick { model.draft.title = model.line }
                if new == .quick { model.line = model.draft.title }
                model.kind = new
                model.switched(to: new)
            })) {
                ForEach(CaptureKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            switch model.kind {
            case .quick:
                SheetField(label: "What and when", text: $model.line, prompt: Text("Dentist Tuesday at 3, remind me the day before"))
                    .focused($typing)
                    .onChange(of: model.line) { model.lineChanged() }
                    .task(id: model.line) { if !model.smart { await model.readBack() } }
                if !model.review.isEmpty {
                    ForEach(model.review) { item in ReviewRow(item: model.binding(for: item)) { model.review.removeAll { $0.id == item.id } } }
                } else {
                    Text(!model.preview.isEmpty ? model.preview
                         : model.smart ? "Say several things at once. You can check them before anything is saved."
                         : "Tags: @work, #rem, #trello, #ooo. Dates like tomorrow 9am or Dec 28-30.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            case .event, .ooo:
                EventFields(draft: $model.draft, ooo: model.kind == .ooo, isNew: true)
                if model.kind == .event && model.draft.title.isEmpty && !model.draft.allDay && model.draft.end > model.draft.start {
                    // A stretch dragged on the calendar can be filled with tasks instead.
                    Button("Fill This Time with Tasks…", systemImage: "wand.and.stars") {
                        store.editor = .plan(.day(window: DateInterval(start: model.draft.start, end: model.draft.end)))
                    }
                }
            case .reminder, .card:
                SheetField(label: "Title", text: $model.draft.title)
                    .focused($typing)
                Picker("List", selection: $model.listID) {
                    Text(model.kind == .reminder ? "Default list" : "Choose a list").tag("")
                    if model.kind == .reminder {
                        ForEach(store.lists) { Text($0.title).tag($0.id) }
                    } else {
                        ForEach(store.boards) { board in
                            ForEach(board.lists ?? []) { Text("\(board.name) — \($0.name)").tag($0.id) }
                        }
                    }
                }
                Toggle("Due date", isOn: $model.hasDue)
                    .onChange(of: model.hasDue) { _, on in if !on { model.recurrence = nil } }
                if model.hasDue {
                    if model.kind == .reminder && store.usingEventKit {
                        Toggle("All day", isOn: $model.reminderAllDay)
                        DatePicker("Due", selection: $model.draft.start,
                                   displayedComponents: model.reminderAllDay ? .date : [.date, .hourAndMinute])
                        RecurrenceEditor(recurrence: $model.recurrence)
                    } else {
                        DatePicker("Due", selection: $model.draft.start)
                    }
                }
            }
        } actions: {
            Spacer()
            Button("Cancel") { if dirty { confirmDiscard.value = true } else { dismiss() } }.keyboardShortcut(.cancelAction)
            Button(model.saveLabel) { model.save(store) { dismiss() } }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(!model.ready)
        }
        .guardsMacEdits(dirty, asking: $confirmDiscard.value) { dismiss() }
        .defaultFocus($typing, true)
        .task {
            if model.draft.calendarID.isEmpty {
                let role: Store.CalendarRole = model.kind == .ooo || NewItemDefaults.account == "work" ? .work : .personal
                if let def = store.defaultCalendar(for: role) {
                    model.draft.account = def.account
                    model.draft.calendarID = def.id
                }
            }
            if model.kind == .card && model.listID.isEmpty, let listId = store.defaultTrelloListID {
                model.listID = listId
            }
            typing = true
        }
        .onDisappear { CaptureDefaults.end = nil }
    }
}

private struct ReviewRow: View {
    @Binding var item: CaptureItem
    let remove: () -> Void
    @EnvironmentObject var store: Store

    var body: some View {
        Section {
            HStack {
                Picker("Type", selection: Binding(get: { item.kind }, set: { kind in
                    // List ids don't carry over between reminders and Trello.
                    item.listID = kind == .card ? store.defaultTrelloListID : nil
                    item.kind = kind
                })) {
                    ForEach(CaptureItem.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().fixedSize()
                TextField("Title", text: $item.title).labelsHidden()
                Button("Remove", systemImage: "xmark.circle", action: remove).labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            if item.kind != .event { Toggle("Has date", isOn: $item.hasDate) }
            if item.kind == .event || item.hasDate {
                if item.kind != .card { Toggle("All day", isOn: $item.allDay) }
                DatePicker("When", selection: $item.start,
                           displayedComponents: item.allDay && item.kind != .card ? .date : [.date, .hourAndMinute])
            }
            switch item.kind {
            case .event:
                if !item.allDay { Stepper("\(item.minutes) min", value: $item.minutes, in: 15...720, step: 15) }
                if store.isLocalMode && !store.writableCalendars.isEmpty {
                    Picker("Calendar", selection: Binding(
                        get: { item.calendarID ?? store.writableCalendars.first?.id ?? "" },
                        set: { id in
                            item.calendarID = id
                            if let cal = store.writableCalendars.first(where: { $0.id == id }) {
                                item.account = cal.account
                            }
                        }
                    )) {
                        ForEach(store.writableCalendars) { cal in
                            Text("\(cal.name) (\(cal.sourceTitle ?? cal.account.capitalized))").tag(cal.id)
                        }
                    }
                    .onAppear {
                        if item.calendarID == nil || item.calendarID?.isEmpty == true {
                            let match = store.writableCalendars.first(where: { $0.account == item.account })
                                ?? store.writableCalendars.first
                            if let match {
                                item.calendarID = match.id
                                item.account = match.account
                            }
                        }
                    }
                } else {
                    Picker("Account", selection: $item.account) {
                        Text("Work").tag("work")
                        Text("Personal").tag("personal")
                        if !store.iCloudTargets.isEmpty || item.account == ICloudCalendars.account {
                            Text("iCloud").tag(ICloudCalendars.account)
                        }
                    }
                }
            case .reminder:
                Picker("List", selection: $item.listID) {
                    Text("Default list").tag(String?.none)
                    ForEach(store.lists) { Text($0.title).tag(String?.some($0.id)) }
                }
            case .card:
                Picker("Board & list", selection: $item.listID) {
                    Text("Choose a list").tag(String?.none)
                    ForEach(store.boards) { board in
                        ForEach(board.lists ?? []) { Text("\(board.name) — \($0.name)").tag(String?.some($0.id)) }
                    }
                }
            }
        }
    }
}
