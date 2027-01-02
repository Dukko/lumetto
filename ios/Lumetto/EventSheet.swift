import SwiftUI

struct EventFields: View {
    @Binding var draft: EventDraft
    let ooo: Bool
    let isNew: Bool
    @EnvironmentObject var store: Store

    var body: some View {
        Section {
            TextField("Title", text: $draft.title)
            if !ooo { TextField("Location", text: $draft.location) }
            if store.isLocalMode {
                if isNew && !store.writableCalendars.isEmpty {
                    Picker("Calendar", selection: $draft.calendarID) {
                        ForEach(store.writableCalendars) { cal in
                            Text("\(cal.name) (\(cal.sourceTitle ?? cal.account.capitalized))").tag(cal.id)
                        }
                    }
                    .onAppear {
                        if draft.calendarID.isEmpty, let first = store.writableCalendars.first {
                            draft.calendarID = first.id
                            draft.account = first.account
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
        }
        Section {
            Toggle("All day", isOn: $draft.wholeDay)
            DatePicker("Start", selection: $draft.movingStart, displayedComponents: draft.allDay ? .date : [.date, .hourAndMinute])
            DatePicker(draft.allDay ? "Last day" : "End", selection: $draft.end,
                       displayedComponents: draft.allDay ? .date : [.date, .hourAndMinute])
        }
        Section {
            if ooo {
                Picker("Auto-decline", selection: $draft.declineMode) {
                    ForEach(declineModes, id: \.0) { Text($0.1).tag($0.0) }
                }
                TextField("Decline message", text: $draft.declineMessage, axis: .vertical)
            } else {
                TextField("Notes", text: $draft.notes, axis: .vertical).lineLimit(3...8)
            }
        }
    }
}

/// Reusable event inspection sections used in both EventSheet and iPad inline Inspector.
struct EventDetailSections: View {
    let event: Event
    var copyTarget: Event? = nil
    var onDismiss: () -> Void = {}
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @Environment(\.openURL) private var openURL
    @State private var saving = false
    @State private var copiedLink = false
    @State private var confirmDelete = false

    private var current: Event { store.find(event) ?? event }

    var body: some View {
        let event = current
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    AccountBadgePill(event: event)
                    if let s = event.startDate, let e = event.endDate, event.allDay != true {
                        let mins = max(15, Int((e.timeIntervalSince(s) / 60).rounded()))
                        Text(EventResizeMath.durationLabel(minutes: mins))
                            .font(.caption.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                Text(event.summary ?? "Untitled").font(.title2.bold())
                Label(when(event), systemImage: "clock").foregroundStyle(.secondary)
            }
            if let url = event.meetingURL {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            openURL(url)
                        } label: {
                            Label(event.meetingJoinLabel, systemImage: "video.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 36)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.brass)

                        Button {
                            UIPasteboard.general.string = url.absoluteString
                            mobile.ticks += 1
                            copiedLink = true
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(1500))
                                copiedLink = false
                            }
                        } label: {
                            Label(copiedLink ? "Copied" : "Copy", systemImage: copiedLink ? "checkmark" : "doc.on.doc")
                                .font(.subheadline)
                                .frame(minHeight: 36)
                        }
                        .buttonStyle(.bordered)
                    }
                    if let host = url.host, !host.isEmpty {
                        Text(host)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.vertical, 2)
            }
            if let location = event.location, !location.isEmpty, !location.hasPrefix("http") {
                Button(location, systemImage: "mappin.and.ellipse") {
                    var maps = URLComponents(string: "https://maps.apple.com/")!
                    maps.queryItems = [URLQueryItem(name: "q", value: location)]
                    if let url = maps.url { openURL(url) }
                }
                .frame(minHeight: 44, alignment: .leading)
            }
        }
        InviteSection(event: event)
        if let block = store.timeblock(for: event) {
            LinkedItemSection(block: block, open: { mobile.route = .card($0) }, markDone: {
                mobile.ticks += 1
                Task { _ = await store.complete(block) }
            })
        }
        if event.isReadOnly {
            Section { Text("This calendar is read-only.").foregroundStyle(.secondary) }
        } else if event.allDay != true {
            Section("Shift time") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        adjustChip("−15m", start: -15, end: -15)
                        adjustChip("+15m", start: 15, end: 15)
                        adjustChip("+1h", start: 60, end: 60)
                        adjustChip("+1d", start: 1440, end: 1440)
                        EventDurationMenu(event: event)
                            .buttonStyle(.bordered)
                            .frame(minHeight: 44)
                            .disabled(saving)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        if let text = event.description, !text.isEmpty {
            Section("Notes") {
                Text(text.replacingOccurrences(of: #"<br\s*/?>|</p>"#, with: "\n", options: .regularExpression)
                    .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression))
                    .font(.callout).textSelection(.enabled)
            }
        }
        if !event.isOOO {
            Section {
                Button {
                    AgentModel.shared.day = mobile.day
                    mobile.route = .agent
                    AgentModel.shared.prep(event, store: store)
                } label: {
                    HStack {
                        Label("Prep with Assistant", systemImage: "bubble.left.and.text.bubble.right")
                        Spacer()
                        ProBadge(feature: .aiAssistant)
                    }
                    .frame(minHeight: 44)
                }
            }
            NotesSection(itemKey: "event:\(event.account ?? "personal"):\(event.id)", title: event.summary ?? "", date: event.startDate,
                         account: event.account ?? "personal")
                .id(event.key)
        }
        // Secondary utility actions consolidated cleanly into a quiet footer group.
        Section {
            IconRow(title: event.summary ?? "")
            CopyButtons(event: event, done: onDismiss)
            HideButtons(event: copyTarget ?? event, copy: event, done: onDismiss)
            if !event.isReadOnly {
                Button("Delete event", systemImage: "trash", role: .destructive) { confirmDelete = true }
            }
        } header: {
            Text("More")
        } footer: {
            Text(store.isHidden(copyTarget ?? event) ? "Hidden from Lumetto. It is still on your calendar."
                 : "Hiding only takes it off Lumetto. Nothing is deleted.")
        }
        .confirmationDialog(
            event.isInSeries ? "Delete recurring event “\(event.summary ?? "event")”?" : "Delete “\(event.summary ?? "event")”?",
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            if event.isInSeries {
                Button("Delete This Event", role: .destructive) {
                    Task { if await store.deleteEvent(event, scope: .thisEvent) { onDismiss() } }
                }
                Button("Delete Entire Series", role: .destructive) {
                    Task { if await store.deleteEvent(event, scope: .allEvents) { onDismiss() } }
                }
            } else {
                Button("Delete", role: .destructive) {
                    Task { if await store.deleteEvent(event, scope: .thisEvent) { onDismiss() } }
                }
            }
        }
    }

    private func adjustChip(_ label: String, start: Int, end: Int) -> some View {
        Button(label) {
            guard let s = current.startDate, let e = current.endDate else { return }
            func moved(_ date: Date, _ by: Int) -> Date {
                Calendar.current.date(byAdding: DateComponents(day: by / 1440, minute: by % 1440), to: date)!
            }
            let newStart = moved(s, start), newEnd = moved(e, end)
            guard newEnd > newStart else { return }
            saving = true
            Task { await store.move(current, start: newStart, end: newEnd); saving = false }
        }
        .buttonStyle(.bordered)
        .frame(minHeight: 44)
        .disabled(saving)
    }

    private func when(_ event: Event) -> String {
        guard let s = event.startDate, let e = event.endDate else { return "" }
        let day = s.formatted(.dateTime.weekday(.wide).month().day())
        if event.allDay == true { return "\(day) · All day" }
        return "\(day) · \(s.clock) – \(e.clock)"
    }
}

/// What you need at a glance, one-tap time changes, then the full editor.
struct EventSheet: View {
    let event: Event
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var draft = EventDraft()
    @State private var confirmDelete = false
    @State private var saving = false
    @State private var asking = false

    private var dirty: Bool {
        editing && !NSDictionary(dictionary: draft.body(ooo: current.isOOO))
            .isEqual(to: EventDraft(current).body(ooo: current.isOOO))
    }

    /// Which calendar's copy of a meeting is being looked at.
    @State private var copy = 0

    private var chosen: Event { event.copies?[copy] ?? event }
    /// The freshest copy, so the times follow the quick buttons.
    private var current: Event { store.find(chosen) ?? chosen }

    var body: some View {
        let event = current
        NavigationStack {
            Form {
                if editing {
                    EventFields(draft: $draft, ooo: event.isOOO, isNew: false)
                    Section { Button("Delete event", role: .destructive) { confirmDelete = true } }
                } else {
                    if let copies = self.event.copies {
                        Picker("Appears in \(copies.count) calendars", selection: $copy) {
                            ForEach(copies.indices, id: \.self) { i in
                                Text(copies[i].calendarName ?? copies[i].account ?? "Calendar").tag(i)
                            }
                        }
                    }
                    EventDetailSections(event: event, copyTarget: self.event, onDismiss: { dismiss() })
                }
            }
            .navigationTitle(editing ? "Edit" : "Event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) {
                        if dirty { asking = true } else if editing { editing = false } else { dismiss() }
                    }
                }
                if !event.isReadOnly {
                    ToolbarItem(placement: .confirmationAction) {
                        if editing {
                            Button(role: .confirm, action: save).disabled(saving)
                        } else {
                            Button("Edit") { draft = EventDraft(event); editing = true }
                        }
                    }
                }
            }
            .confirmationDialog(
                event.isInSeries ? "Delete recurring event “\(event.summary ?? "event")”?" : "Delete “\(event.summary ?? "event")”?",
                isPresented: $confirmDelete,
                titleVisibility: .visible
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
        .guardsEdits(dirty, asking: $asking) { editing = false }
        .presentationDetents(editing ? [.large] : [.medium, .large])
    }

    private func save() {
        saving = true
        Task {
            if await store.write("PATCH", store.eventPath(current), draft.body(ooo: current.isOOO), success: "Event updated") { dismiss() }
            saving = false
        }
    }
}
