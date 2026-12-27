// Suggests vault notes worth opening or pinning. Plain rules pick the candidates from what's coming
// up and what gets opened; Apple's on-device model only orders and words them. Shared with the
// iOS app, so no AppKit or UIKit here. Opens and dismissals (note paths and times, never note text)
// are shared between the Mac and iPhone through the Lumetto server.
import Foundation
import FoundationModels

struct VaultSuggestion: Identifiable, Equatable {
    var note: VaultNote
    var reason: String
    var score: Double
    var id: String { note.relPath }
}

/// Which notes were opened and when, and which suggestions were dismissed.
enum VaultUsage {
    struct Record: Codable {
        var title: String?
        var folder: String?
        var date: String?
        var opens: [Date]
    }

    private static let opensKey = "vaultOpens", dismissedKey = "vaultDismissed"
    /// A dismissed note stays away this long.
    private static let snooze: TimeInterval = 30 * 24 * 3600

    static var records: [String: Record] {
        UserDefaults.standard.data(forKey: opensKey).flatMap { try? JSONDecoder().decode([String: Record].self, from: $0) } ?? [:]
    }

    static func opened(_ note: VaultNote, at time: Date = .now) {
        add(note, at: time)
        queue([event("open", note.relPath, at: time)])
        Task { await sync() }
    }

    private static func add(_ note: VaultNote, at time: Date) {
        var all = records
        var record = all[note.relPath] ?? Record(opens: [])
        record.title = note.title ?? record.title
        record.folder = note.folder ?? record.folder
        record.date = note.date ?? record.date
        record.opens = Array((record.opens + [time]).sorted().suffix(30))
        all[note.relPath] = record
        // The note opened longest ago makes room.
        if all.count > 300, let oldest = all.min(by: { ($0.value.opens.last ?? .distantPast) < ($1.value.opens.last ?? .distantPast) }) {
            all[oldest.key] = nil
        }
        UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: opensKey)
    }

    static func dismiss(_ relPath: String) {
        var all = dismissed
        all[relPath] = .now
        UserDefaults.standard.set(all, forKey: dismissedKey)
        queue([event("dismiss", relPath, at: .now)])
        Task { await sync() }
    }

    private static var dismissed: [String: Date] {
        UserDefaults.standard.dictionary(forKey: dismissedKey) as? [String: Date] ?? [:]
    }

    // MARK: Sharing between devices

    private struct Shared: Codable {
        var id: String, type: String, relPath: String, at: String, device: String
    }
    private struct Reply: Decodable {
        var events: [Shared]?
        var cursor: String?
        var hasMore: Bool?
        var epoch: String
    }

    private static let outboxKey = "vaultOutbox", cursorKey = "vaultCursor", epochKey = "vaultEpoch"
    private static let seededKey = "vaultSeeded"
    @MainActor private static var syncing = false
    @MainActor private static var again = false

    /// Events the server hasn't taken yet. Each keeps its id, so sending one twice is harmless.
    private static var outbox: [Shared] {
        get { UserDefaults.standard.data(forKey: outboxKey).flatMap { try? JSONDecoder().decode([Shared].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: outboxKey) }
    }

    private static func queue(_ events: [Shared]) {
        // Offline for a long time, the oldest are dropped.
        outbox = Array((outbox + events).suffix(2000))
    }

    /// Local time with its offset, as the server wants it.
    private static func event(_ type: String, _ relPath: String, at time: Date) -> Shared {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd'T'HH:mm:ssxxx"
        return Shared(id: UUID().uuidString, type: type, relPath: relPath, at: format.string(from: time), device: API.device)
    }

    /// Takes in what the other device did, then sends what this one has queued. Anything that
    /// fails, such as being offline, is tried again next time.
    @MainActor
    static func sync() async {
        guard SyncGroup.vault.isOn else { return }
        guard !syncing else { again = true; return }
        syncing = true
        defer { syncing = false }
        seed()
        repeat {
            again = false
            do {
                try await fetch()
                try await send()
            } catch { return }
        } while again
    }

    /// Queues once what was counted here before there was anywhere to send it.
    private static func seed() {
        guard !UserDefaults.standard.bool(forKey: seededKey) else { return }
        queue(dismissed.map { event("dismiss", $0.key, at: $0.value) }
              + records.flatMap { path, record in record.opens.map { event("open", path, at: $0) } })
        UserDefaults.standard.set(true, forKey: seededKey)
    }

    @MainActor
    private static func fetch() async throws {
        let defaults = UserDefaults.standard
        var more = true
        while more {
            var query = ["limit": "500"]
            if let cursor = defaults.string(forKey: cursorKey) { query["since"] = cursor }
            let raw = try await API.send("GET", "/obsidian/usage", query: query)
            let reply = try JSONDecoder().decode(Reply.self, from: raw)
            if let known = defaults.string(forKey: epochKey), known != reply.epoch {
                // The history was cleared: forget this copy too, and read again from the start.
                for key in [opensKey, dismissedKey, outboxKey, cursorKey] { defaults.removeObject(forKey: key) }
                defaults.set(reply.epoch, forKey: epochKey)
                continue
            }
            defaults.set(reply.epoch, forKey: epochKey)
            (reply.events ?? []).forEach(apply)
            if let cursor = reply.cursor { defaults.set(cursor, forKey: cursorKey) }
            more = reply.hasMore == true
        }
    }

    @MainActor
    private static func send() async throws {
        while !outbox.isEmpty {
            let batch = Array(outbox.prefix(500))
            let events = batch.map { ["id": $0.id, "type": $0.type, "relPath": $0.relPath, "at": $0.at, "device": $0.device] }
            _ = try await API.send("POST", "/obsidian/usage", body: ["events": events])
            // Rejected ones would be rejected again, so they go too.
            let sent = Set(batch.map(\.id))
            outbox = outbox.filter { !sent.contains($0.id) }
        }
    }

    private static func apply(_ shared: Shared) {
        guard let time = ISO8601DateFormatter().date(from: shared.at) else { return }
        let path = shared.relPath
        if shared.type == "open" {
            // This device's own opens come back too.
            guard records[path]?.opens.contains(where: { abs($0.timeIntervalSince(time)) < 1 }) != true else { return }
            var note = VaultNote(relPath: path, folder: nil, title: nil, date: nil)
            if records[path] == nil {
                let file = path as NSString
                note.folder = file.deletingLastPathComponent
                note.title = (file.lastPathComponent as NSString).deletingPathExtension
            }
            add(note, at: time)
        } else {
            var all = dismissed
            if shared.type == "dismiss" { all[path] = max(all[path] ?? time, time) }
            else if let old = all[path], old <= time.addingTimeInterval(1) { all[path] = nil }
            UserDefaults.standard.set(all, forKey: dismissedKey)
        }
    }

    static var hidden: Set<String> {
        Set(dismissed.filter { Date.now.timeIntervalSince($0.value) < snooze }.keys)
    }

    /// Notes opened often enough to be a habit, weighted towards this time of day and weekday.
    static func habits(now: Date = .now) -> [VaultSuggestion] {
        let cal = Calendar.current
        let hour = cal.component(.hour, from: now), weekday = cal.component(.weekday, from: now)
        return records.compactMap { path, record in
            let recent = record.opens.filter { now.timeIntervalSince($0) < 30 * 24 * 3600 }
            guard recent.count >= 2 else { return nil }
            // Opens on other days, so reading a note twice just now doesn't make a habit.
            let earlier = recent.filter { !cal.isDate($0, inSameDayAs: now) }
            let thisHour = earlier.filter {
                let gap = abs(cal.component(.hour, from: $0) - hour)
                return min(gap, 24 - gap) <= 2
            }.count
            let thisWeekday = earlier.filter { cal.component(.weekday, from: $0) == weekday }.count
            let reason = thisHour >= 2 ? "You often open this around this time"
                : thisWeekday >= 2 ? "You often open this on \(now.formatted(.dateTime.weekday(.wide)))s"
                : "Opened \(recent.count) times this month"
            let note = VaultNote(relPath: path, folder: record.folder, title: record.title, date: record.date)
            return VaultSuggestion(note: note, reason: reason,
                                   score: Double(recent.count + 2 * thisHour + thisWeekday))
        }
    }
}

private func words(_ text: String) -> [String] {
    text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
}

/// The words of an event or task title worth searching the vault for, longest first.
private func keywords(_ title: String) -> [String] {
    let common: Set = ["the", "and", "for", "with", "from", "that", "this", "your", "our", "meeting", "sync", "call",
                       "chat", "check", "review", "team", "weekly", "monthly", "session", "zoom", "prep", "notes",
                       "note", "update", "follow", "send", "about", "work", "time", "block", "plan", "ask", "email",
                       "home", "office", "lunch", "break", "daily", "reset", "day", "week", "month", "today", "tomorrow",
                       "new", "get", "set", "make", "take", "pick", "min", "coffee", "dinner"]
    return words(title)
        .filter { $0.count >= 3 && !common.contains($0) && Int($0) == nil }
        .sorted { $0.count > $1.count }
}

private func short(_ title: String) -> String {
    title.count > 40 ? title.prefix(39).trimmingCharacters(in: .whitespaces) + "…" : title
}

private func dayName(_ date: Date) -> String {
    let cal = Calendar.current
    if cal.isDateInToday(date) { return "today" }
    if cal.isDateInTomorrow(date) { return "tomorrow" }
    if cal.isDateInYesterday(date) { return "yesterday" }
    return date.formatted(.dateTime.weekday(.wide))
}

extension Store {
    /// Candidates from the rules alone, best first. `pinned` notes are left out.
    func vaultCandidates(pinned: Set<String>, now: Date = .now) async -> [VaultSuggestion] {
        var found = VaultUsage.habits(now: now)
        // Today and six more whole days, so a weekday name can only mean one day.
        let soon = Calendar.current.date(byAdding: .day, value: 7, to: Calendar.current.startOfDay(for: now))!

        /// Notes whose title shares a word with `title`.
        func titled(_ title: String) async -> [VaultNote] {
            struct Results: Decodable { var results: [VaultNote] }
            // The server wants every word to match, so try the two longest, then only the longest.
            let wanted = keywords(title)
            for query in [wanted.prefix(2), wanted.prefix(1)] where !query.isEmpty {
                guard let raw = try? await API.send("GET", "/obsidian/search",
                                                    query: ["q": query.joined(separator: " "), "limit": "10"]),
                      let results = try? JSONDecoder().decode(Results.self, from: raw).results else { return [] }
                // Whole words only, so "reset" doesn't bring up a note about "resetting". One shared
                // word out of several ("experience", "assessment") is usually a coincidence.
                let named = results.filter { note in
                    let have = Set(words(note.title ?? ""))
                    return wanted.filter { have.contains($0) || have.contains($0 + "s") }.count >= min(2, wanted.count)
                }
                if !named.isEmpty { return Array(named.prefix(3)) }
            }
            return []
        }

        var seen = Set<String>()
        let upcoming = events
            .filter { !$0.isOOO && !$0.isWorkLocation && !$0.isDeclined && ($0.endDate ?? .distantPast) > now && ($0.startDate ?? .distantFuture) < soon }
            .sorted { ($0.startDate ?? now) < ($1.startDate ?? now) }
            .filter { seen.insert(($0.summary ?? "").lowercased()).inserted && !keywords($0.summary ?? "").isEmpty }
            .prefix(5)
        for event in upcoming {
            guard let title = event.summary, let start = event.startDate else { continue }
            let time = event.allDay == true ? "" : " at " + start.formatted(date: .omitted, time: .shortened)
            let reason = "For “\(short(title))”, \(dayName(start))\(time)"
            // Sooner events count for more.
            let near = max(0, 3 - start.timeIntervalSince(now) / (24 * 3600))
            if let raw = try? await API.send("GET", "/obsidian/match",
                                             query: ["title": title, "date": DateParser.day.string(from: start)]),
               let matches = try? JSONDecoder().decode(VaultMatches.self, from: raw) {
                for note in ((matches.exactMatches ?? []) + (matches.previousMatches ?? [])).prefix(2) {
                    found.append(VaultSuggestion(note: note, reason: reason, score: 8 + near))
                }
            }
            for note in await titled(title) {
                found.append(VaultSuggestion(note: note, reason: reason, score: 5 + near))
            }
        }

        let week: TimeInterval = 7 * 24 * 3600
        let tasks = (reminders.map(TaskItem.reminder) + cards.map(TaskItem.card))
            .filter { task in !task.done && task.due.map { $0 > now - week && $0 < soon } == true }
            // Nearest to now first, so old overdue tasks don't crowd out today's.
            .sorted { abs(($0.due ?? now).timeIntervalSince(now)) < abs(($1.due ?? now).timeIntervalSince(now)) }
            .filter { !keywords($0.title).isEmpty }
            .prefix(5)
        for task in tasks {
            guard let due = task.due else { continue }
            let overdue = due < Calendar.current.startOfDay(for: now)
            let reason = "For “\(short(task.title))”, \(overdue ? "overdue" : "due \(dayName(due))")"
            for note in await titled(task.title) {
                found.append(VaultSuggestion(note: note, reason: reason, score: 6))
            }
        }

        // A note found more than once keeps its best reason and gains from the rest.
        let skip = pinned.union(VaultUsage.hidden)
        var best: [String: VaultSuggestion] = [:]
        for suggestion in found where !skip.contains(suggestion.id) {
            guard var kept = best[suggestion.id] else { best[suggestion.id] = suggestion; continue }
            let total = kept.score + 2
            if suggestion.score > kept.score { kept = suggestion }
            kept.score = max(total, suggestion.score)
            best[suggestion.id] = kept
        }
        return Array(best.values.sorted { ($0.score, $1.id) > ($1.score, $0.id) }.prefix(8))
    }
}

/// Orders and words the candidates with the on-device model, when there is one.
enum VaultRanker {
    static func rank(_ candidates: [VaultSuggestion], limit: Int = 4, now: Date = .now) async -> [VaultSuggestion] {
        let fallback = Array(candidates.prefix(limit))
        guard candidates.count > 1, SystemLanguageModel.default.isAvailable else { return fallback }
        let list = candidates.enumerated()
            .map { "\($0.offset + 1). Note “\($0.element.note.title ?? "Untitled")”. Why: \($0.element.reason)" }
            .joined(separator: "\n")
        do {
            let text = DynamicGenerationSchema(type: String.self)
            let number = DynamicGenerationSchema(type: Int.self)
            let pick = DynamicGenerationSchema(name: "Pick", description: nil, properties: [
                .init(name: "number", description: "The note's number in the list", schema: number),
                .init(name: "reason", description: "Its reason in under ten words, using only facts given", schema: text),
            ])
            let root = DynamicGenerationSchema(name: "Picks", description: nil, properties: [
                .init(name: "items", description: "Most useful first",
                      schema: .init(arrayOf: pick, minimumElements: 1, maximumElements: limit)),
            ])
            let session = LanguageModelSession(instructions: """
                Choose the notes most useful to read right now, most useful first. Prefer what is soonest. \
                Never invent names, days or times.
                """)
            #if compiler(>=6.4)
            let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 400)
            #else
            let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: 400)
            #endif
            let response = try await session.respond(
                to: "It is \(now.formatted(.dateTime.weekday(.wide).hour().minute())).\n\(list)",
                schema: GenerationSchema(root: root, dependencies: []), options: options)
            var picked: [VaultSuggestion] = []
            for item in try response.content.value([GeneratedContent].self, forProperty: "items") {
                let i = try item.value(Int.self, forProperty: "number") - 1
                guard candidates.indices.contains(i), !picked.contains(where: { $0.id == candidates[i].id }) else { continue }
                var suggestion = candidates[i]
                let worded = try item.value(String.self, forProperty: "reason").trimmingCharacters(in: .whitespacesAndNewlines)
                if faithful(worded, to: suggestion) { suggestion.reason = worded }
                picked.append(suggestion)
            }
            picked += candidates.filter { c in !picked.contains { $0.id == c.id } }
            return Array(picked.prefix(limit))
        } catch {
            return fallback
        }
    }

    /// A small model likes to make up times and days, so its wording may only use ones already there.
    private static func faithful(_ worded: String, to suggestion: VaultSuggestion) -> Bool {
        func facts(_ text: String) -> Set<String> {
            let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
            let days: Set = ["today", "tonight", "tomorrow", "yesterday", "overdue", "monday", "tuesday", "wednesday",
                             "thursday", "friday", "saturday", "sunday", "am", "pm"]
            return Set(words.filter { days.contains($0) || $0.contains { $0.isNumber } })
        }
        // It must still say what the note is for, not just when.
        let subject = suggestion.reason.split(whereSeparator: { "“”".contains($0) })
        if suggestion.reason.contains("“"), subject.count > 1,
           Set(keywords(String(subject[1]))).isDisjoint(with: words(worded)) { return false }
        return !worded.isEmpty && worded.count <= 80
            && facts(worded).isSubset(of: facts("\(suggestion.reason) \(suggestion.note.title ?? "")"))
    }
}
