// Everything a widget draws, loaded once per timeline: the server's overview (the app's saved copy
// when it can't be reached), reminders and iCloud events straight from EventKit, filtered by the
// same choices as the app.
import EventKit
import Foundation

struct NeedsSignIn: Error {}
struct Refused: Error { var status: Int }

private final class WidgetRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(Credentials.strippedCrossOriginRedirect(request, originalHost: task.originalRequest?.url?.host))
    }
}

/// The server, with the sign-in the app shared. Widgets never sign in themselves.
enum WidgetAPI {
    private static let redirectDelegate = WidgetRedirectDelegate()
    private static let urlSession = URLSession(configuration: .ephemeral, delegate: redirectDelegate, delegateQueue: nil)

    static func send(_ method: String, _ path: String, query: [String: String] = [:], body: [String: Any]? = nil) async throws -> Data {
        let saved = SessionStore.shared.load()
        guard saved.hasServerAuth else { throw NeedsSignIn() }
        let server = saved.serverURL
        var parts = URLComponents(url: server, resolvingAgainstBaseURL: false)!
        parts.percentEncodedPath = "/api/v1" + path
        if !query.isEmpty { parts.percentEncodedQuery = query.map { "\($0.key)=\(escape($0.value))" }.joined(separator: "&") }
        var request = URLRequest(url: parts.url!, timeoutInterval: 12)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        saved.sign(&request)
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await urlSession.data(for: request)
        let http = response as! HTTPURLResponse
        // Cloudflare Access answers an unsigned request by redirecting to its login page.
        if Shared.isSignedOut(http, data, server: server) { throw NeedsSignIn() }
        guard (200..<300).contains(http.statusCode) else { throw Refused(status: http.statusCode) }
        return data
    }

    static func escape(_ part: String) -> String {
        part.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-_.~")))!
    }
}

/// A task checked off from a widget, kept a moment so it can be shown struck through.
struct Checked: Codable, Equatable {
    var id: String
    var title: String
    var card: Bool
    var listID: String?
    var at: Date

    static let lingers: TimeInterval = 60

    static var recent: [Checked] {
        (Shared.read([Checked].self, .checked) ?? []).filter { Date.now.timeIntervalSince($0.at) < lingers }
    }
}

struct WidgetTask: Identifiable, Equatable {
    /// `TaskItem.id`.
    var id: String
    var title: String
    /// Drawn as a square. Reminders are circles.
    var card: Bool
    var due: Date
    var allDay: Bool
    /// Reminder list or Trello board.
    var source: String
    /// "rem:<list>" or "board:<board>", for the widget's own filter.
    var filterKey: String
    var colorHex: String?
    var progress: (done: Int, total: Int)?
    var checkedAt: Date?
    var checked: Bool { checkedAt != nil }
    /// A task with a day and no time counts as 5 PM when ordering.
    var order: Date { allDay ? Calendar.current.date(bySettingHour: 17, minute: 0, second: 0, of: due) ?? due : due }

    static func == (a: WidgetTask, b: WidgetTask) -> Bool { a.id == b.id && a.checked == b.checked && a.title == b.title && a.due == b.due }

    func overdue(at now: Date) -> Bool { due < Calendar.current.startOfDay(for: now) }
}

struct WidgetEvent: Identifiable, Equatable {
    var id: String
    var title: String
    var start: Date
    var end: Date
    var allDay: Bool
    var ooo: Bool
    /// "Work", "Personal" or the iCloud calendar's name. Written out, so nothing depends on color.
    var account: String
    var work: Bool
    var colorHex: String?
    var place: String
    var join: URL?
    var physicalPlace: String? = nil

    var shortPhysicalPlace: String? {
        guard let physicalPlace else { return nil }
        let head = physicalPlace.split(separator: ",", maxSplits: 1).first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        let value = head.isEmpty ? physicalPlace : head
        return value.isEmpty ? nil : value
    }

    /// "Room 214", or the video service.
    var where_: String {
        if let host = join?.host() {
            return host.contains("zoom") ? "Zoom" : host.contains("meet") ? "Meet" : "Teams"
        }
        if let shortPhysicalPlace { return shortPhysicalPlace }
        return place.hasPrefix("http") ? "" : String(place.prefix { $0 != "," })
    }
}

struct Snapshot: Equatable {
    var events: [WidgetEvent] = []
    var tasks: [WidgetTask] = []
    var signedOut = false
    /// When the data was saved, if the server couldn't be reached.
    var savedAt: Date?
    /// The server couldn't be reached and nothing was saved, so no events doesn't mean a free day.
    var unreachable = false
    var showTitlesWhenLocked = false

    /// Shown only for a copy over 3 hours old.
    func staleSince(_ now: Date) -> Date? { savedAt.flatMap { now.timeIntervalSince($0) > 3 * 3600 ? $0 : nil } }

    func events(on day: Date) -> [WidgetEvent] {
        let start = Calendar.current.startOfDay(for: day)
        let end = Calendar.current.date(byAdding: .day, value: 1, to: start)!
        return events.filter { $0.start < end && $0.end > start }
            .sorted { ($0.allDay ? 0 : 1, $0.start, $0.title) < ($1.allDay ? 0 : 1, $1.start, $1.title) }
    }

    /// Overdue (latest first), then today by time, then what was just checked off.
    func due(at now: Date, filter: String? = nil) -> [WidgetTask] {
        let today = Calendar.current.startOfDay(for: now)
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: today)!
        let found = tasks.filter { t in
            t.due < tomorrow && (filter == nil || t.filterKey == filter)
                && t.checkedAt.map { now.timeIntervalSince($0) < Checked.lingers } ?? true
        }
        return found.filter { !$0.checked && $0.due < today }.sorted { ($1.due, $0.title) < ($0.due, $1.title) }
            + found.filter { !$0.checked && $0.due >= today }.sorted { ($0.order, $0.title) < ($1.order, $1.title) }
            + found.filter(\.checked)
    }
}

extension Snapshot {
    @MainActor
    static func load(now: Date = .now) async -> Snapshot {
        var out = Snapshot()
        let prefs = Shared.read(Shared.Prefs.self, .prefs) ?? Shared.Prefs()
        out.showTitlesWhenLocked = prefs.showsTitlesWhenLocked
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let from = cal.date(byAdding: .day, value: -1, to: today)!, to = cal.date(byAdding: .day, value: 8, to: today)!

        async let icloudTask: [Event] = prefs.useICloud ? ICloudCalendars().fetch(from: from, to: to).events : []
        async let localRemTask: RemindersData? = EventKitReminders().fetch(includeCompleted: false)

        var overview: Overview?
        do {
            let raw = try await WidgetAPI.send("GET", "/overview", query: ["allCalendars": "1", "days": "7",
                                                                           "start": from.ISO8601Format(), "end": to.ISO8601Format()])
            overview = try JSONDecoder().decode(Overview.self, from: raw)
            Shared.write(raw, .overview)
        } catch is NeedsSignIn {
            out.signedOut = true
            return out
        } catch {
            if let url = Shared.url(.overview), let raw = try? Data(contentsOf: url) {
                overview = try? JSONDecoder().decode(Overview.self, from: raw)
                out.savedAt = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            }
            out.unreachable = overview == nil
        }

        var events = overview?.calendar?.events ?? []
        if prefs.useICloud { events += await icloudTask }
        let hidden = Set(prefs.hiddenEvents ?? [])
        // Filtered before collapsing, so a copy on a switched-off calendar doesn't stand for the rest.
        events = events.filter { e in
            !e.isDeclined && (e.account == ICloudCalendars.account ? prefs.useICloud : !prefs.hidden.contains(e.account == "work" ? "work" : "personal"))
                && prefs.isShown(Shared.Prefs.calendarKey(e.account, e.calendarId)) && !e.isHidden(in: hidden)
        }
        out.events = Event.collapsed(events).compactMap { e in
            let icloud = e.account == ICloudCalendars.account
            guard !e.isWorkLocation,
                  let start = e.startDate, let end = e.endDate else { return nil }
            let key = "\(e.account ?? "personal")/\(e.calendarId ?? "primary")"
            return WidgetEvent(id: e.key, title: e.summary ?? "Untitled", start: start, end: end, allDay: e.allDay == true,
                               ooo: e.isOOO, account: icloud ? (e.calendarName ?? "iCloud") : e.account == "work" ? "Work" : "Personal",
                               work: e.account == "work", colorHex: prefs.calendarColors[key] ?? e.color ?? prefs.originalColors[key],
                               place: e.location ?? "", join: e.meetingURL, physicalPlace: e.physicalLocation)
        }

        var reminders = overview?.reminders?.items ?? []
        var lists = overview?.reminders?.lists ?? []
        if let local = await localRemTask {
            reminders = local.items ?? []
            lists = local.lists ?? []
        }
        let listColors = Dictionary(lists.compactMap { l in l.color.map { (l.id, $0) } }, uniquingKeysWith: { a, _ in a })
        if !prefs.hidden.contains("reminders") {
            out.tasks += reminders.compactMap { r in
                guard r.completed != true, prefs.isShown("rem:" + (r.listId ?? "")), let due = DateParser.parse(r.due) else { return nil }
                return WidgetTask(id: "reminder:" + r.id, title: r.title ?? "Untitled", card: false, due: due, allDay: r.allDay == true,
                                  source: r.listTitle ?? "Reminders", filterKey: "rem:" + (r.listId ?? ""),
                                  colorHex: r.listId.flatMap { listColors[$0] })
            }
        }
        if !prefs.hidden.contains("trello") {
            out.tasks += (overview?.trello?.cards ?? []).compactMap { c in
                guard !c.isDone, prefs.isShown("list:" + (c.listId ?? "")), let due = DateParser.parse(c.due) else { return nil }
                return WidgetTask(id: "trello:" + c.id, title: c.name ?? "Untitled", card: true, due: due, allDay: false,
                                  source: c.boardName ?? "Trello", filterKey: "board:" + (c.boardId ?? ""),
                                  progress: (c.checkTotal ?? 0) > 0 ? (c.checkDone ?? 0, c.checkTotal!) : nil)
            }
        }
        // What was just checked off stays for a moment, struck through.
        for done in Checked.recent where !out.tasks.contains(where: { $0.id == done.id && !$0.checked }) {
            out.tasks.removeAll { $0.id == done.id }
            out.tasks.append(WidgetTask(id: done.id, title: done.title, card: done.card, due: done.at, allDay: true,
                                        source: "", filterKey: done.listID ?? "", checkedAt: done.at))
        }
        return out
    }
}
