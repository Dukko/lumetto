import SwiftUI

/// Busy mirroring between calendars (Local-First EventKit or Self-Hosted server).
/// Gated by Lumetto Pro (`busy_mirroring`).
struct MirrorSheet: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var entitlements = EntitlementStore.shared
    @Environment(\.dismiss) private var dismiss

    // Self-Hosted state
    @State private var config: MirrorConfig?
    @State private var direction = "personal_to_work"
    @State private var enabled = false
    @State private var daysAhead = 30

    // Local-First state
    @State private var localConfig = LocalMirrorConfig()

    @State private var message: String?
    @State private var busy = false
    @State private var confirmSync = false

    var body: some View {
        if !entitlements.has(.busyMirroring) {
            PaywallSheet(highlightedFeature: .busyMirroring)
        } else {
            NavigationStack {
                Form {
                    if store.isLocalMode {
                        localSections
                    } else {
                        selfHostedSections
                    }
                    Section {
                        Button("Preview changes", systemImage: "eye") { sync(dryRun: true) }
                        Button("Sync now", systemImage: "arrow.triangle.2.circlepath") { confirmSync = true }
                    } footer: {
                        if let message { Text(message) }
                    }
                    .disabled(!ready)
                }
                .disabled(busy)
                .navigationTitle("Busy mirroring")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
                .task {
                    if store.isLocalMode {
                        var cfg = store.loadLocalMirrorConfig()
                        let cals = store.writableCalendars
                        if cfg.sourceCalendarId.isEmpty, let first = cals.first { cfg.sourceCalendarId = first.id }
                        if cfg.destinationCalendarId.isEmpty, let second = cals.dropFirst().first { cfg.destinationCalendarId = second.id }
                        localConfig = cfg
                    } else {
                        do { apply(try await store.mirrorConfig()) } catch { message = error.localizedDescription }
                    }
                }
                .confirmationDialog("Add, change and remove Busy blocks now?", isPresented: $confirmSync, titleVisibility: .visible) {
                    Button("Sync now") { sync(dryRun: false) }
                }
            }
        }
    }

    @ViewBuilder private var localSections: some View {
        let cals = store.writableCalendars
        Section {
            if cals.count < 2 {
                Text("Connect at least two writable calendars on this device to mirror Busy blocks between them.")
                    .foregroundStyle(.secondary)
            } else {
                Picker("Source calendar", selection: $localConfig.sourceCalendarId) {
                    ForEach(cals) { cal in
                        Text("\(cal.name) (\(cal.sourceTitle ?? cal.account))").tag(cal.id)
                    }
                }
                Picker("Destination calendar", selection: $localConfig.destinationCalendarId) {
                    ForEach(cals) { cal in
                        Text("\(cal.name) (\(cal.sourceTitle ?? cal.account))").tag(cal.id)
                    }
                }
                Toggle("Mirror both directions", isOn: $localConfig.bidirectional)
                Toggle("Clip to work hours (9 AM – 4 PM)", isOn: $localConfig.clipToWorkHours)
                Picker("Look ahead", selection: $localConfig.daysAhead) {
                    ForEach(dayChoices(including: localConfig.daysAhead), id: \.self) { days in
                        Text("\(days) days").tag(days)
                    }
                }
                TextField("Block title", text: $localConfig.label)
                Toggle("Sync automatically", isOn: $localConfig.enabled)
                Button("Save settings", action: save)
            }
        } footer: {
            Text("Copies events to another calendar as private “\(localConfig.label.isEmpty ? "Busy" : localConfig.label)” blocks, with no titles, locations, or notes.")
        }
    }

    @ViewBuilder private var selfHostedSections: some View {
        Section {
            Picker("Direction", selection: $direction) {
                Text("Personal → Work").tag("personal_to_work")
                Text("Work → Personal").tag("work_to_personal")
                Text("Both directions").tag("both")
            }
            Picker("Look ahead", selection: $daysAhead) {
                ForEach(dayChoices(including: daysAhead), id: \.self) { days in
                    Text("\(days) days").tag(days)
                }
            }
            Toggle("Sync automatically", isOn: $enabled)
            Button("Save settings", action: save)
        } footer: {
            Text("Copies events to the other calendar as private “\(config?.label ?? "Busy")” blocks, with no titles, locations, or notes.")
        }
    }

    private var ready: Bool {
        guard !busy else { return false }
        if store.isLocalMode {
            return !localConfig.sourceCalendarId.isEmpty
                && !localConfig.destinationCalendarId.isEmpty
                && localConfig.sourceCalendarId != localConfig.destinationCalendarId
        }
        return config != nil
    }

    private func dayChoices(including current: Int) -> [Int] {
        Set([14, 30, 60, max(1, min(60, current))]).sorted()
    }

    private func apply(_ new: MirrorConfig) {
        config = new
        direction = new.direction ?? "personal_to_work"
        enabled = new.enabled == true
        daysAhead = max(1, min(60, new.daysAhead ?? 14))
    }

    private func save() {
        if store.isLocalMode {
            store.saveLocalMirrorConfig(localConfig)
            message = "Saved"
            return
        }
        run {
            apply(try await store.saveMirror(direction: direction, enabled: enabled, daysAhead: daysAhead))
            return "Saved"
        }
    }

    private func sync(dryRun: Bool) {
        if store.isLocalMode {
            run {
                store.saveLocalMirrorConfig(localConfig)
                let (plan, errors) = try await store.runLocalMirror(config: localConfig, dryRun: dryRun)
                if !dryRun { await store.refresh(force: true) }
                let summary = "\(plan.toCreate.count) to add, \(plan.toUpdate.count) to change, \(plan.toDelete.count) to remove, \(plan.unchanged) unchanged"
                let problems = errors.isEmpty ? "" : " · \(errors.count) failed"
                return (dryRun ? "Preview: " : "Synced: ") + summary + problems
            }
            return
        }
        run {
            let result = try await store.mirrorSync(direction: direction, dryRun: dryRun, days: daysAhead)
            let problems = result.errors?.isEmpty == false ? " · \(result.errors!.count) failed" : ""
            return (dryRun ? "Preview: " : "Synced: ") + result.summary + problems
        }
    }

    private func run(_ work: @escaping @MainActor () async throws -> String) {
        busy = true
        Task {
            do { message = try await work() } catch { message = error.localizedDescription }
            busy = false
        }
    }
}

/// On a card: pick a free slot and set the card's due time on the timeline (no calendar event created).
struct TimeblockSection: View {
    let card: Card
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var slots: [FreeSlot] = []
    @State private var message: String?
    @State private var working = false

    var body: some View {
        Section {
            Button("Find free time", systemImage: "calendar.badge.clock") {
                message = "Checking calendars…"
                run {
                    do {
                        slots = try await store.freeSlots()
                        message = slots.isEmpty ? "No 60 minute openings in the next 5 workdays." : nil
                    } catch {
                        message = error.localizedDescription
                    }
                }
            }
            ForEach(slots) { slot in
                LabeledContent(slot.label) {
                    Button("Schedule") { run { if await store.book(slot, for: card) { dismiss() } } }
                        .buttonStyle(.bordered)
                }
            }
        } header: {
            Text("Schedule on timeline")
        } footer: {
            if let message { Text(message) }
        }
        .disabled(working)
    }

    private func run(_ work: @escaping @MainActor () async -> Void) {
        working = true
        Task {
            await work()
            working = false
        }
    }
}

/// Native iOS 26 unified Search tab spanning 18 months of events, reminders, Trello cards, and Vault notes.
struct SearchTab: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.lumettoTheme) private var activeTheme
    @State private var query = ""
    @State private var scope: SearchScope = .all
    @State private var results = Store.UnifiedSearchResults()
    @State private var searching = false
    @State private var jumpDate = Date.now

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let _ = activeTheme
        NavigationStack {
            List {
                if trimmed.isEmpty {
                    Section("Jump to Date") {
                        DatePicker("Date", selection: $jumpDate, displayedComponents: .date)
                        HStack {
                            Button("Go to Date") {
                                mobile.select(jumpDate)
                                mobile.page = .today
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Color.brass)
                            Spacer()
                            Button("Today") {
                                mobile.select(.now)
                                mobile.page = .today
                            }
                        }
                    }
                    Section {
                        Text("Search across 18 months of events, reminders, Trello cards, and vault notes.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        Picker("Scope", selection: $scope) {
                            ForEach(SearchScope.allCases) { s in
                                Text(s.rawValue).tag(s)
                            }
                        }
                        .pickerStyle(.segmented)
                        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                        .listRowBackground(Color.clear)
                    }

                    if searching {
                        Section {
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.small)
                                Text("Searching past 6 months & next year…")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if !results.events.isEmpty {
                        Section("Events (\(results.events.count))") {
                            ForEach(results.events, id: \.key) { event in
                                Button {
                                    if let start = event.startDate { mobile.select(start) }
                                    mobile.route = .event(event)
                                } label: {
                                    HStack(spacing: 10) {
                                        Circle().fill(event.tint).frame(width: 8, height: 8)
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text(event.summary ?? "Untitled")
                                                    .foregroundStyle(Color.parchment)
                                                    .lineLimit(1)
                                                if event.meetingURL != nil {
                                                    Image(systemName: "video.fill")
                                                        .font(.caption2)
                                                        .foregroundStyle(Color.brass)
                                                }
                                            }
                                            Text(eventSubtitle(event))
                                                .font(.caption)
                                                .monospacedDigit()
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    let matchedTasks = results.reminders.map(TaskItem.reminder) + results.cards.map(TaskItem.card)
                    if !matchedTasks.isEmpty {
                        Section("Tasks (\(matchedTasks.count))") {
                            ForEach(matchedTasks) { task in
                                Button {
                                    mobile.route = Route(task)
                                } label: {
                                    HStack(spacing: 10) {
                                        Circle().fill(task.tint).frame(width: 8, height: 8)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(task.title)
                                                .foregroundStyle(Color.parchment)
                                                .strikethrough(task.done)
                                                .lineLimit(1)
                                            Text(task.dueLabel.map { "\($0) · \(task.context)" } ?? task.context)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if !results.notes.isEmpty {
                        Section("Notes (\(results.notes.count))") {
                            ForEach(results.notes) { note in
                                NavigationLink {
                                    NoteReader(path: note.relPath)
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(note.title ?? note.relPath)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(Color.parchment)
                                            .lineLimit(1)
                                        let meta = [note.folder, note.date].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                                        if !meta.isEmpty {
                                            Text(meta)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        if let snippet = note.snippet, !snippet.isEmpty {
                                            Text(snippet)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(2)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: horizontalSizeClass == .regular ? 720 : .infinity)
            .frame(maxWidth: .infinity)
            .background(Color.canvas)
            .canvasBackground()
            .navigationTitle("Search")
            .searchable(text: $query, prompt: "Events, tasks, notes…")
            .overlay {
                if !trimmed.isEmpty && !searching && results.isEmpty {
                    ContentUnavailableView.search(text: trimmed)
                }
            }
            .task(id: "\(query)|\(scope.rawValue)") {
                let q = trimmed
                guard !q.isEmpty else {
                    results = Store.UnifiedSearchResults()
                    searching = false
                    return
                }
                results = store.quickLocalSearch(query: q, scope: scope)
                searching = true
                do {
                    try await Task.sleep(for: .milliseconds(250))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                let full = await store.unifiedSearch(query: q, scope: scope)
                guard !Task.isCancelled else { return }
                results = full
                searching = false
            }
        }
    }

    private func eventSubtitle(_ event: Event) -> String {
        var parts: [String] = []
        if let start = event.startDate {
            parts.append(
                event.allDay == true
                    ? start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
                    : start.formatted(date: .abbreviated, time: .shortened)
            )
        }
        if let loc = event.location, !loc.isEmpty, event.meetingURL?.absoluteString != loc {
            parts.append(loc)
        } else if let calName = event.calendarName, !calName.isEmpty {
            parts.append(calName)
        }
        return parts.joined(separator: " · ")
    }
}
