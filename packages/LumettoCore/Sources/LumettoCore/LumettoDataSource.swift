// Protocol-backed data layer: LocalDataSource (default, zero server required) and
// SelfHostedDataSource (optional advanced toggle in Settings).
import Foundation

public enum LumettoMode: String, Codable, CaseIterable, Sendable {
    /// Default mode: EventKit calendars & reminders, direct Trello REST via Keychain,
    /// Security-Scoped Markdown/Obsidian vault, and private CloudKit preference sync.
    case local
    /// Optional advanced mode: connects to a user's self-hosted Lumetto server.
    case selfHosted

    public var title: String {
        switch self {
        case .local: "On-Device (Local-First)"
        case .selfHosted: "Self-Hosted Server"
        }
    }

    public static let defaultsKey = "lumetto.mode"

    public static var current: LumettoMode {
        get {
            if let raw = UserDefaults.standard.string(forKey: defaultsKey),
               let parsed = LumettoMode(rawValue: raw) {
                return parsed
            }
            // Fresh installs default to Local-First with zero server required.
            return .local
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
        }
    }
}

public struct ServerEntitlements: Codable, Equatable, Sendable {
    public var tier: String
    public var proFeatures: [String: Bool]
    public var upgradeUrl: String?
    public var licenseActive: Bool
    public var licenseSource: String?
    public var licenseEmail: String?

    public init(
        tier: String = "free",
        proFeatures: [String: Bool] = [:],
        upgradeUrl: String? = nil,
        licenseActive: Bool = false,
        licenseSource: String? = nil,
        licenseEmail: String? = nil
    ) {
        self.tier = tier
        self.proFeatures = proFeatures
        self.upgradeUrl = upgradeUrl
        self.licenseActive = licenseActive
        self.licenseSource = licenseSource
        self.licenseEmail = licenseEmail
    }
}

public struct CalendarEventInput: Sendable {
    public var account: String
    public var calendarId: String?
    public var summary: String
    public var start: Date
    public var end: Date
    public var allDay: Bool
    public var location: String?
    public var description: String?
    public var isMirror: Bool

    public init(
        account: String,
        calendarId: String? = nil,
        summary: String,
        start: Date,
        end: Date,
        allDay: Bool = false,
        location: String? = nil,
        description: String? = nil,
        isMirror: Bool = false
    ) {
        self.account = account
        self.calendarId = calendarId
        self.summary = summary
        self.start = start
        self.end = end
        self.allDay = allDay
        self.location = location
        self.description = description
        self.isMirror = isMirror
    }
}

/// Unified abstraction over Local-First (EventKit + Direct Trello + Bookmarked Vault + CloudKit)
/// and Self-Hosted Server (`API.swift`).
public protocol LumettoDataSource: Sendable {
    var mode: LumettoMode { get }

    func fetchOverview(start: Date, end: Date, days: Int, force: Bool) async throws -> Overview
    func fetchEvents(start: Date, end: Date) async throws -> CalendarData
    func fetchCalendars() async throws -> [CalendarInfo]

    @discardableResult
    func createEvent(_ input: CalendarEventInput) async throws -> Event
    @discardableResult
    func updateEvent(account: String, calendarId: String, id: String, patch: [String: Any]) async throws -> Event?
    func deleteEvent(account: String, calendarId: String, id: String, scope: EventDeleteScope, seriesEventId: String?) async throws

    func fetchTrello() async throws -> TrelloData
    @discardableResult
    func createTrelloCard(name: String, listId: String, desc: String?, due: String?) async throws -> String
    func updateTrelloCard(id: String, fields: [String: Any]) async throws
    func toggleTrelloCheckItem(cardId: String, checkItemId: String, complete: Bool) async throws

    func listTimeblockLinks() -> [Timeblock]
    func saveTimeblockLink(_ link: Timeblock)
    func deleteTimeblockLink(eventKey: String)

    func fetchServerEntitlements() async -> ServerEntitlements?
}

public extension LumettoDataSource {
    func deleteEvent(account: String, calendarId: String, id: String) async throws {
        try await deleteEvent(account: account, calendarId: calendarId, id: id, scope: .thisEvent, seriesEventId: nil)
    }
}

// MARK: - Local persistent stores for time-block links & mirror mappings

public final class LocalTimeblockStore: @unchecked Sendable {
    public static let shared = LocalTimeblockStore()

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let key = "lumetto.local.timeblocks"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func all() -> [Timeblock] {
        lock.withLock {
            guard let data = defaults.data(forKey: key),
                  let dict = try? JSONDecoder().decode([String: Timeblock].self, from: data) else {
                return []
            }
            return Array(dict.values).sorted { ($0.start ?? "") < ($1.start ?? "") }
        }
    }

    public func save(_ block: Timeblock, syncToCloud: Bool = true) {
        lock.withLock {
            var dict = loadDict()
            dict[block.eventKey] = block
            saveDict(dict)
        }
        if syncToCloud {
            Task { @MainActor in CloudKitSyncManager.shared.enqueueTimeblock(block) }
        }
    }

    public func delete(eventKey: String, syncToCloud: Bool = true) {
        lock.withLock {
            var dict = loadDict()
            dict.removeValue(forKey: eventKey)
            saveDict(dict)
        }
        if syncToCloud {
            Task { @MainActor in CloudKitSyncManager.shared.enqueueTimeblockDelete(eventKey: eventKey) }
        }
    }

    public func markCompleted(eventKey: String) {
        var updated: Timeblock?
        lock.withLock {
            var dict = loadDict()
            if var existing = dict[eventKey] {
                existing.completed = true
                dict[eventKey] = existing
                saveDict(dict)
                updated = existing
            }
        }
        if let updated {
            Task { @MainActor in CloudKitSyncManager.shared.enqueueTimeblock(updated) }
        }
    }

    private func loadDict() -> [String: Timeblock] {
        guard let data = defaults.data(forKey: key),
              let dict = try? JSONDecoder().decode([String: Timeblock].self, from: data) else {
            return [:]
        }
        return dict
    }

    private func saveDict(_ dict: [String: Timeblock]) {
        if let data = try? JSONEncoder().encode(dict) {
            defaults.set(data, forKey: key)
        }
    }
}

public struct LocalMirrorConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var sourceCalendarId: String
    public var destinationCalendarId: String
    public var bidirectional: Bool
    public var label: String
    public var daysAhead: Int
    public var clipToWorkHours: Bool
    public var workStartHour: Int
    public var workEndHour: Int

    public init(
        enabled: Bool = false,
        sourceCalendarId: String = "",
        destinationCalendarId: String = "",
        bidirectional: Bool = false,
        label: String = "Busy",
        daysAhead: Int = 30,
        clipToWorkHours: Bool = true,
        workStartHour: Int = 9,
        workEndHour: Int = 16
    ) {
        self.enabled = enabled
        self.sourceCalendarId = sourceCalendarId
        self.destinationCalendarId = destinationCalendarId
        self.bidirectional = bidirectional
        self.label = label
        self.daysAhead = daysAhead
        self.clipToWorkHours = clipToWorkHours
        self.workStartHour = workStartHour
        self.workEndHour = workEndHour
    }
}

public final class LocalMirrorStore: @unchecked Sendable {
    public static let shared = LocalMirrorStore()
    private let lock = NSLock()
    private let defaults: UserDefaults
    private let configKey = "lumetto.local.mirror.config"
    private let mappingsKey = "lumetto.local.mirror.mappings"
    private let lastRunKey = "lumetto.local.mirror.lastRunAt"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func loadConfig() -> LocalMirrorConfig {
        lock.withLock {
            defaults.data(forKey: configKey)
                .flatMap { try? JSONDecoder().decode(LocalMirrorConfig.self, from: $0) }
                ?? LocalMirrorConfig()
        }
    }

    public func saveConfig(_ config: LocalMirrorConfig) {
        lock.withLock {
            if let data = try? JSONEncoder().encode(config) {
                defaults.set(data, forKey: configKey)
            }
        }
    }

    public func loadMappings() -> [String: MirrorMapping] {
        lock.withLock {
            defaults.data(forKey: mappingsKey)
                .flatMap { try? JSONDecoder().decode([String: MirrorMapping].self, from: $0) }
                ?? [:]
        }
    }

    public func saveMappings(_ mappings: [String: MirrorMapping]) {
        lock.withLock {
            if let data = try? JSONEncoder().encode(mappings) {
                defaults.set(data, forKey: mappingsKey)
            }
            defaults.set(Date.now.ISO8601Format(), forKey: lastRunKey)
        }
    }

    public var lastRunAt: String? {
        lock.withLock { defaults.string(forKey: lastRunKey) }
    }
}

// MARK: - LocalDataSource (Default)

public final class LocalDataSource: LumettoDataSource, @unchecked Sendable {
    public let mode: LumettoMode = .local
    public let calendars: LocalCalendarService
    public let subscriptions: ICalSubscriptionService
    public let google: DirectGoogleCalendarClient
    public let trello: DirectTrelloClient
    public let timeblocks: LocalTimeblockStore
    public let mirrorStore: LocalMirrorStore

    public init(
        calendars: LocalCalendarService = LocalCalendarService(),
        subscriptions: ICalSubscriptionService = .shared,
        google: DirectGoogleCalendarClient = .shared,
        trello: DirectTrelloClient = DirectTrelloClient(),
        timeblocks: LocalTimeblockStore = .shared,
        mirrorStore: LocalMirrorStore = .shared
    ) {
        self.calendars = calendars
        self.subscriptions = subscriptions
        self.google = google
        self.trello = trello
        self.timeblocks = timeblocks
        self.mirrorStore = mirrorStore
    }

    public func fetchOverview(start: Date, end: Date, days: Int, force: Bool) async throws -> Overview {
        async let calTask = calendars.fetch(from: start, to: end, refreshSources: force)
        async let subTask = subscriptions.fetchEvents(from: start, to: end, force: force)
        async let gcalTask = google.fetchEvents(from: start, to: end)
        async let trelloTask: TrelloData = {
            guard trello.isConfigured else { return TrelloData(boards: [], cards: [], error: nil, code: nil) }
            do {
                return try await trello.fetchAll()
            } catch {
                return TrelloData(boards: [], cards: [], error: error.localizedDescription, code: "trello_error")
            }
        }()
        let calResult = await calTask
        let subResult = await subTask
        let gcalResult = await gcalTask
        let trelloData = await trelloTask
        var sources = Dictionary(uniqueKeysWithValues: Set(calResult.calendars.map(\.account)).map { ($0, "eventkit") })
        for cal in gcalResult.calendars {
            sources[cal.account] = "google-direct"
        }
        if !subResult.calendars.isEmpty {
            sources[SubscribedCalendar.accountSlug] = "ical"
        }
        let status = Status(
            obsidian: Status.Obsidian(connected: KeychainSecrets.readData(.vaultBookmark) != nil, noteCount: nil),
            google: nil,
            eventkit: Status.EventKitStatus(connected: calendars.isAuthorized),
            trello: Status.Trello(configured: trello.isConfigured)
        )
        return Overview(
            timeblocks: timeblocks.all(),
            status: status,
            calendar: CalendarData(events: calResult.events + gcalResult.events + subResult.events, sources: sources),
            reminders: nil, // Populated directly by EventKitReminders on Store
            trello: trelloData,
            errors: nil
        )
    }

    public func fetchEvents(start: Date, end: Date) async throws -> CalendarData {
        async let calTask = calendars.fetch(from: start, to: end)
        async let subTask = subscriptions.fetchEvents(from: start, to: end, force: false)
        async let gcalTask = google.fetchEvents(from: start, to: end)
        let calResult = await calTask
        let subResult = await subTask
        let gcalResult = await gcalTask
        var sources = Dictionary(uniqueKeysWithValues: Set(calResult.calendars.map(\.account)).map { ($0, "eventkit") })
        for cal in gcalResult.calendars {
            sources[cal.account] = "google-direct"
        }
        if !subResult.calendars.isEmpty {
            sources[SubscribedCalendar.accountSlug] = "ical"
        }
        return CalendarData(events: calResult.events + gcalResult.events + subResult.events, sources: sources)
    }

    public func fetchCalendars() async throws -> [CalendarInfo] {
        calendars.calendars() + google.cachedCalendars() + subscriptions.calendars()
    }

    @discardableResult
    public func createEvent(_ input: CalendarEventInput) async throws -> Event {
        if input.account.hasPrefix(DirectGoogleCalendarClient.accountPrefix) {
            return try await google.createEvent(input)
        }
        return try calendars.createEvent(
            calendarId: input.calendarId,
            account: input.account,
            summary: input.summary,
            start: input.start,
            end: input.end,
            allDay: input.allDay,
            location: input.location,
            notes: input.description,
            isMirror: input.isMirror
        )
    }

    @discardableResult
    public func updateEvent(account: String, calendarId: String, id: String, patch: [String: Any]) async throws -> Event? {
        if account.hasPrefix(DirectGoogleCalendarClient.accountPrefix) {
            return try await google.updateEvent(accountSlug: account, calendarId: calendarId, id: id, patch: patch)
        }
        return try calendars.updateEvent(id: id, patch: patch)
    }

    public func deleteEvent(account: String, calendarId: String, id: String, scope: EventDeleteScope = .thisEvent, seriesEventId: String? = nil) async throws {
        if account.hasPrefix(DirectGoogleCalendarClient.accountPrefix) {
            try await google.deleteEvent(accountSlug: account, calendarId: calendarId, id: id, scope: scope, seriesEventId: seriesEventId)
            return
        }
        try calendars.deleteEvent(id: id, scope: scope)
    }

    public func fetchTrello() async throws -> TrelloData {
        try await trello.fetchAll()
    }

    @discardableResult
    public func createTrelloCard(name: String, listId: String, desc: String?, due: String?) async throws -> String {
        try await trello.createCard(name: name, listId: listId, desc: desc, due: due)
    }

    public func updateTrelloCard(id: String, fields: [String: Any]) async throws {
        try await trello.updateCard(id: id, fields: fields)
    }

    public func toggleTrelloCheckItem(cardId: String, checkItemId: String, complete: Bool) async throws {
        try await trello.toggleCheckItem(cardId: cardId, checkItemId: checkItemId, complete: complete)
    }

    public func listTimeblockLinks() -> [Timeblock] {
        timeblocks.all()
    }

    public func saveTimeblockLink(_ link: Timeblock) {
        timeblocks.save(link)
    }

    public func deleteTimeblockLink(eventKey: String) {
        timeblocks.delete(eventKey: eventKey)
    }

    public func fetchServerEntitlements() async -> ServerEntitlements? {
        nil
    }

    /// Runs local Busy Mirroring against EventKit calendars and applies changes when `dryRun == false`.
    public func runLocalMirror(config: LocalMirrorConfig, dryRun: Bool) async throws -> (plan: MirrorReconcilePlan, errors: [String]) {
        let allCals = calendars.calendars()
        guard let srcCal = allCals.first(where: { $0.id == config.sourceCalendarId }),
              let dstCal = allCals.first(where: { $0.id == config.destinationCalendarId }) else {
            throw LocalCalendarService.Failure.noWritableCalendar
        }
        var pairs = [
            MirrorPair(
                sourceAccount: srcCal.account,
                sourceCalendarId: srcCal.id,
                destinationAccount: dstCal.account,
                destinationCalendarId: dstCal.id,
                clipToWorkHours: config.clipToWorkHours,
                workStartHour: config.workStartHour,
                workEndHour: config.workEndHour
            )
        ]
        if config.bidirectional {
            pairs.append(MirrorPair(
                sourceAccount: dstCal.account,
                sourceCalendarId: dstCal.id,
                destinationAccount: srcCal.account,
                destinationCalendarId: srcCal.id,
                clipToWorkHours: false
            ))
        }
        let start = Calendar.current.startOfDay(for: .now)
        let end = Calendar.current.date(byAdding: .day, value: max(1, min(60, config.daysAhead)), to: start)!
        let fetched = await calendars.fetch(from: start, to: end)
        var mappings = mirrorStore.loadMappings()
        let plan = BusyMirrorEngine.reconcileMirrors(
            events: fetched.events,
            existingMappings: mappings,
            pairs: pairs,
            label: config.label,
            daysAhead: config.daysAhead
        )
        var errors: [String] = []
        if !dryRun {
            for item in plan.toCreate {
                do {
                    let created = try calendars.createEvent(
                        calendarId: item.dstCalendarId,
                        account: item.dstAccount,
                        summary: item.label,
                        start: item.start,
                        end: item.end,
                        allDay: false,
                        isMirror: true
                    )
                    mappings[item.srcKey] = MirrorMapping(
                        dstAccount: item.dstAccount,
                        dstCalendarId: item.dstCalendarId,
                        dstEventId: created.id,
                        start: item.startISO,
                        end: item.endISO
                    )
                } catch {
                    errors.append("create \(item.srcKey): \(error.localizedDescription)")
                }
            }
            for item in plan.toUpdate {
                do {
                    _ = try calendars.updateEvent(id: item.dstEventId, patch: [
                        "summary": item.label,
                        "start": item.startISO,
                        "end": item.endISO,
                        "allDay": false,
                    ])
                    mappings[item.srcKey] = MirrorMapping(
                        dstAccount: item.dstAccount,
                        dstCalendarId: item.dstCalendarId,
                        dstEventId: item.dstEventId,
                        start: item.startISO,
                        end: item.endISO
                    )
                } catch {
                    errors.append("update \(item.srcKey): \(error.localizedDescription)")
                }
            }
            for item in plan.toDelete {
                do {
                    try calendars.deleteEvent(id: item.dstEventId)
                    mappings.removeValue(forKey: item.srcKey)
                } catch LocalCalendarService.Failure.notFound {
                    mappings.removeValue(forKey: item.srcKey)
                } catch {
                    errors.append("delete \(item.srcKey): \(error.localizedDescription)")
                }
            }
            for pastKey in plan.prunedPastKeys {
                mappings.removeValue(forKey: pastKey)
            }
            mirrorStore.saveMappings(mappings)
        }
        return (plan, errors)
    }
}

// MARK: - SelfHostedDataSource (Optional Advanced Mode)

public struct SelfHostedDataSource: LumettoDataSource, Sendable {
    public let mode: LumettoMode = .selfHosted

    public init() {}

    public func fetchOverview(start: Date, end: Date, days: Int, force: Bool) async throws -> Overview {
        var query: [String: String] = [
            "allCalendars": "1",
            "start": start.ISO8601Format(),
            "end": end.ISO8601Format(),
            "days": String(days),
        ]
        if force { query["refresh"] = "1" }
        let raw = try await API.send("GET", "/overview", query: query)
        return try JSONDecoder().decode(Overview.self, from: raw)
    }

    public func fetchEvents(start: Date, end: Date) async throws -> CalendarData {
        let raw = try await API.send("GET", "/calendar/events", query: [
            "allCalendars": "1",
            "start": start.ISO8601Format(),
            "end": end.ISO8601Format(),
        ])
        return try JSONDecoder().decode(CalendarData.self, from: raw)
    }

    public func fetchCalendars() async throws -> [CalendarInfo] {
        struct Reply: Decodable { var calendars: [CalendarInfo] }
        let raw = try await API.send("GET", "/calendar/calendars")
        return try JSONDecoder().decode(Reply.self, from: raw).calendars
    }

    @discardableResult
    public func createEvent(_ input: CalendarEventInput) async throws -> Event {
        var body: [String: Any] = [
            "account": input.account,
            "summary": input.summary,
            "allDay": input.allDay,
            "location": input.location ?? "",
            "description": input.description ?? "",
        ]
        if let cid = input.calendarId, !cid.isEmpty { body["calendarId"] = cid }
        if input.allDay {
            let range = Event.allDayRange(from: input.start, through: input.end, ooo: false)
            body["start"] = range.start
            body["end"] = range.end
        } else {
            body["start"] = input.start.ISO8601Format()
            body["end"] = input.end.ISO8601Format()
        }
        let raw = try await API.send("POST", "/calendar/events", body: body)
        return try JSONDecoder().decode(Event.self, from: raw)
    }

    @discardableResult
    public func updateEvent(account: String, calendarId: String, id: String, patch: [String: Any]) async throws -> Event? {
        let path = "/calendar/events/\(API.escape(account))/\(API.escape(calendarId))/\(API.escape(id))"
        let raw = try await API.send("PATCH", path, body: patch)
        return try? JSONDecoder().decode(Event.self, from: raw)
    }

    public func deleteEvent(account: String, calendarId: String, id: String, scope: EventDeleteScope = .thisEvent, seriesEventId: String? = nil) async throws {
        let targetId = scope == .allEvents ? (seriesEventId?.isEmpty == false ? seriesEventId! : id) : id
        let path = "/calendar/events/\(API.escape(account))/\(API.escape(calendarId))/\(API.escape(targetId))"
        let query: [String: String] = scope == .allEvents ? ["scope": "all"] : [:]
        _ = try await API.send("DELETE", path, query: query)
    }

    public func fetchTrello() async throws -> TrelloData {
        let raw = try await API.send("GET", "/trello/cards")
        return try JSONDecoder().decode(TrelloData.self, from: raw)
    }

    @discardableResult
    public func createTrelloCard(name: String, listId: String, desc: String?, due: String?) async throws -> String {
        var body: [String: Any] = ["name": name, "listId": listId]
        if let desc, !desc.isEmpty { body["desc"] = desc }
        if let due, !due.isEmpty { body["due"] = due }
        let raw = try await API.send("POST", "/trello/cards", body: body)
        let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any]
        return obj?["id"] as? String ?? ""
    }

    public func updateTrelloCard(id: String, fields: [String: Any]) async throws {
        _ = try await API.send("PATCH", "/trello/cards/\(API.escape(id))", body: fields)
    }

    public func toggleTrelloCheckItem(cardId: String, checkItemId: String, complete: Bool) async throws {
        _ = try await API.send("PATCH", "/trello/cards/\(API.escape(cardId))/checkItem/\(API.escape(checkItemId))",
                               body: ["complete": complete])
    }

    public func listTimeblockLinks() -> [Timeblock] {
        []
    }

    public func saveTimeblockLink(_ link: Timeblock) {}

    public func deleteTimeblockLink(eventKey: String) {}

    public func fetchServerEntitlements() async -> ServerEntitlements? {
        guard let raw = try? await API.send("GET", "/entitlements", timeout: 10) else { return nil }
        return try? JSONDecoder().decode(ServerEntitlements.self, from: raw)
    }
}
