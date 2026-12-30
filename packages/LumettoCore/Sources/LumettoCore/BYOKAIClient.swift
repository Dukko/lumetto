// Direct BYOK AI client (OpenAI, Anthropic Messages, Ollama, Custom OpenAI-compatible)
// plus optional on-device Apple Foundation Models fallback. Zero consumer-subscription wrapping.
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

public enum AIProviderKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case appleOnDevice = "apple"
    case openai = "openai"
    case anthropic = "anthropic"
    case ollama = "ollama"
    case custom = "custom"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .appleOnDevice: "Apple Intelligence (On-Device)"
        case .openai: "OpenAI"
        case .anthropic: "Anthropic"
        case .ollama: "Ollama (Local)"
        case .custom: "Custom OpenAI-Compatible"
        }
    }

    public var requiresAPIKey: Bool {
        switch self {
        case .appleOnDevice, .ollama: false
        case .openai, .anthropic, .custom: true
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .appleOnDevice: ""
        case .openai: "https://api.openai.com/v1"
        case .anthropic: "https://api.anthropic.com"
        case .ollama: "http://localhost:11434/v1"
        case .custom: "https://api.openai.com/v1"
        }
    }

    public var defaultModel: String {
        switch self {
        case .appleOnDevice: "apple-foundation-on-device"
        case .openai: "gpt-4o-mini"
        case .anthropic: "claude-sonnet-4-20250514"
        case .ollama: "llama3.2"
        case .custom: "gpt-4o-mini"
        }
    }

    public var suggestedModels: [String] {
        switch self {
        case .appleOnDevice: ["apple-foundation-on-device"]
        case .openai: ["gpt-4o-mini", "gpt-4.1-mini", "gpt-4.1", "o4-mini"]
        case .anthropic: ["claude-sonnet-4-20250514", "claude-3-7-sonnet-latest", "claude-3-5-haiku-latest"]
        case .ollama: ["llama3.2", "qwen2.5", "mistral", "gemma3"]
        case .custom: ["gpt-4o-mini"]
        }
    }
}

public struct BYOKAIConfig: Codable, Equatable, Sendable {
    public var provider: AIProviderKind
    public var baseURL: String
    public var model: String

    public init(
        provider: AIProviderKind = .appleOnDevice,
        baseURL: String = "",
        model: String = ""
    ) {
        self.provider = provider
        self.baseURL = baseURL
        self.model = model
    }

    public var effectiveBaseURL: String {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? provider.defaultBaseURL : trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    public var effectiveModel: String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? provider.defaultModel : trimmed
    }

    private static let key = "lumetto.byok.ai.config"

    public static func load() -> BYOKAIConfig {
        UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(BYOKAIConfig.self, from: $0) }
            ?? BYOKAIConfig()
    }

    public func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}

public struct AIChatMessage: Codable, Equatable, Sendable {
    public var role: String // "system", "user", "assistant"
    public var content: String

    public init(role: String, content: String) {
        self.role = role
        self.content = content
    }
}

public struct BYOKAIClient: Sendable {
    public enum Failure: LocalizedError, Sendable {
        case missingAPIKey(String)
        case invalidEndpoint(String)
        case onDeviceUnavailable
        case httpError(Int, String)
        case emptyResponse

        public var errorDescription: String? {
            switch self {
            case .missingAPIKey(let provider):
                "Add your \(provider) API key in Settings → AI Assistant to continue."
            case .invalidEndpoint(let url):
                "Invalid AI endpoint URL: \(url)"
            case .onDeviceUnavailable:
                "Apple Intelligence on-device model is unavailable on this device. Choose OpenAI, Anthropic, or Ollama in Settings."
            case .httpError(let code, let msg):
                "AI provider returned HTTP \(code): \(msg)"
            case .emptyResponse:
                "The model returned an empty reply."
            }
        }
    }

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public static var isOnDeviceAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            return SystemLanguageModel.default.isAvailable
        }
        #endif
        return false
    }

    public func isConfigured(_ config: BYOKAIConfig = .load()) -> Bool {
        switch config.provider {
        case .appleOnDevice:
            return Self.isOnDeviceAvailable
        case .ollama:
            return !config.effectiveBaseURL.isEmpty
        case .openai, .anthropic, .custom:
            return KeychainSecrets.readString(.aiAPIKey) != nil
        }
    }

    public func complete(
        messages: [AIChatMessage],
        systemPrompt: String,
        config: BYOKAIConfig = .load(),
        apiKeyOverride: String? = nil
    ) async throws -> String {
        switch config.provider {
        case .appleOnDevice:
            return try await completeOnDevice(messages: messages, systemPrompt: systemPrompt)
        case .anthropic:
            let key = apiKeyOverride ?? KeychainSecrets.readString(.aiAPIKey)
            guard let key, !key.isEmpty else { throw Failure.missingAPIKey(config.provider.title) }
            return try await completeAnthropic(messages: messages, systemPrompt: systemPrompt, config: config, apiKey: key)
        case .openai, .ollama, .custom:
            let key = apiKeyOverride ?? KeychainSecrets.readString(.aiAPIKey)
            if config.provider.requiresAPIKey && (key == nil || key?.isEmpty == true) {
                throw Failure.missingAPIKey(config.provider.title)
            }
            return try await completeOpenAICompatible(messages: messages, systemPrompt: systemPrompt, config: config, apiKey: key)
        }
    }

    /// Drafts a brief, scannable Markdown meeting prep note using the configured BYOK provider or on-device Apple Foundation Model.
    public func draftMeetingPrep(
        eventTitle: String,
        eventDate: String,
        eventTimeRange: String? = nil,
        attendees: [String],
        eventDescription: String,
        relatedNotes: [(title: String, snippet: String)],
        openTasks: [String],
        config: BYOKAIConfig = .load()
    ) async throws -> String {
        var contextLines: [String] = [
            "Meeting: \(eventTitle)",
            "Date: \(eventDate)",
        ]
        if let range = eventTimeRange?.trimmingCharacters(in: .whitespacesAndNewlines), !range.isEmpty {
            contextLines.append("Time: \(range)")
        }
        if !attendees.isEmpty { contextLines.append("Attendees: \(attendees.prefix(12).joined(separator: ", "))") }
        if !eventDescription.isEmpty { contextLines.append("Description: \(String(eventDescription.prefix(600)))") }
        if !relatedNotes.isEmpty {
            contextLines.append("\nRelated vault notes:")
            for note in relatedNotes.prefix(5) {
                contextLines.append("- \(note.title): \(String(note.snippet.prefix(240)))")
            }
        }
        if !openTasks.isEmpty {
            contextLines.append("\nOpen tasks:")
            for task in openTasks.prefix(10) {
                contextLines.append("- \(task)")
            }
        }
        let system = """
        You are Lumetto's calm meeting-prep assistant. Output ONLY a brief, scannable Markdown prep note body (no YAML frontmatter, no H1 `# ` title heading, no preamble or closing remarks):
        1. First line: one compact header line: `<Topic>: <day>, <start–end>, with <first names>`.
        2. Next line: `Goal: <single sentence on what to walk out of the meeting with.>`
        3. Blank line, then a short numbered agenda (`1.` through `6.` max, typically 3–6 items):
           - Keep each item to 1–2 plain, conversational sentences.
           - Add a brief `(X min)` time budget matching the meeting's actual duration when known.
           - Fold key question(s) directly into the agenda item they belong to — never list questions separately.
        4. Optional `Good to know:` at the bottom (omit if nothing truly essential):
           - 2–4 ultra-short single-line bullets (hard dates, ticket IDs, prior decision, or parallel constraint).
           - Do not repeat agenda items or write multi-sentence paragraphs.
        Style & length rules:
        - Do NOT add separate `## Context`, `## Key Questions`, `## Questions`, or speculative pre-meeting `## Action Items` sections.
        - Target ~150–250 words total (hard cap ~300 words) in plain, conversational prose.
        - Stay strictly factual to the provided context; never invent attendee names, tickets, dates, or decisions.
        """
        return try await complete(
            messages: [AIChatMessage(role: "user", content: contextLines.joined(separator: "\n"))],
            systemPrompt: system,
            config: config
        )
    }

    // MARK: - Providers

    private func completeOnDevice(messages: [AIChatMessage], systemPrompt: String) async throws -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            guard SystemLanguageModel.default.isAvailable else { throw Failure.onDeviceUnavailable }
            let session = LanguageModelSession(instructions: systemPrompt)
            let prompt = messages.map { "\($0.role.capitalized): \($0.content)" }.joined(separator: "\n\n")
            let response = try await session.respond(to: prompt)
            let text = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw Failure.emptyResponse }
            return text
        }
        #endif
        throw Failure.onDeviceUnavailable
    }

    private func completeOpenAICompatible(
        messages: [AIChatMessage],
        systemPrompt: String,
        config: BYOKAIConfig,
        apiKey: String?
    ) async throws -> String {
        let base = config.effectiveBaseURL
        let endpointString = base.hasSuffix("/chat/completions") ? base : "\(base)/chat/completions"
        guard let url = URL(string: endpointString) else { throw Failure.invalidEndpoint(endpointString) }

        var payloadMessages: [[String: String]] = [["role": "system", "content": systemPrompt]]
        for m in messages {
            payloadMessages.append(["role": m.role, "content": m.content])
        }
        let payload: [String: Any] = [
            "model": config.effectiveModel,
            "messages": payloadMessages,
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: req)
        let http = response as! HTTPURLResponse
        guard (200..<300).contains(http.statusCode) else {
            let detail = Self.extractErrorDetail(from: data) ?? "Request failed"
            throw Failure.httpError(http.statusCode, detail)
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let choices = json?["choices"] as? [[String: Any]]
        let message = choices?.first?["message"] as? [String: Any]
        let text = (message?["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else { throw Failure.emptyResponse }
        return text
    }

    private func completeAnthropic(
        messages: [AIChatMessage],
        systemPrompt: String,
        config: BYOKAIConfig,
        apiKey: String
    ) async throws -> String {
        let base = config.effectiveBaseURL
        let endpointString = base.hasSuffix("/v1/messages") ? base : "\(base)/v1/messages"
        guard let url = URL(string: endpointString) else { throw Failure.invalidEndpoint(endpointString) }

        let payloadMessages = messages.filter { $0.role != "system" }.map {
            ["role": $0.role, "content": $0.content]
        }
        let payload: [String: Any] = [
            "model": config.effectiveModel,
            "max_tokens": 2048,
            "system": systemPrompt,
            "messages": payloadMessages,
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: req)
        let http = response as! HTTPURLResponse
        guard (200..<300).contains(http.statusCode) else {
            let detail = Self.extractErrorDetail(from: data) ?? "Request failed"
            throw Failure.httpError(http.statusCode, detail)
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let contentBlocks = json?["content"] as? [[String: Any]] ?? []
        let text = contentBlocks
            .filter { ($0["type"] as? String) == "text" }
            .compactMap { $0["text"] as? String }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Failure.emptyResponse }
        return text
    }

    private static func extractErrorDetail(from data: Data) -> String? {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = json["error"] as? [String: Any], let msg = err["message"] as? String {
                return msg
            }
            if let msg = json["message"] as? String { return msg }
            if let msg = json["detail"] as? String { return msg }
        }
        let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw?.isEmpty == true ? nil : String(raw!.prefix(200))
    }
}
