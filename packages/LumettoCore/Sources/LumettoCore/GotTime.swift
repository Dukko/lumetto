// How long a task might take, for "Got time?". A time written in the title wins, then your own
// correction, then a guess from Apple's on-device model. Kept on this device.
import Foundation
import FoundationModels

public enum GotTime {
    /// Stored for "longer than an hour" and for "can't tell".
    public static let long = 120, unknown = 0

    /// Where choices and guesses are kept. Tests give it their own.
    nonisolated(unsafe) static var defaults = UserDefaults.standard

    private static let choicesKey = "timeChoices", guessesKey = "timeGuesses"

    private static func table(_ key: String) -> [String: Int] {
        defaults.dictionary(forKey: key) as? [String: Int] ?? [:]
    }
    private static func normal(_ text: String) -> String {
        text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    private static func guessKey(_ title: String, _ notes: String?) -> String {
        normal(title + " | " + (notes ?? "").prefix(200))
    }

    /// "(15 min)" or "2 hours" in the title, or "(15 min)" in the notes.
    public static func written(_ title: String, notes: String? = nil) -> Int? {
        let unit = #"(\d{1,3})\s*-?\s*(minutes|minute|mins|min|hours|hour|hrs|hr)\b"#
        func read(_ text: String, _ pattern: String) -> Int? {
            guard let match = try? Regex(pattern).ignoresCase().firstMatch(in: text),
                  let number = match.output[1].substring.flatMap({ Int($0) }),
                  let word = match.output[2].substring?.lowercased(), number > 0 else { return nil }
            return word.hasPrefix("h") ? number * 60 : number
        }
        // "Call in 2 hours" says when, not how long.
        let length = title.replacingOccurrences(of: #"(?<!-)\bin\s+"# + unit, with: "",
                                                options: [.regularExpression, .caseInsensitive])
        return read(length, unit) ?? notes.flatMap { read($0, #"\(\s*~?"# + unit + #"\s*\)"#) }
    }

    /// Minutes and whether it is only a guess. Nil until something is known.
    public static func estimate(_ title: String, notes: String?) -> (minutes: Int, guess: Bool)? {
        if let mine = table(choicesKey)[normal(title)] { return (mine, false) }
        if let written = written(title, notes: notes) { return (written, false) }
        return table(guessesKey)[guessKey(title, notes)].map { ($0, true) }
    }

    public static func choose(_ minutes: Int, for title: String) {
        var all = table(choicesKey)
        all[normal(title)] = minutes
        defaults.set(all, forKey: choicesKey)
    }

    public static func label(_ minutes: Int, guess: Bool) -> String {
        if minutes == unknown { return "?" }
        if minutes == long { return "60+" }
        return guess ? "~\(minutes)" : "\(minutes) min"
    }

    /// Asks the model about one task and remembers the answer. Does nothing if it is already known.
    public static func guess(_ title: String, notes: String?) async {
        guard estimate(title, notes: notes) == nil, SystemLanguageModel.default.isAvailable else { return }
        let answers = ["5", "15", "30", "60", "longer", "unclear"]
        do {
            let minutes = DynamicGenerationSchema(name: "Minutes", anyOf: answers)
            let root = DynamicGenerationSchema(name: "Estimate", description: nil, properties: [
                .init(name: "minutes", description: "Minutes of hands-on time", schema: minutes),
            ])
            let session = LanguageModelSession(instructions: """
                Estimate how many minutes of hands-on time a to-do takes one adult. Don't count time \
                a machine runs on its own, or waiting. A short message or a quick swap is 5. A short \
                form or sign-up is 15, including a tax or payroll form. Paying bills online is 15. Planning or cleaning a few things is 30. A thorough job is 60. \
                Big work such as grading or a report is longer. If the words don't say what the job \
                is, answer unclear.
                """)
            #if compiler(>=6.4)
            let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 40)
            #else
            let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: 40)
            #endif
            let detail = (notes ?? "").isEmpty ? "" : "\nNotes: \(notes!.prefix(300))"
            let response = try await session.respond(to: "To-do: \(title)\(detail)",
                schema: GenerationSchema(root: root, dependencies: []), options: options)
            let answer = try response.content.value(String.self, forProperty: "minutes")
            var all = table(guessesKey)
            // Edited tasks leave old entries behind, so start over now and then.
            if all.count > 500 { all = [:] }
            all[guessKey(title, notes)] = Int(answer) ?? (answer == "longer" ? long : unknown)
            defaults.set(all, forKey: guessesKey)
        } catch {}
    }

    /// Known to take no longer than `budget` minutes. A task nobody can size doesn't count.
    public static func fits(_ title: String, notes: String?, in budget: Int) -> Bool {
        estimate(title, notes: notes).map { $0.minutes != unknown && $0.minutes <= budget } == true
    }

    /// Calls and bookings need the other side to be open: weekdays, nine to five.
    public static func possible(_ title: String, at now: Date = .now) -> Bool {
        let needsOffice = title.range(of: #"^\s*(call|phone|schedule|book|check with)\b"#,
                                      options: [.regularExpression, .caseInsensitive]) != nil
        guard needsOffice else { return true }
        let cal = Calendar.current
        return !cal.isDateInWeekend(now) && (9..<17).contains(cal.component(.hour, from: now))
    }

    public static func isShoppingList(_ name: String) -> Bool {
        name.range(of: #"grocer|shopping|needs\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
