import Foundation
import XCTest
@testable import LumettoCore

final class DirectGoogleCalendarTests: XCTestCase {
    private final class MemoryStore: @unchecked Sendable {
        var accounts: [DirectGoogleAccount] = []
    }

    private func makeClient(
        memory: MemoryStore,
        sender: @escaping DirectGoogleCalendarClient.RequestSender
    ) -> DirectGoogleCalendarClient {
        DirectGoogleCalendarClient(
            defaults: nil,
            sender: sender,
            loadAccounts: { memory.accounts },
            saveAccounts: { memory.accounts = $0 }
        )
    }

    private func jsonData(_ obj: Any) -> Data {
        try! JSONSerialization.data(withJSONObject: obj)
    }

    func testRedirectInfoAndPKCESession() throws {
        let info = DirectGoogleCalendarClient.redirectInfo(forClientID: "12345-abc.apps.googleusercontent.com")
        XCTAssertEqual(info?.scheme, "com.googleusercontent.apps.12345-abc")
        XCTAssertEqual(info?.redirectURI, "com.googleusercontent.apps.12345-abc:/oauth2redirect")
        XCTAssertNil(DirectGoogleCalendarClient.redirectInfo(forClientID: "invalid-client-id"))

        let session = try DirectGoogleCalendarClient.makePKCESession(clientId: "12345-abc.apps.googleusercontent.com")
        let comps = URLComponents(url: session.authURL, resolvingAgainstBaseURL: false)!
        let q = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(q["code_challenge_method"], "S256")
        XCTAssertEqual(q["access_type"], "offline")
        XCTAssertEqual(q["state"], session.state)
        XCTAssertTrue((q["scope"] ?? "").contains("https://www.googleapis.com/auth/calendar"))
    }

    func testCompleteSignInAndStateMismatch() async throws {
        let memory = MemoryStore()
        let client = makeClient(memory: memory) { req in
            let url = req.url!.absoluteString
            if url.contains("oauth2.googleapis.com/token") {
                return (self.jsonData([
                    "access_token": "acc-1",
                    "refresh_token": "ref-1",
                    "expires_in": 3600,
                ]), 200)
            }
            if url.contains("userinfo") {
                return (self.jsonData([
                    "email": "User@Example.com",
                    "name": "Test User",
                ]), 200)
            }
            return (Data(), 404)
        }

        let session = try DirectGoogleCalendarClient.makePKCESession(clientId: "12345-abc.apps.googleusercontent.com")

        // State mismatch rejected
        let badCallback = URL(string: "\(session.redirectURI)?code=abc&state=wrong")!
        do {
            _ = try await client.completeSignIn(callbackURL: badCallback, session: session)
            XCTFail("Expected stateMismatch")
        } catch let err as DirectGoogleCalendarClient.Failure {
            XCTAssertEqual(err, .stateMismatch)
        }

        let okCallback = URL(string: "\(session.redirectURI)?code=abc&state=\(session.state)")!
        let account = try await client.completeSignIn(callbackURL: okCallback, session: session)
        XCTAssertEqual(account.email, "user@example.com")
        XCTAssertEqual(account.accountSlug, "gcal-user-example-com")
        XCTAssertEqual(client.accounts().count, 1)
    }

    func testCalendarCRUDAndGuards() async throws {
        let memory = MemoryStore()
        let account = DirectGoogleAccount(
            email: "alice@example.com",
            accessToken: "valid-token",
            refreshToken: "ref-token",
            expiresAt: Date.now.addingTimeInterval(3600),
            clientId: "123-abc.apps.googleusercontent.com"
        )
        memory.accounts = [account]

        final class Log: @unchecked Sendable {
            var entries: [String] = []
        }
        let log = Log()

        let client = makeClient(memory: memory) { req in
            let method = req.httpMethod ?? "GET"
            let url = req.url!.absoluteString
            log.entries.append("\(method) \(url)")

            if method == "GET" && url.contains("/users/me/calendarList?") {
                return (self.jsonData([
                    "items": [
                        ["id": "alice@example.com", "summary": "Alice", "primary": true, "accessRole": "owner", "backgroundColor": "#6ba07d"],
                        ["id": "shared@group.calendar.google.com", "summary": "Team", "primary": false, "accessRole": "reader", "backgroundColor": "#6f9fcf"],
                    ]
                ]), 200)
            }
            if method == "POST" && url.hasSuffix("/calendars") {
                return (self.jsonData(["id": "new-cal-id", "summary": "Deep Work"]), 200)
            }
            if method == "PATCH" && url.contains("/users/me/calendarList/new-cal-id") {
                return (self.jsonData(["id": "new-cal-id", "summary": "Deep Work", "accessRole": "owner", "backgroundColor": "#d49a3a"]), 200)
            }
            if method == "POST" && url.contains("/users/me/calendarList") {
                return (self.jsonData(["id": "holidays@group.v.calendar.google.com", "summaryOverride": "Holidays", "accessRole": "reader"]), 200)
            }
            if method == "GET" && url.contains("/users/me/calendarList/new-cal-id") {
                return (self.jsonData(["id": "new-cal-id", "summary": "Deep Work", "accessRole": "owner", "primary": false]), 200)
            }
            if method == "PATCH" && url.contains("/calendars/new-cal-id") {
                return (self.jsonData(["id": "new-cal-id", "summary": "Focus"]), 200)
            }
            if method == "GET" && url.contains("/users/me/calendarList/shared-id") {
                return (self.jsonData(["id": "shared-id", "summary": "Shared", "accessRole": "reader", "primary": false]), 200)
            }
            if method == "DELETE" && (url.contains("/users/me/calendarList/shared-id") || url.contains("/calendars/new-cal-id")) {
                return (Data(), 204)
            }
            return (Data(), 404)
        }

        let listed = await client.listCalendars()
        XCTAssertEqual(listed.count, 2)
        XCTAssertEqual(listed.first?.isPrimary, true)
        XCTAssertEqual(listed.first?.isGoogleManaged, true)
        XCTAssertEqual(listed.last?.accessRole, "reader")

        let created = try await client.createCalendar(accountSlug: account.accountSlug, title: "Deep Work", colorHex: "#d49a3a")
        XCTAssertEqual(created.id, "new-cal-id")
        XCTAssertEqual(created.color, "#d49a3a")
        XCTAssertTrue(log.entries.contains { $0.contains("colorRgbFormat=true") })

        let sub = try await client.subscribeCalendar(accountSlug: account.accountSlug, calendarId: "holidays@group.v.calendar.google.com", title: "Holidays", colorHex: nil)
        XCTAssertEqual(sub.name, "Holidays")

        let updated = try await client.updateCalendar(accountSlug: account.accountSlug, calendarId: "new-cal-id", title: "Focus", colorHex: "#d49a3a")
        XCTAssertEqual(updated.provider, "google")
        XCTAssertTrue(log.entries.contains { $0.hasPrefix("PATCH ") && $0.contains("/calendars/new-cal-id") })

        // Primary deletion rejected
        do {
            try await client.deleteCalendar(accountSlug: account.accountSlug, calendarId: "primary", permanent: false)
            XCTFail("Expected cannotDeletePrimary")
        } catch let err as DirectGoogleCalendarClient.Failure {
            XCTAssertEqual(err, .cannotDeletePrimary)
        }

        // Reader permanent delete rejected
        do {
            try await client.deleteCalendar(accountSlug: account.accountSlug, calendarId: "shared-id", permanent: true)
            XCTFail("Expected notOwner")
        } catch let err as DirectGoogleCalendarClient.Failure {
            XCTAssertEqual(err, .notOwner)
        }

        // Reader unsubscribe succeeds
        try await client.deleteCalendar(accountSlug: account.accountSlug, calendarId: "shared-id", permanent: false)
        // Owner permanent delete succeeds
        try await client.deleteCalendar(accountSlug: account.accountSlug, calendarId: "new-cal-id", permanent: true)
    }
}
