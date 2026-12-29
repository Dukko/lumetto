import SwiftUI

struct MirrorView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var entitlements = EntitlementStore.shared
    @Environment(\.dismiss) private var dismiss

    // Self-Hosted state
    @StateObject private var config = Box<MirrorConfig?>(nil)
    @StateObject private var direction = Box("personal_to_work")
    @StateObject private var enabled = Box(false)
    @StateObject private var daysAhead = Box(30)

    // Local-First state
    @StateObject private var localConfig = Box(LocalMirrorConfig())

    @StateObject private var message = Box<String?>(nil)
    @StateObject private var busy = Box(false)
    @StateObject private var confirmSync = Box(false)

    var body: some View {
        if !entitlements.has(.busyMirroring) {
            PaywallSheet(highlightedFeature: .busyMirroring)
        } else {
            SheetShell(title: "Privacy Shield (Busy Mirroring)") {
                Text("Copies events to another calendar as private “\(activeLabel)” blocks, with no titles, locations, or notes.")
                    .foregroundStyle(.secondary)
                if store.isLocalMode {
                    localFields
                } else {
                    selfHostedFields
                }
                if let message = message.value { Text(message).foregroundStyle(Color.brass) }
            } actions: {
                Button("Preview") { sync(dryRun: true) }.disabled(!ready)
                Button("Sync Now…") { confirmSync.value = true }.disabled(!ready)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).buttonStyle(.borderedProminent).disabled(!ready)
            }
            .task {
                if store.isLocalMode {
                    var cfg = store.loadLocalMirrorConfig()
                    let cals = store.writableCalendars
                    if cfg.sourceCalendarId.isEmpty, let first = cals.first { cfg.sourceCalendarId = first.id }
                    if cfg.destinationCalendarId.isEmpty, let second = cals.dropFirst().first { cfg.destinationCalendarId = second.id }
                    localConfig.value = cfg
                } else {
                    do { apply(try await store.mirrorConfig()) } catch { message.value = error.localizedDescription }
                }
            }
            .confirmationDialog("Add, change and remove Busy blocks now?", isPresented: $confirmSync.value) {
                Button("Sync Now") { sync(dryRun: false) }
            }
        }
    }

    @ViewBuilder private var localFields: some View {
        let cals = store.writableCalendars
        if cals.count < 2 {
            Text("Connect at least two writable calendars on this Mac to mirror Busy blocks between them.")
                .foregroundStyle(.secondary)
        } else {
            Picker("Source calendar", selection: $localConfig.value.sourceCalendarId) {
                ForEach(cals) { cal in
                    Text("\(cal.name) (\(cal.sourceTitle ?? cal.account))").tag(cal.id)
                }
            }
            Picker("Destination calendar", selection: $localConfig.value.destinationCalendarId) {
                ForEach(cals) { cal in
                    Text("\(cal.name) (\(cal.sourceTitle ?? cal.account))").tag(cal.id)
                }
            }
            Toggle("Mirror both directions", isOn: $localConfig.value.bidirectional)
            Toggle("Clip to work hours (9 AM – 4 PM weekdays)", isOn: $localConfig.value.clipToWorkHours)
            Picker("Look ahead", selection: $localConfig.value.daysAhead) {
                ForEach(dayChoices(including: localConfig.value.daysAhead), id: \.self) { days in
                    Text("\(days) days").tag(days)
                }
            }
            SheetField(label: "Block title", text: $localConfig.value.label)
            Toggle("Sync automatically in background", isOn: $localConfig.value.enabled)
        }
    }

    @ViewBuilder private var selfHostedFields: some View {
        Picker("Direction", selection: $direction.value) {
            Text("Personal → Work").tag("personal_to_work")
            Text("Work → Personal").tag("work_to_personal")
            Text("Both directions").tag("both")
        }
        Picker("Look ahead", selection: $daysAhead.value) {
            ForEach(dayChoices(including: daysAhead.value), id: \.self) { days in
                Text("\(days) days").tag(days)
            }
        }
        Toggle("Sync automatically", isOn: $enabled.value)
    }

    private var activeLabel: String {
        store.isLocalMode ? (localConfig.value.label.isEmpty ? "Busy" : localConfig.value.label) : (config.value?.label ?? "Busy")
    }

    private var ready: Bool {
        guard !busy.value else { return false }
        if store.isLocalMode {
            return !localConfig.value.sourceCalendarId.isEmpty
                && !localConfig.value.destinationCalendarId.isEmpty
                && localConfig.value.sourceCalendarId != localConfig.value.destinationCalendarId
        }
        return config.value != nil
    }

    private func dayChoices(including current: Int) -> [Int] {
        Set([14, 30, 60, max(1, min(60, current))]).sorted()
    }

    private func apply(_ new: MirrorConfig) {
        config.value = new
        direction.value = new.direction ?? "personal_to_work"
        enabled.value = new.enabled == true
        daysAhead.value = max(1, min(60, new.daysAhead ?? 14))
    }

    private func save() {
        if store.isLocalMode {
            store.saveLocalMirrorConfig(localConfig.value)
            message.value = "Saved"
            return
        }
        run {
            apply(try await store.saveMirror(direction: direction.value, enabled: enabled.value, daysAhead: daysAhead.value))
            return "Saved"
        }
    }

    private func sync(dryRun: Bool) {
        if store.isLocalMode {
            run {
                store.saveLocalMirrorConfig(localConfig.value)
                let (plan, errors) = try await store.runLocalMirror(config: localConfig.value, dryRun: dryRun)
                if !dryRun { await store.refresh(force: true) }
                let summary = "\(plan.toCreate.count) to add, \(plan.toUpdate.count) to change, \(plan.toDelete.count) to remove, \(plan.unchanged) unchanged"
                let problems = errors.isEmpty ? "" : " · \(errors.count) failed"
                return (dryRun ? "Preview: " : "Synced: ") + summary + problems
            }
            return
        }
        run {
            let result = try await store.mirrorSync(direction: direction.value, dryRun: dryRun, days: daysAhead.value)
            let problems = result.errors?.isEmpty == false ? " · \(result.errors!.count) failed" : ""
            return (dryRun ? "Preview: " : "Synced: ") + result.summary + problems
        }
    }

    private func run(_ work: @escaping @MainActor () async throws -> String) {
        busy.value = true
        Task {
            do { message.value = try await work() } catch { message.value = error.localizedDescription }
            busy.value = false
        }
    }
}

/// On a card: pick a free slot and set the card's due time on the timeline (no calendar event created).
struct TimeblockSection: View {
    let card: Card
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @StateObject private var slots = Box<[FreeSlot]?>(nil)
    @StateObject private var message = Box<String?>(nil)
    @StateObject private var booking = Box(false)

    var body: some View {
        Section("Schedule on timeline") {
            Button("Find Free Slots", action: find)
            if let message = message.value { Text(message).foregroundStyle(.secondary) }
            ForEach(slots.value ?? []) { slot in
                LabeledContent(slot.label) {
                    Button("Schedule") {
                        guard !booking.value else { return }
                        booking.value = true
                        Task {
                            if await store.book(slot, for: card) { dismiss() }
                            booking.value = false
                        }
                    }
                    .disabled(booking.value)
                }
            }
        }
    }

    private func find() {
        message.value = "Checking calendars…"
        Task {
            do {
                let found = try await store.freeSlots()
                slots.value = found
                message.value = found.isEmpty ? "No 60 minute openings in the next 5 workdays." : nil
            } catch {
                message.value = error.localizedDescription
            }
        }
    }
}
