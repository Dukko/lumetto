import Foundation
import WebKit

/// The server in use. Read once, and again after it is changed in Settings.
public var serverURL: URL { API.credentials.serverURL }

public struct ServerError: LocalizedError {
    public let errorDescription: String?
    public var status: Int? = nil
    public init(errorDescription: String?, status: Int? = nil) {
        self.errorDescription = errorDescription
        self.status = status
    }
}
public struct NeedsSignIn: LocalizedError {
    public init() {}
    public var errorDescription: String? { "Sign in to continue." }
}

private final class SameHostRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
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

public enum API {
    private static let redirectDelegate = SameHostRedirectDelegate()
    private static let session = URLSession(configuration: .ephemeral, delegate: redirectDelegate, delegateQueue: nil)

    nonisolated(unsafe) private static var held: Credentials?
    /// The saved sign-in, token and address.
    public static var credentials: Credentials { held ?? reread() }
    @discardableResult
    public static func reread() -> Credentials {
        let found = SessionStore.shared.load()
        held = found
        return found
    }
    /// Saves a change to what is stored and takes it up.
    public static func update(_ change: (inout Credentials) -> Void) {
        let store = SessionStore.shared
        var new = store.load()
        change(&new)
        store.save(new)
        held = new
    }

    /// What this app calls itself when syncing with the server.
    #if os(macOS)
    public static let device = "mac"
    #else
    public static let device = "iphone"
    #endif

    public static func escape(_ part: String) -> String {
        part.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-_.~")))!
    }

    @MainActor
    public static func testConnection(timeout: TimeInterval = 15) async throws {
        _ = try await send("GET", "/overview", query: ["days": "1"], timeout: timeout)
    }

    @MainActor
    public static func send(_ method: String, _ path: String, query: [String: String] = [:],
                     body: [String: Any]? = nil, timeout: TimeInterval = 60) async throws -> Data {
        var request = await request(method, path, query: query)
        request.timeoutInterval = timeout
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return try await perform(request).data
    }

    /// The dashboard payload, or nil data when it hasn't changed since `etag`.
    @MainActor
    public static func overview(query: [String: String], etag: String?) async throws -> (data: Data?, etag: String?) {
        var request = await request("GET", "/overview", query: query)
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let (data, http) = try await perform(request)
        // A proxy may mark the tag weak; the server compares it exactly.
        let tag = http.value(forHTTPHeaderField: "ETag")?.replacingOccurrences(of: "W/", with: "")
        return (http.statusCode == 304 ? nil : data, tag ?? etag)
    }

    @MainActor
    private static func perform(_ request: URLRequest) async throws -> (data: Data, response: HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        let http = response as! HTTPURLResponse
        // Cloudflare Access answers an unsigned request by redirecting to its login page.
        if Shared.isSignedOut(http, data, server: serverURL) {
            throw NeedsSignIn()
        }
        guard (200..<300).contains(http.statusCode) || http.statusCode == 304 else {
            let detail = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["detail"] as? String
            throw ServerError(errorDescription: detail ?? "Server returned \(http.statusCode)", status: http.statusCode)
        }
        return (data, http)
    }

    /// Posts, then calls `onEvent` for each event the server streams back.
    @MainActor
    public static func events(_ path: String, body: [String: Any],
                       onEvent: (String, [String: Any]) -> Void) async throws {
        var request = await request("POST", path)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        // The server can be quiet for a while as it looks things up.
        request.timeoutInterval = 180
        let (bytes, response) = try await session.bytes(for: request)
        let http = response as! HTTPURLResponse
        guard http.statusCode == 200, http.url?.host() == serverURL.host() else {
            // The body says whether a 403 is the login wall or a refusal of this request.
            var body = Data()
            for try await byte in bytes.prefix(4096) { body.append(byte) }
            if Shared.isSignedOut(http, body, server: serverURL) { throw NeedsSignIn() }
            let detail = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["detail"] as? String
            throw ServerError(errorDescription: detail ?? "Server returned \(http.statusCode)", status: http.statusCode)
        }
        var event = ""
        // `lines` skips the blank line between events, so each "data:" closes one.
        for try await line in bytes.lines {
            if line.hasPrefix("event: ") { event = String(line.dropFirst(7)) }
            else if line.hasPrefix("data: "),
                    let data = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(6).utf8)) as? [String: Any] {
                onEvent(event, data)
            }
        }
    }

    /// Calls `onChange` each time the server says its data changed. Returns when the stream drops.
    @MainActor
    public static func listen(usage: () -> Void = {}, preferences: () -> Void = {},
                       _ onChange: () -> Void) async throws {
        let (bytes, response) = try await session.bytes(for: await request("GET", "/stream"))
        let http = response as! HTTPURLResponse
        guard http.statusCode == 200, http.url?.host() == serverURL.host() else { return }
        for try await line in bytes.lines {
            if line == "event: sync" { onChange() }
            if line == "event: obsidian-usage" { usage() }
            if line == "event: preferences" { preferences() }
        }
    }

    @MainActor
    private static func request(_ method: String, _ path: String, query: [String: String] = [:]) async -> URLRequest {
        var components = URLComponents(url: serverURL, resolvingAgainstBaseURL: false)!
        components.percentEncodedPath = "/api/v1" + path
        if !query.isEmpty {
            // Encode "+" too, so time zone offsets survive the trip.
            components.percentEncodedQuery = query.map { "\($0.key)=\(escape($0.value))" }.joined(separator: "&")
        }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        let creds = credentials
        if creds.hasCFAccessServiceToken {
            Credentials(
                token: creds.token,
                cfAccessClientId: creds.cfAccessClientId,
                cfAccessClientSecret: creds.cfAccessClientSecret
            ).sign(&request)
            return request
        }
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
            .filter { serverURL.host()!.hasSuffix($0.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))) }
        if !cookies.isEmpty {
            for (field, value) in HTTPCookie.requestHeaderFields(with: cookies) {
                request.setValue(value, forHTTPHeaderField: field)
            }
        } else if let savedCookie = creds.cookie {
            request.setValue(savedCookie, forHTTPHeaderField: "Cookie")
        }
        Credentials(token: creds.token).sign(&request)
        return request
    }
}
