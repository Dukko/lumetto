import CryptoKit
import Foundation
import Security

public struct DirectGoogleAccount: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var email: String
    public var name: String?
    public var accountSlug: String
    public var accessToken: String
    public var refreshToken: String
    public var expiresAt: Date
    public var clientId: String
    public var clientSecret: String?

    public var sourceTitle: String { "Google (\(email))" }

    public init(
        email: String,
        name: String? = nil,
        accessToken: String,
        refreshToken: String,
        expiresAt: Date,
        clientId: String,
        clientSecret: String? = nil
    ) {
        let lower = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.id = lower
        self.email = lower
        self.name = name
        self.accountSlug = DirectGoogleCalendarClient.makeAccountSlug(from: lower)
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.clientId = clientId
        self.clientSecret = clientSecret
    }
}

public struct GooglePKCESession: Sendable {
    public let authURL: URL
    public let callbackScheme: String
    public let redirectURI: String
    public let codeVerifier: String
    public let state: String
    public let clientId: String
    public let clientSecret: String?
}

public final class DirectGoogleCalendarClient: @unchecked Sendable {
    public static let shared = DirectGoogleCalendarClient()
    public static let accountPrefix = "gcal-"

    private static let authEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"
    private static let tokenEndpoint = "https://oauth2.googleapis.com/token"
    private static let userInfoEndpoint = "https://www.googleapis.com/oauth2/v2/userinfo"
    private static let calendarBase = "https://www.googleapis.com/calendar/v3"
    private static let scope = "https://www.googleapis.com/auth/calendar https://www.googleapis.com/auth/userinfo.email"

    public typealias RequestSender = @Sendable (URLRequest) async throws -> (Data, Int)
    public typealias LoadAccounts = @Sendable () -> [DirectGoogleAccount]
    public typealias SaveAccounts = @Sendable ([DirectGoogleAccount]) -> Void

    public enum Failure: LocalizedError, Sendable, Equatable {
        case missingClientID
        case invalidClientID
        case invalidCallback
        case stateMismatch
        case notConnected
        case cannotDeletePrimary
        case notOwner
        case httpError(Int, String)
        case network(String)

        public var errorDescription: String? {
            switch self {
            case .missingClientID: "Save a Google OAuth Client ID first."
            case .invalidClientID: "Enter a valid Google OAuth Client ID ending in .apps.googleusercontent.com."
            case .invalidCallback: "Google sign-in did not return an authorization code."
            case .stateMismatch: "Google sign-in could not be verified. Please try again."
            case .notConnected: "That Google account is not connected."
            case .cannotDeletePrimary: "The primary Google calendar cannot be deleted."
            case .notOwner: "Only the owner can permanently delete this Google calendar. Unsubscribe instead."
            case .httpError(let code, let detail):
                detail.isEmpty ? "Google Calendar returned HTTP \(code)." : "Google Calendar error (\(code)): \(detail)"
            case .network(let message): message
            }
        }
    }

    private let lock = NSLock()
    private let sender: RequestSender
    private let loadAccountsFn: LoadAccounts
    private let saveAccountsFn: SaveAccounts
    private var calendarsCache: [CalendarInfo] = []
    private let defaults: UserDefaults?
    private let cacheKey = "lumetto.google.direct.calendars"

    public init(
        defaults: UserDefaults? = .standard,
        sender: RequestSender? = nil,
        loadAccounts: LoadAccounts? = nil,
        saveAccounts: SaveAccounts? = nil
    ) {
        self.defaults = defaults
        self.sender = sender ?? { req in try await Self.defaultSend(req) }
        self.loadAccountsFn = loadAccounts ?? { Self.loadFromKeychain() }
        self.saveAccountsFn = saveAccounts ?? { Self.saveToKeychain($0) }
        if let defaults,
           let data = defaults.data(forKey: cacheKey),
           let decoded = try? JSONDecoder().decode([CalendarInfo].self, from: data) {
            self.calendarsCache = decoded
        }
    }

    public static func makeAccountSlug(from email: String) -> String {
        let cleaned = email.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return accountPrefix + (cleaned.isEmpty ? "account" : cleaned)
    }

    // MARK: - OAuth / PKCE

    public static func redirectInfo(forClientID raw: String) -> (scheme: String, redirectURI: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = ".apps.googleusercontent.com"
        guard trimmed.lowercased().hasSuffix(suffix) else { return nil }
        let prefix = String(trimmed.dropLast(suffix.count))
        guard !prefix.isEmpty else { return nil }
        let scheme = "com.googleusercontent.apps.\(prefix)"
        return (scheme, "\(scheme):/oauth2redirect")
    }

    public static func makePKCESession(clientId: String, clientSecret: String? = nil) throws -> GooglePKCESession {
        let cleanID = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else { throw Failure.missingClientID }
        guard let redirect = redirectInfo(forClientID: cleanID) else { throw Failure.invalidClientID }

        let verifier = randomBase64URL(byteCount: 32)
        let challengeHash = SHA256.hash(data: Data(verifier.utf8))
        let challenge = base64URL(Data(challengeHash))
        let state = randomBase64URL(byteCount: 16)

        var comps = URLComponents(string: authEndpoint)!
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: cleanID),
            URLQueryItem(name: "redirect_uri", value: redirect.redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "state", value: state),
        ]
        let cleanSecret = clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines)
        return GooglePKCESession(
            authURL: comps.url!,
            callbackScheme: redirect.scheme,
            redirectURI: redirect.redirectURI,
            codeVerifier: verifier,
            state: state,
            clientId: cleanID,
            clientSecret: cleanSecret?.isEmpty == true ? nil : cleanSecret
        )
    }

    public func completeSignIn(callbackURL: URL, session: GooglePKCESession) async throws -> DirectGoogleAccount {
        guard let comps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false) else {
            throw Failure.invalidCallback
        }
        let query = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        if let err = query["error"], !err.isEmpty {
            throw Failure.httpError(400, err)
        }
        guard query["state"] == session.state else { throw Failure.stateMismatch }
        guard let code = query["code"], !code.isEmpty else { throw Failure.invalidCallback }

        var form: [(String, String)] = [
            ("code", code),
            ("client_id", session.clientId),
            ("redirect_uri", session.redirectURI),
            ("grant_type", "authorization_code"),
            ("code_verifier", session.codeVerifier),
        ]
        if let secret = session.clientSecret, !secret.isEmpty {
            form.append(("client_secret", secret))
        }
        var tokenReq = URLRequest(url: URL(string: Self.tokenEndpoint)!, timeoutInterval: 15)
        tokenReq.httpMethod = "POST"
        tokenReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        tokenReq.httpBody = formEncode(form)

        let tokenData = try await sendChecked(tokenReq)
        guard let tokenJSON = try? JSONSerialization.jsonObject(with: tokenData) as? [String: Any],
              let accessToken = tokenJSON["access_token"] as? String else {
            throw Failure.httpError(502, "Invalid token response from Google.")
        }
        let refreshToken = (tokenJSON["refresh_token"] as? String) ?? ""
        let expiresIn = (tokenJSON["expires_in"] as? NSNumber)?.doubleValue ?? 3600

        var uiReq = URLRequest(url: URL(string: Self.userInfoEndpoint)!, timeoutInterval: 15)
        uiReq.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let uiData = try await sendChecked(uiReq)
        guard let uiJSON = try? JSONSerialization.jsonObject(with: uiData) as? [String: Any],
              let email = uiJSON["email"] as? String, !email.isEmpty else {
            throw Failure.httpError(502, "Could not read Google account email.")
        }
        let name = uiJSON["name"] as? String

        let existing = accounts().first { $0.email == email.lowercased() }
        let account = DirectGoogleAccount(
            email: email,
            name: name,
            accessToken: accessToken,
            refreshToken: refreshToken.isEmpty ? (existing?.refreshToken ?? "") : refreshToken,
            expiresAt: Date.now.addingTimeInterval(max(60, expiresIn - 60)),
            clientId: session.clientId,
            clientSecret: session.clientSecret
        )
        lock.withLock {
            var all = loadAccountsFn()
            if let idx = all.firstIndex(where: { $0.accountSlug == account.accountSlug }) {
                all[idx] = account
            } else {
                all.append(account)
            }
            saveAccountsFn(all)
        }
        return account
    }

    // MARK: - Accounts

    public func accounts() -> [DirectGoogleAccount] {
        lock.withLock { loadAccountsFn() }
    }

    public var hasConnectedAccounts: Bool { !accounts().isEmpty }

    public func disconnect(accountSlug: String) {
        lock.withLock {
            let remaining = loadAccountsFn().filter { $0.accountSlug != accountSlug }
            saveAccountsFn(remaining)
            calendarsCache = calendarsCache.filter { $0.account != accountSlug }
            persistCalendarsCacheLocked()
        }
    }

    public func cachedCalendars() -> [CalendarInfo] {
        lock.withLock { calendarsCache }
    }

    // MARK: - Calendar CRUD

    public func listCalendars() async -> [CalendarInfo] {
        let connected = accounts()
        guard !connected.isEmpty else {
            lock.withLock {
                calendarsCache = []
                persistCalendarsCacheLocked()
            }
            return []
        }

        let fetched = await withTaskGroup(of: (String, [CalendarInfo]?).self) { group in
            for acct in connected {
                group.addTask {
                    do {
                        let token = try await self.validAccessToken(for: acct.accountSlug)
                        let cals = try await self.fetchAccountCalendars(account: acct, token: token)
                        return (acct.accountSlug, cals)
                    } catch {
                        return (acct.accountSlug, nil)
                    }
                }
            }
            var collected: [(String, [CalendarInfo]?)] = []
            for await item in group { collected.append(item) }
            return collected
        }

        var merged: [CalendarInfo] = []
        let cached = cachedCalendars()
        for (slug, list) in fetched {
            if let list {
                merged.append(contentsOf: list)
            } else {
                merged.append(contentsOf: cached.filter { $0.account == slug })
            }
        }
        merged.sort { a, b in
            let aS = (a.sourceTitle ?? a.account).lowercased()
            let bS = (b.sourceTitle ?? b.account).lowercased()
            if aS != bS { return aS < bS }
            let aP = a.isPrimary == true ? 0 : 1
            let bP = b.isPrimary == true ? 0 : 1
            if aP != bP { return aP < bP }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
        lock.withLock {
            calendarsCache = merged
            persistCalendarsCacheLocked()
        }
        return merged
    }

    public func fetchEvents(from start: Date, to end: Date) async -> (calendars: [CalendarInfo], events: [Event]) {
        let connected = accounts()
        guard !connected.isEmpty else { return ([], []) }

        let cals = await listCalendars()
        let timeMin = start.ISO8601Format()
        let timeMax = end.ISO8601Format()

        let events = await withTaskGroup(of: [Event].self) { group in
            for acct in connected {
                let acctCals = cals.filter { $0.account == acct.accountSlug }
                guard !acctCals.isEmpty else { continue }
                group.addTask {
                    guard let token = try? await self.validAccessToken(for: acct.accountSlug) else { return [] }
                    let maxConcurrent = 6
                    return await withTaskGroup(of: [Event].self) { calGroup in
                        var iter = acctCals.makeIterator()
                        for _ in 0..<maxConcurrent {
                            guard let cal = iter.next() else { break }
                            calGroup.addTask {
                                (try? await self.fetchCalendarEvents(
                                    account: acct,
                                    calendar: cal,
                                    token: token,
                                    timeMin: timeMin,
                                    timeMax: timeMax
                                )) ?? []
                            }
                        }
                        var allEvents: [Event] = []
                        while let list = await calGroup.next() {
                            allEvents.append(contentsOf: list)
                            if let cal = iter.next() {
                                calGroup.addTask {
                                    (try? await self.fetchCalendarEvents(
                                        account: acct,
                                        calendar: cal,
                                        token: token,
                                        timeMin: timeMin,
                                        timeMax: timeMax
                                    )) ?? []
                                }
                            }
                        }
                        return allEvents
                    }
                }
            }
            var combined: [Event] = []
            for await batch in group { combined.append(contentsOf: batch) }
            return combined
        }
        return (cals, events)
    }

    @discardableResult
    public func createCalendar(
        accountSlug: String,
        title: String,
        colorHex: String?,
        timeZone: String = TimeZone.current.identifier
    ) async throws -> CalendarInfo {
        guard let acct = accounts().first(where: { $0.accountSlug == accountSlug }) else {
            throw Failure.notConnected
        }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { throw Failure.httpError(400, "Calendar name cannot be empty.") }
        let token = try await validAccessToken(for: accountSlug)

        let body: [String: Any] = ["summary": cleanTitle, "timeZone": timeZone]
        let req = try jsonRequest("POST", "\(Self.calendarBase)/calendars", token: token, body: body)
        let data = try await sendChecked(req)
        guard let created = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let calId = created["id"] as? String, !calId.isEmpty else {
            throw Failure.httpError(502, "Invalid create calendar response.")
        }

        let normColor = Self.normalizedHex(colorHex)
        var info = CalendarInfo(
            id: calId,
            account: acct.accountSlug,
            name: (created["summary"] as? String) ?? cleanTitle,
            sourceTitle: acct.sourceTitle,
            color: normColor,
            writable: true,
            readOnly: false,
            isPrimary: false,
            accessRole: "owner",
            provider: "google"
        )
        if let normColor {
            let patchBody: [String: Any] = [
                "backgroundColor": normColor,
                "foregroundColor": Self.foregroundHex(for: normColor),
            ]
            let colorURL = "\(Self.calendarBase)/users/me/calendarList/\(Self.pathEscape(calId))?colorRgbFormat=true"
            if let patchReq = try? jsonRequest("PATCH", colorURL, token: token, body: patchBody),
               let patchData = try? await sendChecked(patchReq),
               let json = try? JSONSerialization.jsonObject(with: patchData) as? [String: Any] {
                info = Self.calendarInfo(from: json, account: acct)
            }
        }
        lock.withLock {
            calendarsCache.append(info)
            persistCalendarsCacheLocked()
        }
        return info
    }

    @discardableResult
    public func subscribeCalendar(
        accountSlug: String,
        calendarId: String,
        title: String?,
        colorHex: String?
    ) async throws -> CalendarInfo {
        guard let acct = accounts().first(where: { $0.accountSlug == accountSlug }) else {
            throw Failure.notConnected
        }
        let cleanId = calendarId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { throw Failure.httpError(400, "Calendar ID or email is required.") }
        let token = try await validAccessToken(for: accountSlug)

        var body: [String: Any] = ["id": cleanId]
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            body["summaryOverride"] = title
        }
        var urlStr = "\(Self.calendarBase)/users/me/calendarList"
        if let normColor = Self.normalizedHex(colorHex) {
            body["backgroundColor"] = normColor
            body["foregroundColor"] = Self.foregroundHex(for: normColor)
            urlStr += "?colorRgbFormat=true"
        }
        let req = try jsonRequest("POST", urlStr, token: token, body: body)
        let data = try await sendChecked(req)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure.httpError(502, "Invalid subscribe response.")
        }
        let info = Self.calendarInfo(from: json, account: acct)
        lock.withLock {
            calendarsCache.removeAll { $0.account == info.account && $0.id == info.id }
            calendarsCache.append(info)
            persistCalendarsCacheLocked()
        }
        return info
    }

    @discardableResult
    public func updateCalendar(
        accountSlug: String,
        calendarId: String,
        title: String?,
        colorHex: String?
    ) async throws -> CalendarInfo {
        guard let acct = accounts().first(where: { $0.accountSlug == accountSlug }) else {
            throw Failure.notConnected
        }
        let token = try await validAccessToken(for: accountSlug)
        let encoded = Self.pathEscape(calendarId)

        var getReq = URLRequest(url: URL(string: "\(Self.calendarBase)/users/me/calendarList/\(encoded)")!, timeoutInterval: 15)
        getReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let getData = try await sendChecked(getReq)
        guard let current = try? JSONSerialization.jsonObject(with: getData) as? [String: Any] else {
            throw Failure.httpError(502, "Could not load Google calendar details.")
        }
        let role = (current["accessRole"] as? String) ?? ""
        let isPrimary = (current["primary"] as? Bool) == true

        var listPatch: [String: Any] = [:]
        if let title {
            let cleanName = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanName.isEmpty else { throw Failure.httpError(400, "Calendar name cannot be empty.") }
            if role == "owner" || isPrimary {
                let calReq = try jsonRequest("PATCH", "\(Self.calendarBase)/calendars/\(encoded)", token: token, body: ["summary": cleanName])
                _ = try await sendChecked(calReq)
                listPatch["summaryOverride"] = ""
            } else {
                listPatch["summaryOverride"] = cleanName
            }
        }
        var urlStr = "\(Self.calendarBase)/users/me/calendarList/\(encoded)"
        if let normColor = Self.normalizedHex(colorHex) {
            listPatch["backgroundColor"] = normColor
            listPatch["foregroundColor"] = Self.foregroundHex(for: normColor)
            urlStr += "?colorRgbFormat=true"
        }

        let updatedJSON: [String: Any]
        if !listPatch.isEmpty {
            let patchReq = try jsonRequest("PATCH", urlStr, token: token, body: listPatch)
            let patchData = try await sendChecked(patchReq)
            updatedJSON = (try? JSONSerialization.jsonObject(with: patchData) as? [String: Any]) ?? current
        } else {
            updatedJSON = current
        }
        let info = Self.calendarInfo(from: updatedJSON, account: acct)
        lock.withLock {
            if let idx = calendarsCache.firstIndex(where: { $0.account == info.account && $0.id == info.id }) {
                calendarsCache[idx] = info
            } else {
                calendarsCache.append(info)
            }
            persistCalendarsCacheLocked()
        }
        return info
    }

    public func deleteCalendar(accountSlug: String, calendarId: String, permanent: Bool) async throws {
        guard accounts().contains(where: { $0.accountSlug == accountSlug }) else {
            throw Failure.notConnected
        }
        if calendarId.isEmpty || calendarId == "primary" {
            throw Failure.cannotDeletePrimary
        }
        let token = try await validAccessToken(for: accountSlug)
        let encoded = Self.pathEscape(calendarId)

        var getReq = URLRequest(url: URL(string: "\(Self.calendarBase)/users/me/calendarList/\(encoded)")!, timeoutInterval: 15)
        getReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let getData = try await sendChecked(getReq)
        guard let current = try? JSONSerialization.jsonObject(with: getData) as? [String: Any] else {
            throw Failure.httpError(502, "Could not load Google calendar details.")
        }
        if (current["primary"] as? Bool) == true {
            throw Failure.cannotDeletePrimary
        }
        let role = (current["accessRole"] as? String) ?? ""
        if permanent && role != "owner" {
            throw Failure.notOwner
        }

        let target = permanent
            ? "\(Self.calendarBase)/calendars/\(encoded)"
            : "\(Self.calendarBase)/users/me/calendarList/\(encoded)"
        var delReq = URLRequest(url: URL(string: target)!, timeoutInterval: 15)
        delReq.httpMethod = "DELETE"
        delReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        _ = try await sendChecked(delReq)

        lock.withLock {
            calendarsCache.removeAll { $0.account == accountSlug && $0.id == calendarId }
            persistCalendarsCacheLocked()
        }
    }

    // MARK: - Event CRUD on Direct Google Calendars

    @discardableResult
    public func createEvent(_ input: CalendarEventInput) async throws -> Event {
        guard let acct = accounts().first(where: { $0.accountSlug == input.account }) else {
            throw Failure.notConnected
        }
        let calId = (input.calendarId?.isEmpty == false) ? input.calendarId! : "primary"
        let token = try await validAccessToken(for: acct.accountSlug)

        var body: [String: Any] = ["summary": input.summary]
        if let loc = input.location, !loc.isEmpty { body["location"] = loc }
        var notes = input.description ?? ""
        if input.isMirror && !notes.localizedCaseInsensitiveContains(BusyMirrorEngine.noteMarker) {
            notes = notes.isEmpty ? BusyMirrorEngine.noteMarker : "\(notes)\n\(BusyMirrorEngine.noteMarker)"
        }
        if !notes.isEmpty { body["description"] = notes }
        if input.allDay {
            body["start"] = ["date": Self.dayString(input.start)]
            body["end"] = ["date": Self.dayString(input.end)]
        } else {
            body["start"] = ["dateTime": input.start.ISO8601Format()]
            body["end"] = ["dateTime": input.end.ISO8601Format()]
        }

        let req = try jsonRequest("POST", "\(Self.calendarBase)/calendars/\(Self.pathEscape(calId))/events", token: token, body: body)
        let data = try await sendChecked(req)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ev = Self.event(from: json, account: acct, calendarId: calId, calendarName: nil, readOnly: false) else {
            throw Failure.httpError(502, "Invalid create event response.")
        }
        return ev
    }

    @discardableResult
    public func updateEvent(accountSlug: String, calendarId: String, id: String, patch: [String: Any]) async throws -> Event? {
        guard let acct = accounts().first(where: { $0.accountSlug == accountSlug }) else {
            throw Failure.notConnected
        }
        let token = try await validAccessToken(for: acct.accountSlug)
        var body: [String: Any] = [:]
        if let summary = patch["summary"] as? String { body["summary"] = summary }
        if let location = patch["location"] as? String { body["location"] = location }
        if let desc = patch["description"] as? String { body["description"] = desc }
        if let start = DateParser.parse(patch["start"] as? String),
           let end = DateParser.parse(patch["end"] as? String) {
            let allDay = patch["allDay"] as? Bool ?? false
            if allDay {
                body["start"] = ["date": Self.dayString(start)]
                body["end"] = ["date": Self.dayString(end)]
            } else {
                body["start"] = ["dateTime": start.ISO8601Format()]
                body["end"] = ["dateTime": end.ISO8601Format()]
            }
        }
        let urlStr = "\(Self.calendarBase)/calendars/\(Self.pathEscape(calendarId))/events/\(Self.pathEscape(id))"
        let req = try jsonRequest("PATCH", urlStr, token: token, body: body)
        let data = try await sendChecked(req)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return Self.event(from: json, account: acct, calendarId: calendarId, calendarName: nil, readOnly: false)
    }

    public func deleteEvent(
        accountSlug: String,
        calendarId: String,
        id: String,
        scope: EventDeleteScope = .thisEvent,
        seriesEventId: String? = nil
    ) async throws {
        guard accounts().contains(where: { $0.accountSlug == accountSlug }) else {
            throw Failure.notConnected
        }
        let targetId: String
        if scope == .allEvents {
            if let series = seriesEventId?.trimmingCharacters(in: .whitespacesAndNewlines), !series.isEmpty {
                targetId = series
            } else if let range = id.range(of: #"_\d{8}(T\d{6}Z)?$"#, options: .regularExpression) {
                let base = String(id[..<range.lowerBound])
                targetId = base.isEmpty ? id : base
            } else {
                targetId = id
            }
        } else {
            targetId = id
        }
        let token = try await validAccessToken(for: accountSlug)
        let urlStr = "\(Self.calendarBase)/calendars/\(Self.pathEscape(calendarId))/events/\(Self.pathEscape(targetId))"
        var req = URLRequest(url: URL(string: urlStr)!, timeoutInterval: 15)
        req.httpMethod = "DELETE"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        _ = try await sendChecked(req)
    }

    // MARK: - Internal helpers

    private func fetchAccountCalendars(account: DirectGoogleAccount, token: String) async throws -> [CalendarInfo] {
        var req = URLRequest(url: URL(string: "\(Self.calendarBase)/users/me/calendarList?maxResults=250")!, timeoutInterval: 15)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let data = try await sendChecked(req)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["items"] as? [[String: Any]] else {
            return []
        }
        return items.compactMap { item in
            if (item["deleted"] as? Bool) == true { return nil }
            guard let rawId = item["id"] as? String, !rawId.isEmpty else { return nil }
            return Self.calendarInfo(from: item, account: account)
        }
    }

    private func fetchCalendarEvents(
        account: DirectGoogleAccount,
        calendar: CalendarInfo,
        token: String,
        timeMin: String,
        timeMax: String
    ) async throws -> [Event] {
        var comps = URLComponents(string: "\(Self.calendarBase)/calendars/\(Self.pathEscape(calendar.id))/events")!
        comps.queryItems = [
            URLQueryItem(name: "timeMin", value: timeMin),
            URLQueryItem(name: "timeMax", value: timeMax),
            URLQueryItem(name: "singleEvents", value: "true"),
            URLQueryItem(name: "maxResults", value: "250"),
            URLQueryItem(name: "orderBy", value: "startTime"),
        ]
        var req = URLRequest(url: comps.url!, timeoutInterval: 15)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let data = try await sendChecked(req)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["items"] as? [[String: Any]] else {
            return []
        }
        return items.compactMap {
            Self.event(from: $0, account: account, calendarId: calendar.id, calendarName: calendar.name, readOnly: calendar.readOnly == true)
        }
    }

    private func validAccessToken(for accountSlug: String) async throws -> String {
        guard let acct = accounts().first(where: { $0.accountSlug == accountSlug }) else {
            throw Failure.notConnected
        }
        if acct.expiresAt > Date.now {
            return acct.accessToken
        }
        guard !acct.refreshToken.isEmpty else {
            throw Failure.httpError(401, "Refresh token missing. Please sign in to Google again.")
        }
        var form: [(String, String)] = [
            ("client_id", acct.clientId),
            ("refresh_token", acct.refreshToken),
            ("grant_type", "refresh_token"),
        ]
        if let secret = acct.clientSecret, !secret.isEmpty {
            form.append(("client_secret", secret))
        }
        var req = URLRequest(url: URL(string: Self.tokenEndpoint)!, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = formEncode(form)

        let data = try await sendChecked(req)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let newToken = json["access_token"] as? String else {
            throw Failure.httpError(401, "Could not refresh Google access token.")
        }
        let expiresIn = (json["expires_in"] as? NSNumber)?.doubleValue ?? 3600
        lock.withLock {
            var all = loadAccountsFn()
            if let idx = all.firstIndex(where: { $0.accountSlug == accountSlug }) {
                all[idx].accessToken = newToken
                all[idx].expiresAt = Date.now.addingTimeInterval(max(60, expiresIn - 60))
                saveAccountsFn(all)
            }
        }
        return newToken
    }

    private static func calendarInfo(from item: [String: Any], account: DirectGoogleAccount) -> CalendarInfo {
        let rawId = ((item["id"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let isPrimary = (item["primary"] as? Bool) == true
        let calId = isPrimary ? "primary" : rawId
        let overrideName = (item["summaryOverride"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = (item["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (overrideName?.isEmpty == false ? overrideName : (summary?.isEmpty == false ? summary : calId)) ?? calId
        let role = (item["accessRole"] as? String) ?? (isPrimary ? "owner" : "")
        let writable = role == "owner" || role == "writer"
        return CalendarInfo(
            id: calId,
            account: account.accountSlug,
            name: name,
            sourceTitle: account.sourceTitle,
            color: normalizedHex(item["backgroundColor"] as? String),
            writable: writable,
            readOnly: !writable,
            isPrimary: isPrimary,
            accessRole: role,
            provider: "google"
        )
    }

    private static func event(
        from item: [String: Any],
        account: DirectGoogleAccount,
        calendarId: String,
        calendarName: String?,
        readOnly: Bool
    ) -> Event? {
        if ((item["status"] as? String) ?? "") == "cancelled" { return nil }
        guard let id = item["id"] as? String, !id.isEmpty,
              let startDict = item["start"] as? [String: Any],
              let endDict = item["end"] as? [String: Any] else { return nil }
        let allDay = startDict["date"] != nil
        let start = (startDict["date"] as? String) ?? (startDict["dateTime"] as? String)
        let end = (endDict["date"] as? String) ?? (endDict["dateTime"] as? String)
        let notes = item["description"] as? String
        let isMirror = (notes ?? "").localizedCaseInsensitiveContains(BusyMirrorEngine.noteMarker)
        var conferenceUrl: String?
        if let entryPoints = (item["conferenceData"] as? [String: Any])?["entryPoints"] as? [[String: Any]] {
            for entry in entryPoints {
                guard (entry["entryPointType"] as? String) == "video",
                      let uri = (entry["uri"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      uri.lowercased().hasPrefix("http://") || uri.lowercased().hasPrefix("https://") else { continue }
                conferenceUrl = uri
                break
            }
        }
        if conferenceUrl == nil,
           let hangout = (item["hangoutLink"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           hangout.lowercased().hasPrefix("http://") || hangout.lowercased().hasPrefix("https://") {
            conferenceUrl = hangout
        }
        return Event(
            id: id,
            account: account.accountSlug,
            sourceTitle: account.sourceTitle,
            calendarId: calendarId,
            calendarName: calendarName,
            summary: (item["summary"] as? String) ?? "Untitled",
            location: item["location"] as? String,
            description: notes,
            conferenceUrl: conferenceUrl,
            start: start,
            end: end,
            allDay: allDay,
            eventType: item["eventType"] as? String,
            transparency: item["transparency"] as? String,
            readOnly: readOnly,
            recurringEventId: item["recurringEventId"] as? String,
            isLumettoMirror: isMirror
        )
    }

    private func sendChecked(_ req: URLRequest) async throws -> Data {
        let (data, status): (Data, Int)
        do {
            (data, status) = try await sender(req)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.network(error.localizedDescription)
        }
        guard (200...299).contains(status) else {
            let detail = String(data: data, encoding: .utf8)?.prefix(180).description ?? ""
            throw Failure.httpError(status, detail)
        }
        return data
    }

    private func jsonRequest(_ method: String, _ urlStr: String, token: String, body: [String: Any]) throws -> URLRequest {
        guard let url = URL(string: urlStr) else { throw Failure.httpError(400, "Invalid Google Calendar URL.") }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return req
    }

    private static func defaultSend(_ req: URLRequest) async throws -> (Data, Int) {
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 200
        return (data, status)
    }

    private static func loadFromKeychain() -> [DirectGoogleAccount] {
        guard let data = KeychainSecrets.readData(.googleOAuthAccounts),
              let items = try? JSONDecoder().decode([DirectGoogleAccount].self, from: data) else {
            return []
        }
        return items
    }

    private static func saveToKeychain(_ items: [DirectGoogleAccount]) {
        if items.isEmpty {
            KeychainSecrets.delete(.googleOAuthAccounts)
        } else if let data = try? JSONEncoder().encode(items) {
            KeychainSecrets.writeData(data, for: .googleOAuthAccounts)
        }
    }

    private func persistCalendarsCacheLocked() {
        guard let defaults else { return }
        if let data = try? JSONEncoder().encode(calendarsCache) {
            defaults.set(data, forKey: cacheKey)
        }
    }

    private func formEncode(_ pairs: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let str = pairs.map { k, v in
            let ek = k.addingPercentEncoding(withAllowedCharacters: allowed) ?? k
            let ev = v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
        return Data(str.utf8)
    }

    private static func pathEscape(_ raw: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }

    private static func normalizedHex(_ raw: String?) -> String? {
        guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              s.count == 7, s.hasPrefix("#"),
              UInt32(s.dropFirst(), radix: 16) != nil else { return nil }
        return s
    }

    public static func foregroundHex(for backgroundHex: String) -> String {
        let h = backgroundHex.dropFirst()
        guard h.count == 6, let val = UInt32(h, radix: 16) else { return "#ffffff" }
        let r = Double((val >> 16) & 0xff)
        let g = Double((val >> 8) & 0xff)
        let b = Double(val & 0xff)
        let lum = 0.299 * r + 0.587 * g + 0.114 * b
        return lum > 155 ? "#000000" : "#ffffff"
    }

    private static func dayString(_ date: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func randomBase64URL(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return base64URL(Data(bytes))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
