import SwiftUI

/// The right-click menu on an event.
struct EventMenu: View {
    let event: Event
    @EnvironmentObject var store: Store
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let url = event.meetingURL {
            Button(event.meetingJoinLabel, systemImage: "video.fill") { openURL(url) }
            Button("Copy Meeting Link", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
            }
        }
        Button("Open", systemImage: "info.circle") { store.editor = .event(event) }
        if !event.isOOO {
            Button("Prep with Assistant", systemImage: "bubble.left.and.text.bubble.right") {
                store.showPanel(agent: true)
                AgentModel.shared.prep(event, store: store)
            }
        }
        InviteMenu(event: event)
        CopyButtons(event: event)
        HideButtons(event: event)
        IconMenu(title: event.summary ?? "")
        if !event.isReadOnly {
            // Moving makes an event timed, so all-day ones are changed in the editor.
            if event.allDay != true, let s = event.startDate, let e = event.endDate {
                Button("Move to Next Day", systemImage: "arrow.right") {
                    let cal = Calendar.current
                    Task { await store.move(event, start: cal.date(byAdding: .day, value: 1, to: s)!,
                                            end: cal.date(byAdding: .day, value: 1, to: e)!) }
                }
            }
            Divider()
            Button("Delete…", systemImage: "trash", role: .destructive) { store.pendingDelete = .event(event) }
        }
    }
}

/// The right-click menu on a reminder or card.
struct TaskMenu: View {
    let task: TaskItem
    @EnvironmentObject var store: Store

    var body: some View {
        Button(task.checked ? "Reopen" : "Mark Complete", systemImage: "checkmark") { Task { await store.toggle(task) } }
        Button("Open", systemImage: "info.circle") {
            switch task {
            case .reminder(let r): store.editor = .reminder(r)
            case .card(let c): store.editor = .card(c)
            }
        }
        if !task.done {
            Button("Auto-Schedule…", systemImage: "calendar.badge.clock") { store.editor = .plan(.task(task)) }
            Button("Find a Time…", systemImage: "clock") { store.editor = .findTime(task) }
        }
        let excluded = store.isUnplannable(title: task.title)
        Button(
            excluded ? "Allow in Auto-Planning" : "Exclude from Auto-Planning",
            systemImage: excluded ? "calendar.badge.plus" : "calendar.badge.minus"
        ) {
            store.setUnplannable(title: task.title, !excluded, withUndo: true)
        }
        IconMenu(title: task.title)
        if case .reminder(let r) = task, store.usingEventKit, r.recurrence != nil {
            Button("Stop Repeating", systemImage: "repeat") {
                Task { await store.stopRepeating(r) }
            }
        }
        if store.canReschedule(task) {
            Divider()
            Button("Due Today", systemImage: "sun.max") { push(0) }
            Button("Due Tomorrow", systemImage: "sunrise") { push(1) }
            Button("Due Next Week", systemImage: "calendar") { push(7) }
        }
        if case .card = task {
            Divider()
            Button("Archive…", systemImage: "archivebox", role: .destructive) { store.pendingDelete = .task(task) }
        } else if store.usingEventKit {
            Divider()
            Button("Delete…", systemImage: "trash", role: .destructive) { store.pendingDelete = .task(task) }
        }
    }

    private func push(_ days: Int) {
        Task { await store.push(task, daysFromToday: days) }
    }
}
