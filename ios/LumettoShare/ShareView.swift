import SwiftUI
import WidgetKit

/// Turns what was shared into a reminder or a Trello card.
struct ShareView: View {
    let items: [NSExtensionItem]
    let done: () -> Void
    let cancel: () -> Void

    private enum Kind: String, CaseIterable { case reminder = "Reminder", card = "Trello" }

    @State private var kind = Kind.reminder
    @State private var title = ""
    @State private var notes = ""
    @State private var reminderLists: [ReminderList] = []
    @State private var boards: [Board] = []
    @State private var reminderList = ""
    @State private var cardList = ""
    @State private var hasDue = false
    @State private var allDay = false
    @State private var due = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0,
                                                   of: .now.addingTimeInterval(86400))!
    @State private var saving = false
    @State private var failure: String?
    @State private var queued = false

    private let reminders = EventKitReminders()

    private var ready: Bool {
        !saving && !title.trimmingCharacters(in: .whitespaces).isEmpty && (kind == .reminder || !cardList.isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Type", selection: $kind) {
                    ForEach(Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                .listRowBackground(Color.clear)
                Section {
                    TextField("Title", text: $title, axis: .vertical).lineLimit(1...3)
                    TextField("Notes", text: $notes, axis: .vertical).lineLimit(1...6)
                }
                Section {
                    if kind == .reminder {
                        Picker("List", selection: $reminderList) {
                            Text("Default list").tag("")
                            ForEach(reminderLists) { Text($0.title).tag($0.id) }
                        }
                    } else if boards.isEmpty {
                        Text("Open Lumetto once to load your Trello lists.").foregroundStyle(.secondary)
                    } else {
                        Picker("List", selection: $cardList) {
                            Text("Choose a list").tag("")
                            ForEach(boards) { board in
                                ForEach(board.lists ?? []) { Text("\(board.name) — \($0.name)").tag($0.id) }
                            }
                        }
                    }
                    Toggle("Due date", isOn: $hasDue)
                    if hasDue {
                        if kind == .reminder { Toggle("All day", isOn: $allDay) }
                        DatePicker("Due", selection: $due,
                                   displayedComponents: kind == .reminder && allDay ? .date : [.date, .hourAndMinute])
                    }
                }
                if queued {
                    Text("Can't reach Lumetto. It will be sent when you next open the app.")
                        .foregroundStyle(.secondary)
                }
                if let failure {
                    Text(failure).foregroundStyle(.red)
                }
            }
            .navigationTitle("Add to Lumetto")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(role: .close, action: cancel) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : "Save") { Task { await save() } }.disabled(!ready)
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        let content = await SharedContent.load(from: items)
        (title, notes) = (content.title, content.notes)
        boards = ShareBox.boards
        cardList = ShareBox.lastCardList(in: boards)
        if await reminders.requestAccess() {
            reminderLists = await reminders.fetch()?.lists ?? []
        }
    }

    private func save() async {
        saving = true
        failure = nil
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            // Apple Reminders are saved on the phone itself, with or without a connection.
            if kind == .reminder && reminders.isAuthorized {
                _ = try reminders.create(title: name, listId: reminderList.isEmpty ? nil : reminderList,
                                         due: hasDue ? due : nil, allDay: allDay, notes: notes)
            } else {
                let card = kind == .card
                var body: [String: Any] = card ? ["name": name, "listId": cardList] : ["title": name]
                if !notes.isEmpty { body[card ? "desc" : "notes"] = notes }
                if hasDue {
                    body["due"] = due.ISO8601Format()
                    if !card { body["allDay"] = allDay }
                }
                let outcome = try await ShareBox.add(card ? "/trello/cards" : "/reminders", body)
                if card { ShareBox.remember(cardList: cardList) }
                if outcome == .queued {
                    queued = true
                    try? await Task.sleep(for: .seconds(2))
                }
            }
            WidgetCenter.shared.reloadAllTimelines()
            done()
        } catch {
            failure = error.localizedDescription
            saving = false
        }
    }
}
