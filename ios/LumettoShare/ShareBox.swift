import Foundation

/// What the share sheet gets from the app, and how it saves what the phone can't save itself.
/// The App Group folder is described in `Shared.swift`, the sign-in in `SessionStore.swift`.
private final class ShareRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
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

enum ShareBox {
    /// Saved: the server has it. Queued: the app sends it the next time it is opened.
    enum Outcome { case saved, queued }

    private static let redirectDelegate = ShareRedirectDelegate()
    private static let urlSession = URLSession(configuration: .ephemeral, delegate: redirectDelegate, delegateQueue: nil)

    private struct ServerError: LocalizedError { let errorDescription: String? }

    private static let defaults = UserDefaults(suiteName: Shared.group)

    /// The Trello lists from the app's last load, without the ones switched off in the app.
    static var boards: [Board] {
        struct Saved: Decodable { var trello: TrelloData? }
        let prefs = Shared.read(Shared.Prefs.self, .prefs) ?? Shared.Prefs()
        return (Shared.read(Saved.self, .overview)?.trello?.boards ?? []).compactMap { board in
            var board = board
            board.lists = (board.lists ?? []).filter { prefs.isShown("list:" + $0.id) }
            return board.lists?.isEmpty == false ? board : nil
        }
    }

    /// The list used last time, or else the first one.
    static func lastCardList(in boards: [Board]) -> String {
        let ids = boards.flatMap { $0.lists ?? [] }.map(\.id)
        let last = defaults?.string(forKey: "shareCardList")
        return ids.first { $0 == last } ?? ids.first ?? ""
    }

    static func remember(cardList: String) { defaults?.set(cardList, forKey: "shareCardList") }

    static func add(_ path: String, _ body: [String: Any]) async throws -> Outcome {
        let saved = SessionStore.shared.load()
        guard saved.cookie != nil || saved.token != nil || saved.hasCFAccessServiceToken else { return try queue(path, body) }
        let server = saved.serverURL
        var request = URLRequest(url: URL(string: "/api/v1" + path, relativeTo: server)!, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        saved.sign(&request)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        do {
            let (data, response) = try await urlSession.data(for: request)
            let http = response as! HTTPURLResponse
            // Cloudflare Access answers an unsigned request by redirecting to its login page.
            if Shared.isSignedOut(http, data, server: server) {
                return try queue(path, body)
            }
            guard (200..<300).contains(http.statusCode) else {
                let detail = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["detail"] as? String
                throw ServerError(errorDescription: detail ?? "Server returned \(http.statusCode)")
            }
            return .saved
        } catch let error as URLError where [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost,
                                             .dnsLookupFailed, .dataNotAllowed].contains(error.code) {
            // Only when the request can't have arrived, so nothing is added twice.
            return try queue(path, body)
        }
    }

    /// One file per item in `Shared.shareInbox`, which the app's outbox takes in.
    private static func queue(_ path: String, _ body: [String: Any]) throws -> Outcome {
        guard let folder = Shared.shareInbox else {
            throw ServerError(errorDescription: "Open Lumetto and sign in, then share again.")
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = UUID().uuidString
        let item: [String: Any] = ["id": id, "method": "POST", "path": path, "body": body]
        try JSONSerialization.data(withJSONObject: item)
            .write(to: folder.appendingPathComponent(id + ".json"),
                   options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return .queued
    }
}
