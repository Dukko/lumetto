// One change made without a connection: what it sends, how it shows on screen meanwhile, and the
// rules for queueing and retrying it. The sending itself is the Store's, in Outbox.swift.
import Foundation

/// One change still waiting for the server.
public struct PendingChange: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var method: String
    public var path: String
    public var body: Data?
    /// What it does, for the list of waiting changes.
    public var title = ""
    /// The stand-in id of what this creates, until the server names it.
    public var tempID: String?
    /// Why the server refused it. It then stays put until sent again or discarded.
    public var problem: String?

    public static let tempPrefix = "offline-tmp-"

    public var fields: [String: Any] {
        body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }
    /// The path without its leading slash, unescaped.
    public var parts: [String] { path.split(separator: "/").map { $0.removingPercentEncoding ?? String($0) } }
    private var text: String { path + " " + (body.map { String(decoding: $0, as: UTF8.self) } ?? "") }
    public func mentions(_ id: String) -> Bool { text.contains(id) }
    /// It changes something that doesn't exist on the server yet.
    public var isWaiting: Bool { text.contains(Self.tempPrefix) }

    public var creates: Bool { method == "POST" && ["/trello/cards", "/calendar/events", "/timeblocks"].contains(path) }
    /// The id of what this deletes or archives.
    public var removes: String? {
        if method == "DELETE" && parts.first == "calendar" { return parts.last }
        if method == "PATCH" && parts.count == 3 && parts[0] == "trello" && fields["closed"] as? Bool == true { return parts[2] }
        return nil
    }

    public mutating func rename(_ old: String, to new: String) {
        path = path.replacingOccurrences(of: old, with: new)
        body = body.map { Data(String(decoding: $0, as: UTF8.self).replacingOccurrences(of: old, with: new).utf8) }
    }

    /// Whether a change to this path can wait for a connection.
    public static func canWait(_ path: String) -> Bool {
        path.hasPrefix("/trello/") || path.hasPrefix("/calendar/events") || path.hasPrefix("/timeblocks")
    }

    /// Whether a failed request should be tried again later. A create that may have reached the
    /// server is not, since sending it twice would make two.
    public static func isWorthRetrying(_ error: Error, method: String) -> Bool {
        let repeatable = method != "POST"
        if error is NeedsSignIn { return true }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                 .dataNotAllowed, .internationalRoamingOff, .secureConnectionFailed: return true
            case .timedOut, .networkConnectionLost: return repeatable
            default: return false
            }
        }
        switch (error as? ServerError)?.status {
        case 429, 521, 523, 530: return true  // Cloudflare couldn't reach the server at all
        case 502, 503, 504, 520, 522, 524: return repeatable
        default: return false
        }
    }

    // MARK: The queue

    /// Adds a change behind the others. Deleting something the server never heard of just forgets it,
    /// with everything else that was waiting on it.
    public static func queue(_ change: PendingChange, into pending: inout [PendingChange], sending: UUID?) {
        if let gone = change.removes, gone.hasPrefix(tempPrefix),
           pending.contains(where: { $0.tempID == gone && $0.id != sending }) {
            pending.removeAll { $0.tempID == gone || $0.mentions(gone) }
            return
        }
        pending.append(change)
    }

    /// The oldest change that can go now: not refused, and not waiting for the server to name something.
    public static func nextSendable(in pending: [PendingChange]) -> PendingChange? {
        pending.first { $0.problem == nil && !$0.isWaiting }
    }

    public enum Failure: Equatable, Sendable {
        /// Deleting what is already gone.
        case done
        /// Stays first in line. Nothing behind it is sent until it goes.
        case retry(needsSignIn: Bool)
        /// Stays put, with this to show, until sent again or discarded.
        case refused(String)
    }

    /// What to do when sending this change threw `error`.
    public func failure(_ error: Error) -> Failure {
        if method == "DELETE", [404, 410].contains((error as? ServerError)?.status) { return .done }
        if Self.isWorthRetrying(error, method: method) { return .retry(needsSignIn: error is NeedsSignIn) }
        return .refused(method == "POST" && error is URLError
            ? "The connection dropped, so it may already be saved. Check before sending it again."
            : error.localizedDescription)
    }

    /// What the list of waiting changes calls this one. The names are of the card or event it
    /// changes, for when the change itself doesn't say.
    public func title(card: String?, event: String?) -> String {
        let p = parts, f = fields
        let name = (f["name"] ?? f["summary"] ?? f["cardName"] ?? f["title"]) as? String ?? card ?? event ?? "item"
        let verb = switch true {
        case p.first == "reminders": "New reminder"
        case p.count == 6 && p.last == "rsvp": "Reply to"
        case creates: p.first == "trello" ? "New card" : "New event"
        case removes != nil: p.first == "trello" ? "Archive" : "Delete"
        case f["dueComplete"] as? Bool == true, p.first == "timeblocks": "Complete"
        case f["dueComplete"] as? Bool == false: "Reopen"
        case p.count == 5 && p.first == "trello": "Checklist on"
        default: "Edit"
        }
        return "\(verb) “\(name)”"
    }

    // MARK: On screen

    /// Makes the change to what's on screen. Doing it twice is the same as once.
    public func apply(to data: inout Overview) {
        let p = parts, f = fields
        switch (method, p.first) {
        case ("POST", "trello") where p.count == 2:
            guard let tempID, data.trello?.cards?.contains(where: { $0.id == tempID }) == false else { return }
            var card = Card(id: tempID, name: f["name"] as? String, desc: f["desc"] as? String, due: f["due"] as? String)
            Self.place(&card, in: f["listId"] as? String, of: data)
            data.trello?.cards?.append(card)
        case ("PATCH", "trello") where p.count == 3:
            guard let i = data.trello?.cards?.firstIndex(where: { $0.id == p[2] }), var card = data.trello?.cards?[i] else { return }
            if f["closed"] as? Bool == true {
                data.trello?.cards?.remove(at: i)
                return
            }
            if let name = f["name"] as? String { card.name = name }
            if let desc = f["desc"] as? String { card.desc = desc }
            if f.keys.contains("due") { card.due = f["due"] as? String }
            if let done = f["dueComplete"] as? Bool { card.dueComplete = done }
            if let list = (f["listId"] ?? f["idList"]) as? String { Self.place(&card, in: list, of: data) }
            data.trello?.cards?[i] = card
        case ("PATCH", "trello") where p.count == 5:
            guard let i = data.trello?.cards?.firstIndex(where: { $0.id == p[2] }), var card = data.trello?.cards?[i],
                  var lists = card.checklists, let done = f["complete"] as? Bool else { return }
            for l in lists.indices {
                if let n = lists[l].items?.firstIndex(where: { $0.id == p[4] }) { lists[l].items?[n].complete = done }
            }
            card.checklists = lists
            card.checkDone = lists.flatMap { $0.items ?? [] }.filter { $0.complete == true }.count
            data.trello?.cards?[i] = card
        case ("POST", "reminders") where p.count == 1:
            // Only the share sheet queues these: a reminder it couldn't send or save itself.
            let id = tempID ?? Self.tempPrefix + self.id.uuidString
            guard data.reminders?.items?.contains(where: { $0.id == id }) == false else { return }
            data.reminders?.items?.append(Reminder(id: id, title: f["title"] as? String, notes: f["notes"] as? String,
                                                   due: f["due"] as? String, allDay: f["allDay"] as? Bool))
        case ("POST", "calendar") where p.count == 6 && p[5] == "rsvp":
            guard let i = data.calendar?.events?.firstIndex(where: { isEvent($0, p) }) else { return }
            data.calendar?.events?[i].myResponse = f["response"] as? String
        case ("POST", "calendar") where p.count == 2, ("POST", "timeblocks") where p.count == 1:
            guard let tempID, data.calendar?.events?.contains(where: { $0.id == tempID }) == false else { return }
            var event = Event(id: tempID, account: f["account"] as? String ?? "personal",
                              calendarId: f["calendarId"] as? String ?? "primary")
            Self.fill(&event, from: f)
            data.calendar?.events?.append(event)
        case ("PATCH", "calendar") where p.count == 5:
            guard let i = data.calendar?.events?.firstIndex(where: { isEvent($0, p) }),
                  var event = data.calendar?.events?[i] else { return }
            Self.fill(&event, from: f)
            data.calendar?.events?[i] = event
        case ("DELETE", "calendar") where p.count == 5:
            data.calendar?.events?.removeAll { isEvent($0, p) }
        case ("POST", "timeblocks") where p.count == 3:
            guard let block = data.timeblocks?.first(where: { $0.eventKey == p[1] }),
                  let i = data.trello?.cards?.firstIndex(where: { $0.id == block.cardId }) else { return }
            data.trello?.cards?[i].dueComplete = true
        default:
            break
        }
    }

    /// Whether this is the event a "/calendar/events/account/calendar/id" path points at.
    private func isEvent(_ e: Event, _ p: [String]) -> Bool {
        e.id == p[4] && e.account == p[2] && (e.calendarId ?? "primary") == p[3]
    }

    private static func place(_ card: inout Card, in listID: String?, of data: Overview) {
        card.listId = listID
        for board in data.trello?.boards ?? [] {
            if let list = board.lists?.first(where: { $0.id == listID }) {
                card.listName = list.name
                card.boardId = board.id
                card.boardName = board.name
            }
        }
    }

    private static func fill(_ event: inout Event, from f: [String: Any]) {
        if let v = f["summary"] as? String { event.summary = v }
        if let v = f["location"] as? String { event.location = v }
        if let v = f["description"] as? String { event.description = v }
        if let v = f["start"] as? String { event.start = v }
        if let v = f["end"] as? String { event.end = v }
        if let v = f["allDay"] as? Bool { event.allDay = v }
        if let v = f["eventType"] as? String { event.eventType = v }
        // Out of Office is sent with its last day, and shown with the day after it like the rest.
        if event.isOOO && event.allDay == true, let end = f["end"] as? String,
           let last = DateParser.day.date(from: String(end.prefix(10))),
           let after = Calendar.current.date(byAdding: .day, value: 1, to: last) {
            event.end = DateParser.day.string(from: after)
        }
    }

    // MARK: On disk

    private static var support: URL {
        var folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #if os(macOS)
        folder.appendPathComponent("app.lumetto.client")
        #endif
        return folder
    }
    private static var file: URL { support.appendingPathComponent("outbox.json") }

    public static func load() -> [PendingChange] {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([PendingChange].self, from: $0) } ?? []
    }
    public static func save(_ changes: [PendingChange]) {
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try? JSONEncoder().encode(changes).write(to: file, options: .atomic)
    }

    /// What the share sheet and the widgets left because they couldn't send it.
    private static var shareInbox: URL? { Shared.shareInbox }
    public static func shared() -> [(file: URL, change: PendingChange)] {
        guard let folder = shareInbox,
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        return files.filter { $0.pathExtension == "json" }.compactMap { file in
            guard let raw = try? Data(contentsOf: file),
                  let found = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
                  let method = found["method"] as? String, let path = found["path"] as? String,
                  let body = found["body"] as? [String: Any] else { return nil }
            var change = PendingChange(method: method, path: path, body: try? JSONSerialization.data(withJSONObject: body))
            if let id = (found["id"] as? String).flatMap(UUID.init) { change.id = id }
            return (file, change)
        }
    }
    public static func emptyShareInbox() {
        if let folder = shareInbox { try? FileManager.default.removeItem(at: folder) }
    }
    public init(id: UUID = UUID(), method: String, path: String, body: Data? = nil, title: String = "", tempID: String? = nil, problem: String? = nil) {
        self.id = id
        self.method = method
        self.path = path
        self.body = body
        self.title = title
        self.tempID = tempID
        self.problem = problem
    }
}
