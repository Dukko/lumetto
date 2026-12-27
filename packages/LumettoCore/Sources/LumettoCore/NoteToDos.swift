// Finds the owner's to-dos in a note's Markdown with plain rules, so nothing is guessed and no
// note text leaves the device. Foundation only, so tests/note_todos_check.swift can compile it alone.
import Foundation

public struct NoteToDo: Equatable, Sendable {
    public var title: String
    public var detail: String
    public init(title: String, detail: String) {
        self.title = title
        self.detail = detail
    }
}

public enum NoteToDos: Sendable {
    /// Optional user display name stored in UserDefaults for matching owner-attributed action items.
    /// Empty by default (no personal name hardcoded).
    public static var owner: String {
        get { UserDefaults.standard.string(forKey: "lumetto.ownerName") ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "lumetto.ownerName") }
    }

    /// Finds open checkboxes, `TODO:` items, and optionally owner-attributed action items in Markdown.
    public static func find(in markdown: String, meeting: Bool, owner: String? = nil) -> [NoteToDo] {
        let activeOwner = (owner ?? Self.owner).trimmingCharacters(in: .whitespacesAndNewlines)
        var out: [NoteToDo] = []
        /// The heading level of the "Next Steps" section being read, if in one.
        var section: Int?
        /// Set by a sub-heading or bullet that is only a person's name.
        var groupMine: Bool?
        var groupIndent: Int?
        /// The indent of the last item taken, whose deeper lines describe it.
        var open: Int?

        for raw in markdown.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let indent = raw.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }

            if let match = line.wholeMatch(of: #/(#{1,6})\s+(.*)/#) {
                let level = match.1.count, title = plain(String(match.2))
                open = nil
                groupIndent = nil
                // The transcript is speech, not a list of things to do.
                if title.lowercased() == "transcript" { break }
                if isActionHeading(title) { section = level; groupMine = nil }
                else if let current = section, level > current, isName(title, owner: activeOwner) { groupMine = names(title, owner: activeOwner) }
                else if let current = section, level > current { groupMine = nil }
                else { section = nil; groupMine = nil }
                continue
            }

            var body: String?
            var checkbox = false, done = false
            if let match = line.wholeMatch(of: #/[-*+]\s+\[([ xX])\]\s*(.*)/#) {
                (body, checkbox, done) = (String(match.2), true, match.1 != " ")
            } else if let match = line.wholeMatch(of: #/(?:[-*+]|\d+\.)\s+(.*)/#) {
                body = String(match.1)
            }

            if let group = groupIndent, indent <= group { groupIndent = nil; groupMine = nil }
            if let parent = open {
                if indent > parent && !checkbox {
                    let more = plain(body ?? line)
                    if out[out.count - 1].detail.count < 400 {
                        out[out.count - 1].detail += (out[out.count - 1].detail.isEmpty ? "" : "\n") + more
                    }
                    continue
                }
                open = nil
            }

            var text = body ?? line
            var todo = false
            if let match = plain(text).wholeMatch(of: #/(?i:to-?do):\s*(.+)/#) { (text, todo) = (String(match.1), true) }
            guard body != nil || todo, !done else { continue }
            // "- Name:" heading a list of that person's items.
            if section != nil && isName(plain(text), owner: activeOwner) {
                groupMine = names(plain(text), owner: activeOwner)
                groupIndent = indent
                continue
            }
            // Only the list's own lines, or those under a name, not the points beneath an item.
            let listed = section != nil && (indent < 2 || groupIndent.map { indent > $0 } == true)
            guard listed || checkbox || todo else { continue }

            let (title, owners) = split(text, owner: activeOwner)
            let mine: Bool
            if let owners { mine = owners }
            else if let groupMine { mine = groupMine }
            else { mine = (!meeting || activeOwner.isEmpty) && (checkbox || todo || listed) }
            guard mine, title.count >= 4 else { continue }
            out.append(NoteToDo(title: String(title.prefix(200)), detail: ""))
            open = indent
        }
        return out
    }

    private static func isActionHeading(_ title: String) -> Bool {
        title.wholeMatch(of: #/(?i)(?:immediate\s+)?(?:next steps?|action items?|to[\s-]?dos?|follow[\s-]?ups?)(?:\s*(?:&|and|\/)\s*.*)?:?/#) != nil
    }

    private static func names(_ text: String, owner: String) -> Bool {
        guard !owner.isEmpty else { return false }
        let escaped = NSRegularExpression.escapedPattern(for: owner)
        return text.range(of: #"(?i)\b"# + escaped + #"\b"#, options: .regularExpression) != nil
    }

    /// One or two capitalised words and nothing else, such as "Alex:" or "Amy Smith".
    private static func isName(_ text: String, owner: String) -> Bool {
        let bare = text.trimmingCharacters(in: CharacterSet(charactersIn: ": "))
        guard bare.wholeMatch(of: #/[A-Z][a-z]+(?: [A-Z][a-z]+)?/#) != nil else { return false }
        return names(bare, owner: owner) || text.hasSuffix(":")
    }

    /// The task's words, and whether its named owners include this one. Nil when nobody is named.
    private static func split(_ raw: String, owner: String) -> (String, Bool?) {
        var text = plain(raw)
        // "… (Alex)" or "… (Sam/Alex)", at the end or followed by more on the same line.
        if let match = text.firstMatch(of: #/\s*\(((?:[A-Z][A-Za-z'-]+(?:\s+[A-Z][A-Za-z'-]+)?)(?:\s*(?:\/|,|&|\+|and)\s*[A-Z][A-Za-z'-]+(?:\s+[A-Z][A-Za-z'-]+)?)*)\)(?=\s*(?:$|[:—–.-]))/#) {
            let who = String(match.1)
            var rest = String(text[match.range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " :—–.-"))
            if !rest.isEmpty { rest = ": " + rest }
            text = String(text[..<match.range.lowerBound]) + rest
            return (tidy(text), owner.isEmpty ? nil : names(who, owner: owner))
        }
        // "Alex: send it" or "Alex/Amy: send it".
        if let match = text.prefixMatch(of: #/([A-Z][a-z]+(?:\s*(?:\/|&|\+|and)\s*[A-Z][a-z]+)*):\s+/#) {
            let who = String(match.1)
            // "Follow-up: …" and the like are labels, not people.
            if names(who, owner: owner) { return (tidy(String(text[match.range.upperBound...])), true) }
            if !["Note", "Follow", "Email", "Next", "Action", "Todo", "Deadline", "Decision"].contains(who) {
                return (tidy(text), owner.isEmpty ? nil : false)
            }
        }
        // "Alex to send it", or shared: "Both Alex and Amy to send it".
        if !owner.isEmpty {
            let escaped = NSRegularExpression.escapedPattern(for: owner)
            let pattern = #"(?:(?i:both)\s+)?(?:[A-Z][a-z]+\s*(?:,|&|\+|and)\s*)*(?i:"# + escaped + #")(?:\s*(?:,|&|\+|and)\s*[A-Z][a-z]+)*\s+(?:to|will)\s+"#
            if let range = text.range(of: "^" + pattern, options: .regularExpression) {
                return (tidy(String(text[range.upperBound...])), true)
            }
        }
        return (tidy(text), nil)
    }

    private static func tidy(_ text: String) -> String {
        let cut = text.trimmingCharacters(in: CharacterSet(charactersIn: " :—–-"))
        return cut.prefix(1).uppercased() + cut.dropFirst()
    }

    /// Without bold, code marks and link syntax.
    private static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: #"\[\[(?:[^\]|]*\|)?([^\]]*)\]\]"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\*\*|__|`|~~"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}
