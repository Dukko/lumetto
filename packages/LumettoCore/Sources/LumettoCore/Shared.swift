// What the apps and their widgets share: one folder in the App Group, and the deep links between
// them. Foundation only, so it builds into both apps and both widget extensions.
import Foundation

public enum Shared: Sendable {
    #if os(macOS)
    // On the Mac a group whose name starts with the team ID needs no registration or profile.
    public static let group = "7JMGXTD37C.app.lumetto.client"
    #else
    public static let group = "group.app.lumetto.client"
    #endif

    /// Cloudflare Access sends an unsigned request to its login page. A 403 that carries the server's
    /// own "detail" is a refusal of this one request, such as a missing calendar permission.
    public static func isSignedOut(_ http: HTTPURLResponse, _ body: Data, server: URL) -> Bool {
        if http.url?.host() != server.host() || http.statusCode == 401 { return true }
        let detail = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["detail"]
        return http.statusCode == 403 && detail == nil
    }

    public static var folder: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) }

    /// Changes an extension couldn't send, for the app to send later. One JSON file each, with
    /// "id", "method", "path" and "body" (see Outbox.swift).
    public static var shareInbox: URL? { folder?.appendingPathComponent("share-inbox", isDirectory: true) }

    public enum File: String, Sendable { case overview = "overview.json", session = "session.json", prefs = "prefs.json", checked = "checked.json" }

    public static func url(_ file: File) -> URL? { folder?.appendingPathComponent(file.rawValue) }

    public static func read<T: Decodable>(_ type: T.Type, _ file: File) -> T? {
        url(file).flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    public static func write(_ data: Data, _ file: File) {
        guard let url = url(file) else { return }
        // Readable while the phone is locked (after the first unlock), or Lock Screen widgets go blank.
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public static func write<T: Encodable>(_ value: T, _ file: File) {
        if let data = try? JSONEncoder().encode(value) { write(data, file) }
    }

    public static func remove(_ file: File) {
        if let url = url(file) { try? FileManager.default.removeItem(at: url) }
    }

    /// The choices in the app that change what a widget may show.
    public struct Prefs: Codable, Equatable, Sendable {
        /// `Source` raw values switched off.
        public var hidden: [String] = []
        public var hiddenLists: [String] = []
        public var calendarColors: [String: String] = [:]
        /// Each calendar's own color, by "account/calendarId".
        public var originalColors: [String: String] = [:]
        public var useICloud = false
        /// Keys of hidden events. Optional so choices saved before this still read.
        public var hiddenEvents: [String]?
        /// Allows meeting titles on CarPlay and Lock Screen widgets and Live Activities. Optional so older files decode.
        public var showTitlesWhenLocked: Bool?
        public var showsTitlesWhenLocked: Bool { showTitlesWhenLocked == true }

        /// The same rule as the apps: lists and main calendars start on, other calendars start off.
        public func isShown(_ key: String) -> Bool { hiddenLists.contains(key) == Prefs.startsHidden(key) }
        public static func startsHidden(_ key: String) -> Bool { key.hasPrefix("cal:") && !key.hasSuffix(":primary") }
        public static func calendarKey(_ account: String?, _ id: String?) -> String { "cal:\(account ?? "personal"):\(id ?? "primary")" }
        public init(hidden: [String] = [], hiddenLists: [String] = [], calendarColors: [String: String] = [:], originalColors: [String: String] = [:], useICloud: Bool = false, hiddenEvents: [String]? = nil, showTitlesWhenLocked: Bool? = nil) {
            self.hidden = hidden
            self.hiddenLists = hiddenLists
            self.calendarColors = calendarColors
            self.originalColors = originalColors
            self.useICloud = useICloud
            self.hiddenEvents = hiddenEvents
            self.showTitlesWhenLocked = showTitlesWhenLocked
        }
    }
}

/// `lumetto://` addresses: where a tap on a widget lands.
public enum DeepLink: Equatable, Sendable {
    case today, tasks, capture
    case day(Date)
    /// `Event.key`.
    case event(String)
    /// `TaskItem.id`.
    case task(String)
    case join(URL)

    public var url: URL {
        var parts = URLComponents()
        parts.scheme = "lumetto"
        switch self {
        case .today: parts.host = "today"
        case .tasks: parts.host = "tasks"
        case .capture: parts.host = "capture"
        case .day(let date):
            parts.host = "day"
            parts.queryItems = [URLQueryItem(name: "t", value: String(Int(date.timeIntervalSince1970)))]
        case .event(let key): parts.host = "event"; parts.queryItems = [URLQueryItem(name: "id", value: key)]
        case .task(let id): parts.host = "task"; parts.queryItems = [URLQueryItem(name: "id", value: id)]
        case .join(let link): parts.host = "join"; parts.queryItems = [URLQueryItem(name: "url", value: link.absoluteString)]
        }
        return parts.url!
    }

    public init?(_ url: URL) {
        guard url.scheme == "lumetto", let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let value = parts.queryItems?.first?.value
        switch parts.host {
        case "today": self = .today
        case "tasks": self = .tasks
        case "capture": self = .capture
        case "day": guard let t = value.flatMap(TimeInterval.init) else { return nil }; self = .day(Date(timeIntervalSince1970: t))
        case "event": guard let value else { return nil }; self = .event(value)
        case "task": guard let value else { return nil }; self = .task(value)
        case "join":
            // Anyone can write a lumetto:// link, so only meeting addresses are passed on.
            guard let value, let link = Event.meetingLink(in: value), link.absoluteString == value, link.scheme == "https" else { return nil }
            self = .join(link)
        default: return nil
        }
    }
}

/// Resolves the `openHour` preference: `0...23` for a fixed hour, or `-1` for the current time.
public enum OpenHour: Sendable {
    public static let currentTime = -1

    /// Target hour to scroll to at the top of a day/week grid (one hour before `now` when set to
    /// `currentTime`), clamped to `first..<last`.
    public static func scrollHour(_ stored: Int, first: Int, last: Int, now: Date = .now, calendar: Calendar = .current) -> Int {
        let upper = max(first, last - 1)
        let target = stored < 0 ? calendar.component(.hour, from: now) - 1 : stored
        return max(first, min(upper, target))
    }
}

public extension Bundle {
    /// Human-readable version and build string, e.g. `"1.0 (13)"`.
    var lumettoVersionDisplay: String {
        let short = infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        if let build = infoDictionary?["CFBundleVersion"] as? String, !build.isEmpty {
            return "\(short) (\(build))"
        }
        return short
    }
}
