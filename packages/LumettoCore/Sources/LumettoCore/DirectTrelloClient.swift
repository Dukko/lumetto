// Direct Trello REST client talking to api.trello.com using Keychain API key + token.
// Enables full Trello board/card/checklist support in Local-First mode with zero server.
import Foundation

public struct DirectTrelloClient: Sendable {
    public enum Failure: LocalizedError, Sendable {
        case notConfigured
        case httpError(Int, String)

        public var errorDescription: String? {
            switch self {
            case .notConfigured: "Add your Trello API key and token in Settings to connect Trello."
            case .httpError(let code, let detail): "Trello error (\(code)): \(detail)"
            }
        }
    }

    private let session: URLSession
    private let baseURL = URL(string: "https://api.trello.com/1")!

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public var isConfigured: Bool {
        KeychainSecrets.readString(.trelloAPIKey) != nil && KeychainSecrets.readString(.trelloToken) != nil
    }

    private func authQuery() throws -> [URLQueryItem] {
        guard let key = KeychainSecrets.readString(.trelloAPIKey),
              let token = KeychainSecrets.readString(.trelloToken) else {
            throw Failure.notConfigured
        }
        return [URLQueryItem(name: "key", value: key), URLQueryItem(name: "token", value: token)]
    }

    private func request(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: [String: Any]? = nil
    ) async throws -> Data {
        var comps = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        comps.queryItems = try authQuery() + query
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        req.timeoutInterval = 30
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await session.data(for: req)
        let http = response as! HTTPURLResponse
        guard (200..<300).contains(http.statusCode) else {
            let text = String(data: data, encoding: .utf8) ?? "Request failed"
            throw Failure.httpError(http.statusCode, String(text.prefix(180)))
        }
        return data
    }

    // MARK: - Trello API DTOs

    private struct RawBoard: Decodable {
        var id: String
        var name: String
        var lists: [RawList]?
    }

    private struct RawList: Decodable {
        var id: String
        var name: String
    }

    private struct RawCheckItem: Decodable {
        var id: String
        var name: String?
        var state: String?
    }

    private struct RawChecklist: Decodable {
        var id: String
        var name: String?
        var checkItems: [RawCheckItem]?
    }

    private struct RawCard: Decodable {
        var id: String
        var name: String?
        var desc: String?
        var due: String?
        var dueComplete: Bool?
        var idBoard: String?
        var idList: String?
        var shortUrl: String?
        var checklists: [RawChecklist]?
    }

    // MARK: - Operations

    public func fetchAll() async throws -> TrelloData {
        guard isConfigured else {
            return TrelloData(boards: [], cards: [], error: nil, code: nil)
        }
        let boardsData = try await request(
            method: "GET",
            path: "members/me/boards",
            query: [
                URLQueryItem(name: "filter", value: "open"),
                URLQueryItem(name: "fields", value: "id,name"),
                URLQueryItem(name: "lists", value: "open"),
                URLQueryItem(name: "list_fields", value: "id,name"),
            ]
        )
        let rawBoards = try JSONDecoder().decode([RawBoard].self, from: boardsData)
        let boards = rawBoards.map { b in
            Board(id: b.id, name: b.name, lists: (b.lists ?? []).map { BoardList(id: $0.id, name: $0.name) })
        }

        let boardNames = Dictionary(uniqueKeysWithValues: boards.map { ($0.id, $0.name) })
        var listNames: [String: String] = [:]
        for b in boards {
            for l in b.lists ?? [] { listNames[l.id] = l.name }
        }

        var allCards: [Card] = []
        try await withThrowingTaskGroup(of: [Card].self) { group in
            for b in boards {
                group.addTask {
                    let data = try await self.request(
                        method: "GET",
                        path: "boards/\(b.id)/cards",
                        query: [
                            URLQueryItem(name: "filter", value: "open"),
                            URLQueryItem(name: "fields", value: "id,name,desc,due,dueComplete,idBoard,idList,shortUrl"),
                            URLQueryItem(name: "checklists", value: "all"),
                        ]
                    )
                    let rawCards = try JSONDecoder().decode([RawCard].self, from: data)
                    return rawCards.map { c in
                        let checklists: [Checklist] = (c.checklists ?? []).map { cl in
                            Checklist(
                                id: cl.id,
                                name: cl.name,
                                items: (cl.checkItems ?? []).map { item in
                                    CheckItem(id: item.id, name: item.name, complete: item.state == "complete")
                                }
                            )
                        }
                        let allItems = checklists.flatMap { $0.items ?? [] }
                        let done = allItems.filter { $0.complete == true }.count
                        let total = allItems.count
                        return Card(
                            id: c.id,
                            name: c.name,
                            desc: c.desc,
                            due: c.due,
                            dueComplete: c.dueComplete,
                            boardId: c.idBoard,
                            boardName: c.idBoard.flatMap { boardNames[$0] },
                            listId: c.idList,
                            listName: c.idList.flatMap { listNames[$0] },
                            checklists: checklists.isEmpty ? nil : checklists,
                            checkDone: total > 0 ? done : nil,
                            checkTotal: total > 0 ? total : nil,
                            shortUrl: c.shortUrl
                        )
                    }
                }
            }
            for try await batch in group {
                allCards.append(contentsOf: batch)
            }
        }
        return TrelloData(boards: boards, cards: allCards, error: nil, code: nil)
    }

    @discardableResult
    public func createCard(name: String, listId: String, desc: String? = nil, due: String? = nil) async throws -> String {
        var body: [String: Any] = ["name": name, "idList": listId]
        if let desc, !desc.isEmpty { body["desc"] = desc }
        if let due, !due.isEmpty { body["due"] = due }
        let data = try await request(method: "POST", path: "cards", body: body)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return obj?["id"] as? String ?? ""
    }

    public func updateCard(id: String, fields: [String: Any]) async throws {
        var mapped: [String: Any] = [:]
        for (k, v) in fields {
            if k == "listId" { mapped["idList"] = v }
            else { mapped[k] = v }
        }
        _ = try await request(method: "PUT", path: "cards/\(id)", body: mapped)
    }

    public func toggleCheckItem(cardId: String, checkItemId: String, complete: Bool) async throws {
        _ = try await request(
            method: "PUT",
            path: "cards/\(cardId)/checkItem/\(checkItemId)",
            body: ["state": complete ? "complete" : "incomplete"]
        )
    }
}
