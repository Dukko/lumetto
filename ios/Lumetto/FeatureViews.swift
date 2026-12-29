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
