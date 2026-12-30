// AI Assistant: Local-First BYOK (Apple Foundation Models on-device, OpenAI, Anthropic, Ollama, Custom)
// or Self-Hosted server agent. Gated by Lumetto Pro (`ai_assistant`).
// Shared with the iOS app. Conversation is kept in memory only.
import SwiftUI

struct AgentStatus: Decodable {
    struct Model: Decodable, Identifiable {
        var id: String
        var provider: String?
        var providerLabel: String?
        var providerName: String { providerLabel ?? "AI Provider" }
    }
    var configured: Bool?
    var proxyError: String?
    var defaultModel: String?
    var models: [Model]?
}

/// A change the assistant wants to make. Nothing happens until approved.
struct AgentAction: Identifiable {
    enum State: Equatable { case pending, applying, applied, dismissed, failed(String) }
    let id = UUID()
    let tool: String
    let label: String
    let summary: String
    let details: String
    let destructive: Bool
    let preview: String?
    let args: [String: Any]
    var state = State.pending
    var link: URL?

    init?(_ json: [String: Any]) {
        guard let tool = json["tool"] as? String else { return nil }
        self.tool = tool
        label = json["label"] as? String ?? "Change"
        summary = json["summary"] as? String ?? ""
        details = json["details"] as? String ?? ""
        destructive = json["destructive"] as? Bool ?? false
        preview = json["preview"] as? String
        args = json["args"] as? [String: Any] ?? [:]
    }

    init(tool: String, label: String, summary: String, details: String, destructive: Bool = false, preview: String? = nil, args: [String: Any] = [:]) {
        self.tool = tool
        self.label = label
        self.summary = summary
        self.details = details
        self.destructive = destructive
        self.preview = preview
        self.args = args
    }

    func text(_ key: String) -> String? {
        (args[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    static func isPrepNoteTool(_ name: String) -> Bool {
        name == "propose_create_prep_note" || name == "propose_create_obsidian_prep_note"
    }

    var icon: String {
        switch tool {
        case "propose_create_event": "calendar.badge.plus"
        case "propose_update_event": "calendar.badge.clock"
        case "propose_delete_event": "trash"
        case "propose_create_reminder": "plus.circle"
        case "propose_complete_reminder": "checkmark.circle"
        case let name where Self.isPrepNoteTool(name): "doc.badge.plus"
        default: "rectangle.stack.badge.plus"
        }
    }
}

struct AgentMessage: Identifiable {
    let id = UUID()
    let mine: Bool
    var shown: String
    var sent: String?
    var steps: [String] = []
    var actions: [AgentAction] = []

    var history: String {
        var text = sent ?? shown
        for action in actions {
            let outcome = switch action.state {
            case .applied: "approved and done"
            case .dismissed: "dismissed"
            default: "not applied yet"
            }
            text += "\n[Proposed: \(action.label) “\(action.summary)”, \(outcome)]"
        }
        return text
    }
}

@MainActor
final class AgentModel: ObservableObject {
    static let shared = AgentModel()

    @Published var status: AgentStatus?
    @Published var messages: [AgentMessage] = []
    @Published var draft = ""
    @Published var activity: String?
    @Published var problem: String?
    @Published var picked = UserDefaults.standard.string(forKey: "agentModel") ?? "" {
        didSet { UserDefaults.standard.set(picked, forKey: "agentModel") }
    }
    var day = Date.now
    var days = 1

    @Published private(set) var unsent: (shown: String, sent: String?)?
    private var reply: Task<Void, Never>?
    private let byokClient = BYOKAIClient()

    var replying: Bool { activity != nil }
    var model: AgentStatus.Model? { status?.models?.first { $0.id == picked } }

    var needsKey: Bool {
        if EntitlementStore.shared.isDemoPro { return false }
        if LumettoMode.current == .local {
            return !byokClient.isConfigured()
        }
        return status?.configured == false
    }

    func clear() {
        reply?.cancel()
        reply = nil
        activity = nil
        messages = []
        draft = ""
        unsent = nil
        problem = nil
    }

    func load(_ store: Store, refresh: Bool = false) async {
        if store.isDemoMode {
            let demoModels = [
                AgentStatus.Model(id: "apple-intelligence", provider: "apple", providerLabel: "Apple Intelligence (On-Device)"),
                AgentStatus.Model(id: "claude-sonnet-4", provider: "anthropic", providerLabel: "Claude Sonnet"),
                AgentStatus.Model(id: "gpt-4o", provider: "openai", providerLabel: "GPT-4o"),
            ]
            status = AgentStatus(
                configured: true,
                proxyError: nil,
                defaultModel: "apple-intelligence",
                models: demoModels
            )
            if picked.isEmpty || !demoModels.contains(where: { $0.id == picked }) {
                picked = "apple-intelligence"
            }
            problem = nil
            return
        }
        if store.isLocalMode {
            let cfg = BYOKAIConfig.load()
            let models = cfg.provider.suggestedModels.map {
                AgentStatus.Model(id: $0, provider: cfg.provider.rawValue, providerLabel: cfg.provider.title)
            }
            let effective = cfg.effectiveModel
            let allModels = models.contains(where: { $0.id == effective })
                ? models
                : [AgentStatus.Model(id: effective, provider: cfg.provider.rawValue, providerLabel: cfg.provider.title)] + models
            status = AgentStatus(
                configured: byokClient.isConfigured(cfg),
                proxyError: nil,
                defaultModel: effective,
                models: allModels
            )
            if picked.isEmpty || !allModels.contains(where: { $0.id == picked }) {
                picked = effective
            }
            problem = nil
            return
        }

        do {
            let raw = try await API.send("GET", "/ai/status", query: refresh ? ["refresh": "1"] : [:])
            let new = try JSONDecoder().decode(AgentStatus.self, from: raw)
            status = new
            let ids = (new.models ?? []).map(\.id)
            if !ids.isEmpty, !ids.contains(picked) {
                picked = ids.contains(new.defaultModel ?? "") ? new.defaultModel! : ids[0]
            }
            problem = new.configured == true ? new.proxyError : nil
        } catch is NeedsSignIn {
            store.needsSignIn = true
        } catch {
            problem = Self.words(error)
        }
    }

    private static func words(_ error: Error) -> String {
        (error as? ServerError)?.status == 404
            ? "Your server doesn't have the AI assistant enabled."
            : error.localizedDescription
    }

    func send(_ store: Store) {
        guard EntitlementStore.shared.require(.aiAssistant) else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !replying else { return }
        draft = ""
        ask(text, store: store)
    }

    func retry(_ store: Store) {
        guard EntitlementStore.shared.require(.aiAssistant) else { return }
        guard let unsent, !replying else {
            Task { await load(store, refresh: true) }
            return
        }
        ask(unsent.shown, sent: unsent.sent, store: store)
    }

    /// Drafts a meeting prep note pinned to the event.
    func prep(_ event: Event, store: Store) {
        guard EntitlementStore.shared.require(.aiAssistant) else { return }
        guard !replying else {
            store.show("The assistant is still replying. Try again when it's done.")
            return
        }
        let title = (event.summary ?? "Untitled meeting").trimmingCharacters(in: .whitespaces)
        let dateStr = event.startDate.map(Self.date) ?? Self.date(.now)

        if store.isLocalMode {
            unsent = nil
            problem = nil
            activity = "Gathering meeting context…"
            messages.append(AgentMessage(mine: true, shown: "Prep me for “\(title)”"))
            let answer = AgentMessage(mine: false, shown: "")
            messages.append(answer)
            reply = Task {
                var relatedNotes: [(title: String, snippet: String)] = []
                if store.isVaultConfigured {
                    if let matched = try? await store.matchVault(
                        itemKey: "event:\(event.account ?? "local"):\(event.id)",
                        title: title,
                        date: dateStr
                    ) {
                        let combined = (matched.pinned ?? []) + (matched.exactMatches ?? []) + (matched.previousMatches ?? [])
                        relatedNotes = combined.prefix(5).map { ($0.title ?? $0.relPath, $0.snippet ?? "") }
                    }
                }
                let openTasks = (store.reminders.filter { $0.completed != true }.compactMap(\.title)
                    + store.cards.filter { !$0.isDone }.compactMap(\.name))
                let attendees = (event.attendees ?? []).compactMap(\.label)
                var cfg = BYOKAIConfig.load()
                if !picked.isEmpty { cfg.model = picked }
                activity = "Drafting prep note…"
                do {
                    let eventRange = Self.timeRange(event)
                    let draftText: String
                    if store.isDemoMode {
                        draftText = store.demoDataSource.demoPrepDraft(
                            eventTitle: title,
                            eventDate: dateStr,
                            eventTimeRange: eventRange,
                            attendees: attendees
                        )
                    } else {
                        draftText = try await byokClient.draftMeetingPrep(
                            eventTitle: title,
                            eventDate: dateStr,
                            eventTimeRange: eventRange,
                            attendees: attendees,
                            eventDescription: event.description ?? "",
                            relatedNotes: relatedNotes,
                            openTasks: openTasks,
                            config: cfg
                        )
                    }
                    guard !Task.isCancelled else { return }
                    if let idx = messages.firstIndex(where: { $0.id == answer.id }) {
                        messages[idx].shown = "Here is a meeting prep draft for **\(title)**. Approve below to save it safely into your Vault (without overwriting any existing file)."
                        messages[idx].steps = ["Checked calendar & tasks", relatedNotes.isEmpty ? "No matching vault notes" : "Found \(relatedNotes.count) related vault note(s)"]
                        let subfolder = store.isDemoMode ? "Meeting Notes" : LocalVaultSettings.load().prepNotesSubfolder
                        messages[idx].actions.append(AgentAction(
                            tool: "propose_create_obsidian_prep_note",
                            label: "Save Prep Note",
                            summary: title,
                            details: "\(subfolder)/\(dateStr) - \(title).md",
                            destructive: false,
                            preview: draftText,
                            args: [
                                "title": title,
                                "date": dateStr,
                                "account": event.account ?? "local",
                                "itemKey": "event:\(event.account ?? "local"):\(event.id)",
                                "content": draftText,
                            ]
                        ))
                    }
                } catch {
                    if !Task.isCancelled { problem = error.localizedDescription }
                }
                activity = nil
            }
            return
        }

        var lines = ["Prepare a Markdown meeting prep note for this calendar event:", "Event: \(title)"]
        if let start = event.startDate { lines.append("Date: \(Self.date(start))") }
        if let start = event.start { lines.append("Start: \(start)") }
        if let end = event.end { lines.append("End: \(end)") }
        if event.account == "work" || event.account == "personal" {
            lines.append("Account: \(event.account!)")
            lines.append("event_id: \(event.id)")
        }
        if let location = event.location, !location.isEmpty { lines.append("Location: \(location)") }
        let people = (event.attendees ?? []).prefix(10).compactMap(\.label)
        if !people.isEmpty { lines.append("Attendees: \(people.joined(separator: ", "))") }
        if let text = event.description?.split(whereSeparator: \.isWhitespace).joined(separator: " "), !text.isEmpty {
            lines.append("Description: \(text.prefix(400))")
        }
        if let range = Self.timeRange(event) { lines.append("Time: \(range)") }
        lines.append("")
        lines.append("Gather relevant context from my Markdown vault and tasks, then call propose_create_prep_note to draft a brief, scannable meeting prep note (~150–250 words, no frontmatter or H1): one-line header (`<Topic>: <day>, <start–end>, with <first names>`) and `Goal: <one sentence>`, a short numbered agenda (3–6 items, 1–2 sentences each with time estimates and key questions folded inline), and an optional condensed `Good to know:` bullet list (2–4 short bullets max) at the bottom. Do NOT add separate Context, Key Questions, or speculative pre-meeting Action Items sections. Pin it to this event.")
        ask("Prep me for “\(title)”", sent: lines.joined(separator: "\n"), store: store)
    }

    private static func timeRange(_ event: Event) -> String? {
        guard event.allDay != true, let start = event.startDate, let end = event.endDate else { return nil }
        let minutes = Int((end.timeIntervalSince(start) / 60.0).rounded())
        guard minutes > 0 else { return nil }
        let s = start.formatted(date: .omitted, time: .shortened)
        let e = end.formatted(date: .omitted, time: .shortened)
        return "\(s) – \(e) (\(minutes) min)"
    }

    private static func date(_ date: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    private func ask(_ shown: String, sent: String? = nil, store: Store) {
        #if os(macOS)
        day = store.anchor
        days = store.dayCount
        #endif
        unsent = nil
        problem = nil
        activity = "Thinking…"
        messages.append(AgentMessage(mine: true, shown: shown, sent: sent))

        if store.isLocalMode {
            askLocal(shown: shown, sent: sent, store: store)
            return
        }

        reply = Task {
            if status == nil || model == nil { await load(store) }
            if model != nil && !needsKey { problem = nil }
            guard !Task.isCancelled else { return }
            guard let model, !needsKey else {
                drop(shown, sent)
                return
            }
            var history = messages.suffix(39).map {
                ["role": $0.mine ? "user" : "assistant", "content": String($0.history.prefix(20000))]
            }
            history.removeAll { $0["content"]?.isEmpty == true }
            while history.first?["role"] == "assistant" { history.removeFirst() }
            let answer = AgentMessage(mine: false, shown: "")
            messages.append(answer)
            let end = Calendar.current.date(byAdding: .day, value: days, to: day) ?? day
            var finished = false
            do {
                let context = ["selectedDate": Self.date(day), "visibleStart": Self.date(day), "visibleEnd": Self.date(end)]
                try await API.events("/ai/chat", body: ["model": model.id, "messages": history, "context": context]) { event, data in
                    if event == "done" { finished = true }
                    receive(event, data, into: answer.id)
                }
                if !finished, problem == nil, !Task.isCancelled { problem = "The reply was cut off." }
            } catch is NeedsSignIn {
                store.needsSignIn = true
                problem = "Sign in, then try again."
            } catch {
                if !Task.isCancelled { problem = Self.words(error) }
            }
            guard !Task.isCancelled else { return }
            activity = nil
            guard problem != nil, let last = messages.last, last.id == answer.id else { return }
            if last.shown.isEmpty && last.actions.isEmpty {
                messages.removeLast()
                drop(shown, sent)
            } else {
                unsent = (shown, sent)
            }
        }
    }

    private func askLocal(shown: String, sent: String?, store: Store) {
        let answer = AgentMessage(mine: false, shown: "")
        messages.append(answer)
        reply = Task {
            if store.isDemoMode {
                let cal = Calendar.current
                let dayStart = cal.startOfDay(for: day)
                let dayEnd = cal.date(byAdding: .day, value: max(1, days), to: dayStart)!
                let visible = store.events.filter {
                    guard let s = $0.startDate else { return false }
                    return s >= dayStart && s < dayEnd
                }
                let openTaskTitles = store.reminders.filter { $0.completed != true }.compactMap(\.title)
                    + store.cards.filter { !$0.isDone }.compactMap(\.name)
                if let idx = messages.firstIndex(where: { $0.id == answer.id }) {
                    messages[idx].steps = ["Checked visible calendar", "Reviewed open tasks"]
                    messages[idx].shown = store.demoDataSource.demoChatReply(
                        prompt: sent ?? shown,
                        visibleEvents: visible,
                        openTasks: openTaskTitles
                    )
                }
                activity = nil
                return
            }
            var cfg = BYOKAIConfig.load()
            if !picked.isEmpty { cfg.model = picked }
            guard byokClient.isConfigured(cfg) else {
                messages.removeLast()
                drop(shown, sent)
                return
            }
            // Build concise local context from today's events & open tasks
            let cal = Calendar.current
            let dayStart = cal.startOfDay(for: day)
            let dayEnd = cal.date(byAdding: .day, value: max(1, days), to: dayStart)!
            let upcomingEvents = store.events.filter {
                guard let s = $0.startDate else { return false }
                return s >= dayStart && s < dayEnd
            }.prefix(20).map { ev in
                "- \(ev.summary ?? "Untitled") (\(ev.start ?? "") to \(ev.end ?? ""))"
            }
            let openTasks = (store.reminders.filter { $0.completed != true }.prefix(15).map { "- [Reminder] \($0.title ?? "Untitled")" }
                + store.cards.filter { !$0.isDone }.prefix(15).map { "- [Trello] \($0.name ?? "Untitled")" })

            let systemPrompt = """
            You are Lumetto's calm planning assistant. Today is \(Self.date(.now)).
            Visible calendar events (\(Self.date(dayStart)) to \(Self.date(dayEnd))):
            \(upcomingEvents.isEmpty ? "(none)" : upcomingEvents.joined(separator: "\n"))

            Open tasks:
            \(openTasks.isEmpty ? "(none)" : openTasks.joined(separator: "\n"))

            Be concise, practical, and calm. Help the user plan their day, find free slots, or organize tasks.
            """
            let chatMessages = messages.dropLast().suffix(20).map {
                AIChatMessage(role: $0.mine ? "user" : "assistant", content: String($0.history.prefix(8000)))
            }
            do {
                let text = try await byokClient.complete(messages: Array(chatMessages), systemPrompt: systemPrompt, config: cfg)
                guard !Task.isCancelled else { return }
                if let idx = messages.firstIndex(where: { $0.id == answer.id }) {
                    messages[idx].shown = text
                }
            } catch {
                if !Task.isCancelled {
                    problem = error.localizedDescription
                    if let last = messages.last, last.id == answer.id, last.shown.isEmpty {
                        messages.removeLast()
                        drop(shown, sent)
                    }
                }
            }
            activity = nil
        }
    }

    private func drop(_ shown: String, _ sent: String?) {
        if messages.last?.mine == true { messages.removeLast() }
        unsent = (shown, sent)
        activity = nil
    }

    func stop() {
        reply?.cancel()
        activity = nil
        if let last = messages.last, !last.mine, last.shown.isEmpty, last.actions.isEmpty { messages.removeLast() }
    }

    private func receive(_ event: String, _ data: [String: Any], into id: UUID) {
        guard !Task.isCancelled, let i = messages.firstIndex(where: { $0.id == id }) else { return }
        switch event {
        case "delta":
            messages[i].shown += data["text"] as? String ?? ""
            activity = "Writing…"
        case "status": activity = data["label"] as? String ?? activity
        case "tool":
            if let label = data["label"] as? String { messages[i].steps.append(label) }
        case "action":
            if let action = AgentAction(data) { messages[i].actions.append(action) }
        case "error": problem = data["message"] as? String
        default: break
        }
    }

    private func change(_ id: UUID, _ update: (inout AgentAction) -> Void) {
        for i in messages.indices {
            if let j = messages[i].actions.firstIndex(where: { $0.id == id }) { update(&messages[i].actions[j]) }
        }
    }

    func dismiss(_ action: AgentAction) {
        change(action.id) { $0.state = .dismissed }
    }

    func approve(_ action: AgentAction, store: Store) {
        let current = messages.flatMap(\.actions).first { $0.id == action.id }
        guard current?.state != .applying, current?.state != .applied else { return }
        change(action.id) { $0.state = .applying }
        Task {
            if store.isLocalMode && action.tool == "propose_create_obsidian_prep_note" {
                do {
                    let note = try await store.createVaultPrepNote(
                        title: action.text("title") ?? action.summary,
                        date: action.text("date") ?? Self.date(.now),
                        account: action.text("account") ?? "local",
                        itemKey: action.text("itemKey") ?? "",
                        body: action.text("content") ?? action.preview
                    )
                    let link = note.obsidianUri.flatMap(URL.init(string:))
                    change(action.id) {
                        $0.state = .applied
                        $0.link = link?.scheme == "obsidian" ? link : nil
                    }
                } catch {
                    change(action.id) { $0.state = .failed(error.localizedDescription) }
                }
                return
            }
            do {
                let raw = try await API.send("POST", "/ai/actions/execute", body: ["tool": action.tool, "args": action.args])
                let result = (try? JSONSerialization.jsonObject(with: raw) as? [String: Any])?["result"] as? [String: Any]
                let link = (result?["obsidianUri"] as? String).flatMap(URL.init(string:))
                change(action.id) {
                    $0.state = .applied
                    $0.link = link?.scheme == "obsidian" ? link : nil
                }
                store.overviewETag = nil
                await store.refresh(force: true)
                if store.usingEventKit { await store.reloadEventKit() }
            } catch is NeedsSignIn {
                store.needsSignIn = true
                change(action.id) { $0.state = .pending }
            } catch let error as ServerError where ![502, 504, 524].contains(error.status) {
                change(action.id) { $0.state = .failed(error.localizedDescription) }
            } catch {
                change(action.id) {
                    $0.state = .failed("No answer from the server, so this may already be done. Check before approving again.")
                }
            }
        }
    }
}

// MARK: - Views

struct AgentView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var agent = AgentModel.shared
    @ObservedObject private var entitlements = EntitlementStore.shared
    #if os(iOS)
    @SwiftUI.FocusState private var typing: Bool
    #endif

    private let starters = ["Plan my day", "Find a 1h free slot", "Summarize today's schedule", "Review my open tasks"]

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            header
            #endif
            if !entitlements.has(.aiAssistant) {
                proGate
            } else {
                if agent.messages.isEmpty && !agent.replying {
                    empty
                } else {
                    transcript
                }
                trouble
                composer
            }
        }
        .task { await agent.load(store) }
    }

    private var proGate: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "sparkles").font(.largeTitle).foregroundStyle(Color.brass)
            HStack(spacing: 6) {
                Text("AI Assistant").font(.headline)
                ProBadge(feature: .aiAssistant)
            }
            Text("Use your own OpenAI, Anthropic, Ollama, or on-device Apple Intelligence model to plan your day and draft meeting prep notes.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.horizontal, 20)
            Button("Unlock Lumetto Pro") { entitlements.paywallFeature = .aiAssistant }
                .buttonStyle(.borderedProminent).tint(Color.brass)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    #if os(macOS)
    private var header: some View {
        HStack {
            Text("Assistant").font(.headline)
            ProBadge(feature: .aiAssistant)
            Spacer()
            AgentModelMenu()
            Button("New chat", systemImage: "square.and.pencil") { agent.clear() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .disabled(agent.messages.isEmpty)
                .help("New chat")
        }
        .padding(10)
    }
    #endif

    private var empty: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if agent.needsKey {
                    Text("Configure your AI provider").font(.headline)
                    Text("Choose Apple Intelligence (on-device), Ollama (local), OpenAI, Anthropic, or a custom endpoint in Settings.")
                        .foregroundStyle(.secondary)
                    #if os(macOS)
                    ConnectionsButton(title: "Configure in Settings…")
                    #else
                    NavigationLink("Configure AI provider") { ConnectionsForm().navigationTitle("Connections") }
                        .buttonStyle(.borderedProminent)
                    #endif
                } else {
                    Text("Ask about your day").font(.headline)
                    Text("It reads your calendar, tasks, and notes. It always asks before making changes.")
                        .foregroundStyle(.secondary)
                    if let model = agent.model {
                        Text("Using \(model.providerName) (\(model.id)).")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(starters, id: \.self) { text in
                        Button(text) {
                            agent.draft = text
                            agent.send(store)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
        }
        .frame(maxHeight: .infinity)
    }

    private var transcript: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(agent.messages) { message in
                    AgentBubble(message: message)
                }
                if let activity = agent.activity {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(activity).font(.callout).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(14)
        }
        .defaultScrollAnchor(.bottom)
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
    }

    @ViewBuilder private var trouble: some View {
        if let problem = agent.problem ?? (agent.unsent != nil && !agent.needsKey ? "Not sent." : nil) {
            HStack(alignment: .firstTextBaseline) {
                Label(problem, systemImage: "exclamationmark.triangle").font(.callout).lineLimit(4)
                Spacer()
                Button("Try again") { agent.retry(store) }
            }
            .foregroundStyle(Color.brass)
            .padding(.horizontal, 14).padding(.vertical, 6)
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            field
                .textFieldStyle(.plain)
                .lineLimit(1...5)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.surface, in: .rect(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.hairline))
            Button {
                if agent.replying { agent.stop() } else { agent.send(store) }
            } label: {
                Image(systemName: agent.replying ? "stop.circle.fill" : "arrow.up.circle.fill").font(.title)
                    #if os(iOS)
                    .frame(width: 44, height: 44)
                    #endif
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.brass)
            .disabled(!agent.replying && (agent.needsKey || agent.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            .accessibilityLabel(agent.replying ? "Stop" : "Send")
        }
        .padding(10)
    }

    @ViewBuilder private var field: some View {
        let field = TextField("Ask the assistant…", text: $agent.draft, axis: .vertical)
        #if os(macOS)
        field.onSubmit { agent.send(store) }
        #else
        field.focused($typing)
        #endif
    }
}

struct AgentModelMenu: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var agent = AgentModel.shared

    var body: some View {
        let models = agent.status?.models ?? []
        let providers = models.reduce(into: [String]()) { found, m in
            if !found.contains(m.providerName) { found.append(m.providerName) }
        }
        Menu {
            ForEach(providers, id: \.self) { provider in
                Picker(provider, selection: $agent.picked) {
                    ForEach(models.filter { $0.providerName == provider }) { Text($0.id).tag($0.id) }
                }
                .pickerStyle(.inline)
            }
            Button("Refresh models", systemImage: "arrow.clockwise") {
                Task { await agent.load(store, refresh: true) }
            }
        } label: {
            Text(agent.model?.id ?? "No model").lineLimit(1)
        }
        .disabled(models.isEmpty)
        .accessibilityLabel("Model: \(agent.model?.id ?? "none")")
    }
}

private struct AgentBubble: View {
    let message: AgentMessage

    var body: some View {
        if message.mine {
            Text(message.shown)
                .textSelection(.enabled)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.brass.opacity(0.18), in: .rect(cornerRadius: 16))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 32)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if !message.steps.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(message.steps.enumerated()), id: \.offset) {
                            Label($0.element, systemImage: "checkmark")
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                if !message.shown.isEmpty {
                    Text(Self.styled(message.shown)).textSelection(.enabled)
                }
                ForEach(message.actions) { AgentActionCard(action: $0) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    static func styled(_ text: String) -> AttributedString {
        var out = AttributedString()
        var code = false
        var first = true
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(raw)
            if line.hasPrefix("```") { code.toggle(); continue }
            if !first { out += AttributedString("\n") }
            first = false
            if code {
                var part = AttributedString(line)
                part.font = .body.monospaced()
                out += part
                continue
            }
            var heading = false
            if let mark = line.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                line.removeSubrange(mark)
                heading = true
            } else if let mark = line.range(of: #"^\s*[-*]\s+"#, options: .regularExpression) {
                line.replaceSubrange(mark, with: line[mark].hasPrefix(" ") ? "    • " : "•  ")
            }
            var part = (try? AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                ?? AttributedString(line)
            part.link = nil
            if heading { part.font = .headline }
            out += part
        }
        return out
    }
}

private struct AgentActionCard: View {
    let action: AgentAction
    @EnvironmentObject var store: Store
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(action.label, systemImage: action.icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(action.destructive ? Color.danger : Color.brass)
            Text(title).font(.headline)
            ForEach(Array(lines.enumerated()), id: \.offset) {
                Text($0.element).font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            if let preview = action.preview {
                DisclosureGroup("Preview note") {
                    Text(preview).font(.callout).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.callout)
            }
            if case .failed(let why) = action.state {
                Text(why).font(.callout).foregroundStyle(Color.danger)
            }
            foot
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surface, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(action.destructive ? Color.danger.opacity(0.6) : Color.hairline))
        .opacity(action.state == .dismissed ? 0.55 : 1)
    }

    @ViewBuilder private var foot: some View {
        switch action.state {
        case .applied:
            HStack {
                Label("Done", systemImage: "checkmark.circle.fill").foregroundStyle(Color.personal)
                Spacer()
                if let link = action.link { Button("Open in Obsidian") { openURL(link) } }
            }
        case .dismissed:
            Text("Dismissed").foregroundStyle(.secondary)
        case .applying:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Applying…").foregroundStyle(.secondary)
            }
        case .pending, .failed:
            HStack {
                Spacer()
                Button("Dismiss") { AgentModel.shared.dismiss(action) }
                    .buttonStyle(.bordered)
                Button(action.destructive ? "Delete" : "Approve", role: action.destructive ? .destructive : nil) {
                    AgentModel.shared.approve(action, store: store)
                }
                .buttonStyle(.borderedProminent)
                .tint(action.destructive ? Color.danger : Color.brass)
            }
        }
    }

    private var current: String? {
        if let id = action.text("event_id") {
            return store.events.first { $0.id == id && $0.account == action.text("account") }?.summary
        }
        if let id = action.text("reminder_id") { return store.allReminders.first { $0.id == id }?.title }
        if let id = action.text("card_id") { return store.allCards.first { $0.id == id }?.name }
        return nil
    }

    private var title: String {
        if let current, action.text("event_id") != nil && AgentAction.isPrepNoteTool(action.tool) {
            return action.summary.isEmpty ? current : action.summary
        }
        return current ?? action.summary
    }

    private var lines: [String] {
        var out: [String] = []
        if let account = action.text("account"), !AgentAction.isPrepNoteTool(action.tool) {
            out.append(action.text("event_type") == "outOfOffice" ? "\(account.capitalized) · Out of Office" : account.capitalized)
        }
        if let title = action.text("summary"), let current, title != current { out.append("New title: \(title)") }
        if let start = action.text("start") { out.append(Self.span(start, action.text("end"))) }
        if let due = action.text("due") { out.append("Due \(Self.when(due))") }
        if let list = action.text("list_name") ?? action.text("list_name_hint") { out.append("List: \(list)") }
        if let id = action.text("list_id"),
           let list = store.shownBoards.lazy.flatMap({ $0.lists ?? [] }).first(where: { $0.id == id }) {
            out.append("List: \(list.name)")
        }
        if let done = (action.args["due_complete"] ?? action.args["completed"]) as? Bool {
            out.append(done ? "Mark complete" : "Mark not complete")
        }
        if action.args["flagged"] as? Bool == true { out.append("Flagged") }
        if let location = action.text("location") { out.append("Location: \(location)") }
        if let text = action.text("description") ?? action.text("desc") { out.append(text) }
        if AgentAction.isPrepNoteTool(action.tool) { out.append(action.details) }
        return out.isEmpty && !action.details.isEmpty ? [action.details] : out
    }

    private static func when(_ raw: String) -> String {
        guard let date = DateParser.parse(raw) else { return raw }
        return raw.count == 10
            ? date.formatted(.dateTime.weekday().month().day())
            : date.formatted(.dateTime.weekday().month().day().hour().minute())
    }

    private static func span(_ start: String, _ end: String?) -> String {
        guard let end, let s = DateParser.parse(start), let e = DateParser.parse(end) else { return when(start) }
        if start.count == 10 {
            let last = Calendar.current.date(byAdding: .day, value: -1, to: e) ?? e
            return last > s ? "\(when(start)) – \(last.formatted(.dateTime.weekday().month().day())), all day"
                : "\(when(start)), all day"
        }
        return Calendar.current.isDate(s, inSameDayAs: e)
            ? "\(when(start)) – \(e.formatted(date: .omitted, time: .shortened))"
            : "\(when(start)) – \(when(end))"
    }
}
