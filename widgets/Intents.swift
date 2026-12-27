import AppIntents
import Foundation
import WidgetKit

/// The box on a task: completes it (or reopens it) without opening the app.
struct CheckOffIntent: AppIntent {
    static let title: LocalizedStringResource = "Check off task"
    static let isDiscoverable = false

    @Parameter(title: "Task") var id: String
    @Parameter(title: "Title") var name: String
    @Parameter(title: "List") var listID: String
    @Parameter(title: "Done") var done: Bool

    init() {}
    init(_ task: WidgetTask) {
        id = task.id
        name = task.title
        listID = task.filterKey
        done = !task.checked
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let card = id.hasPrefix("trello:")
        let raw = String(id.drop { $0 != ":" }.dropFirst())
        let eventKit = EventKitReminders()
        if card {
            try await sendOrKeep("/trello/cards/\(WidgetAPI.escape(raw))", ["dueComplete": done], card: raw)
        } else if eventKit.isAuthorized {
            try eventKit.setCompleted(id: raw, completed: done)
        } else {
            try await sendOrKeep("/reminders/\(WidgetAPI.escape(raw))", ["completed": done])
        }
        var checked = Checked.recent.filter { $0.id != id }
        if done { checked.append(Checked(id: id, title: name, card: card, listID: listID, at: .now)) }
        Shared.write(checked, .checked)
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

/// Sends a PATCH, or leaves it for the app to send when the server can be reached again.
private func sendOrKeep(_ path: String, _ body: [String: Any], card: String? = nil) async throws {
    // A newer choice replaces one still waiting here.
    let inbox = Shared.shareInbox
    let waiting = inbox.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) } ?? []
    for file in waiting {
        let found = (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        if found?["path"] as? String == path { try? FileManager.default.removeItem(at: file) }
    }
    do {
        _ = try await WidgetAPI.send("PATCH", path, body: body)
    } catch {
        // The same failures the app waits out. A PATCH is safe to send twice.
        let later = error is URLError || error is NeedsSignIn
            || [429, 502, 503, 504, 520, 521, 522, 523, 524, 530].contains((error as? Refused)?.status)
        guard later, let inbox else { throw error }
        let id = UUID().uuidString
        let change: [String: Any] = ["id": id, "method": "PATCH", "path": path, "body": body]
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: change).write(
            to: inbox.appendingPathComponent(id + ".json"),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        if let card, let done = body["dueComplete"] as? Bool { markSaved(card, done: done) }
    }
}

/// Keeps the saved overview in step, so an offline widget doesn't show the card as it was.
private func markSaved(_ id: String, done: Bool) {
    guard let url = Shared.url(.overview), let raw = try? Data(contentsOf: url),
          var overview = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
          var trello = overview["trello"] as? [String: Any], var cards = trello["cards"] as? [[String: Any]],
          let i = cards.firstIndex(where: { $0["id"] as? String == id }) else { return }
    let saved = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate]
    cards[i]["dueComplete"] = done
    trello["cards"] = cards
    overview["trello"] = trello
    guard let data = try? JSONSerialization.data(withJSONObject: overview) else { return }
    Shared.write(data, .overview)
    // Still as old as what the server last said.
    if let saved { try? FileManager.default.setAttributes([.modificationDate: saved], ofItemAtPath: url.path) }
}

/// One reminder list or Trello board, for "Edit Widget" on the Tasks widget.
struct TaskSource: AppEntity {
    var id: String
    var name: String
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "List or board"
    static let defaultQuery = TaskSourceQuery()
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct TaskSourceQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [TaskSource] {
        await all().filter { identifiers.contains($0.id) }
    }
    func suggestedEntities() async throws -> [TaskSource] { await all() }

    @MainActor
    private func all() async -> [TaskSource] {
        let overview = Shared.read(Overview.self, .overview)
        let lists = await EventKitReminders().fetch()?.lists ?? overview?.reminders?.lists ?? []
        return lists.map { TaskSource(id: "rem:" + $0.id, name: $0.title) }
            + (overview?.trello?.boards ?? []).map { TaskSource(id: "board:" + $0.id, name: $0.name) }
    }
}

struct TasksSettings: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Tasks"
    static let description = IntentDescription("Show one list or board, or all of them.")

    @Parameter(title: "List or board") var source: TaskSource?
}
