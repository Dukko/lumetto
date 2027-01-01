// Generic Markdown / Obsidian vault engine using Security-Scoped Bookmarks.
// Strictly excludes dot-folders, user-configured excluded folders, and symlink escapes.
// Creates prep notes strictly with O_CREAT | O_EXCL so existing notes are never overwritten.
import Darwin
import Foundation

public struct LocalVaultSettings: Codable, Equatable, Sendable {
    public var excludedFolders: [String]
    public var prepNotesSubfolder: String
    public var peopleSubfolder: String
    public var templatesSubfolder: String

    public static let defaultExcludedFolders = ["node_modules", "templates", "private", "backups"]

    public init(
        excludedFolders: [String] = LocalVaultSettings.defaultExcludedFolders,
        prepNotesSubfolder: String = "Meeting Notes",
        peopleSubfolder: String = "",
        templatesSubfolder: String = ""
    ) {
        self.excludedFolders = excludedFolders
        self.prepNotesSubfolder = prepNotesSubfolder
        self.peopleSubfolder = peopleSubfolder
        self.templatesSubfolder = templatesSubfolder
    }

    private static let key = "lumetto.vault.settings"

    public static func load() -> LocalVaultSettings {
        UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(LocalVaultSettings.self, from: $0) }
            ?? LocalVaultSettings()
    }

    public func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}

public struct LocalVaultNote: Codable, Identifiable, Hashable, Sendable {
    public var relPath: String
    public var folder: String
    public var title: String
    public var date: String?
    public var snippet: String
    public var obsidianUri: String
    public var content: String?
    public var actionItems: [String]
    public var id: String { relPath }

    public init(
        relPath: String,
        folder: String,
        title: String,
        date: String? = nil,
        snippet: String = "",
        obsidianUri: String = "",
        content: String? = nil,
        actionItems: [String] = []
    ) {
        self.relPath = relPath
        self.folder = folder
        self.title = title
        self.date = date
        self.snippet = snippet
        self.obsidianUri = obsidianUri
        self.content = content
        self.actionItems = actionItems
    }
}

public struct LocalVaultFolder: Codable, Identifiable, Hashable, Sendable {
    public var name: String
    public var path: String
    public var noteCount: Int
    public var id: String { path }

    public init(name: String, path: String, noteCount: Int) {
        self.name = name
        self.path = path
        self.noteCount = noteCount
    }
}

public struct LocalVaultListing: Codable, Equatable, Sendable {
    public var path: String
    public var breadcrumbs: [(name: String, path: String)]
    public var folders: [LocalVaultFolder]
    public var notes: [LocalVaultNote]

    public struct Crumb: Codable, Equatable, Identifiable, Sendable {
        public var name: String
        public var path: String
        public var id: String { path }
        public init(name: String, path: String) {
            self.name = name
            self.path = path
        }
    }

    public var crumbs: [Crumb]

    enum CodingKeys: String, CodingKey { case path, crumbs, folders, notes }

    public init(path: String, crumbs: [Crumb], folders: [LocalVaultFolder], notes: [LocalVaultNote]) {
        self.path = path
        self.crumbs = crumbs
        self.breadcrumbs = crumbs.map { ($0.name, $0.path) }
        self.folders = folders
        self.notes = notes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        crumbs = try c.decode([Crumb].self, forKey: .crumbs)
        breadcrumbs = crumbs.map { ($0.name, $0.path) }
        folders = try c.decode([LocalVaultFolder].self, forKey: .folders)
        notes = try c.decode([LocalVaultNote].self, forKey: .notes)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(path, forKey: .path)
        try c.encode(crumbs, forKey: .crumbs)
        try c.encode(folders, forKey: .folders)
        try c.encode(notes, forKey: .notes)
    }

    public static func == (lhs: LocalVaultListing, rhs: LocalVaultListing) -> Bool {
        lhs.path == rhs.path && lhs.crumbs == rhs.crumbs && lhs.folders == rhs.folders && lhs.notes == rhs.notes
    }
}

public final class LocalVaultEngine: @unchecked Sendable {
    public static let shared = LocalVaultEngine()

    public enum Failure: LocalizedError, Sendable {
        case notConfigured
        case bookmarkStale
        case outsideVault
        case fileExists
        case writeFailed(Int32)

        public var errorDescription: String? {
            switch self {
            case .notConfigured: "Choose a Markdown or Obsidian folder in Settings to enable Vault."
            case .bookmarkStale: "Please re-select your Vault folder in Settings to restore folder access."
            case .outsideVault: "Access denied: path is outside the configured Vault folder."
            case .fileExists: "A note with that name already exists."
            case .writeFailed(let code): "Could not write note (POSIX error \(code))."
            }
        }
    }

    private let pinsKey = "lumetto.local.vault.pins"
    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // MARK: - Security-Scoped Bookmark Persistence

    public var isConfigured: Bool {
        KeychainSecrets.readData(.vaultBookmark) != nil
    }

    public var vaultDisplayName: String? {
        guard let url = resolveBookmarkedURL(refreshIfStale: false) else { return nil }
        return url.lastPathComponent
    }

    public func saveFolderBookmark(_ url: URL) throws {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        #if os(macOS)
        let data = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        let data = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        #endif
        KeychainSecrets.writeData(data, for: .vaultBookmark)
    }

    public func clearBookmark() {
        KeychainSecrets.delete(.vaultBookmark)
    }

    private func resolveBookmarkedURL(refreshIfStale: Bool = true) -> URL? {
        guard let data = KeychainSecrets.readData(.vaultBookmark) else { return nil }
        var isStale = false
        #if os(macOS)
        let options: URL.BookmarkResolutionOptions = .withSecurityScope
        #else
        let options: URL.BookmarkResolutionOptions = []
        #endif
        guard let url = try? URL(resolvingBookmarkData: data, options: options, relativeTo: nil, bookmarkDataIsStale: &isStale) else {
            return nil
        }
        if isStale && refreshIfStale {
            try? saveFolderBookmark(url)
        }
        return url
    }

    public func withVaultRoot<T>(_ work: (URL) throws -> T) throws -> T {
        guard let root = resolveBookmarkedURL() else { throw Failure.notConfigured }
        let accessed = root.startAccessingSecurityScopedResource()
        defer { if accessed { root.stopAccessingSecurityScopedResource() } }
        return try work(root)
    }

    // MARK: - Pure Directory Operations (Testable on any temporary root URL)

    public func isExcludedFolder(_ name: String, settings: LocalVaultSettings) -> Bool {
        if name.hasPrefix(".") { return true }
        let lower = name.lowercased()
        return settings.excludedFolders.contains { $0.trimmingCharacters(in: .whitespaces).lowercased() == lower }
    }

    public func safeURL(relPath: String, root: URL, settings: LocalVaultSettings = .load()) throws -> URL {
        let cleaned = relPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let rootReal = root.resolvingSymlinksInPath().standardizedFileURL
        if cleaned.isEmpty { return rootReal }
        for part in cleaned.split(separator: "/") {
            let s = String(part)
            if s == ".." || s == "." || s.hasPrefix(".") || isExcludedFolder(s, settings: settings) {
                throw Failure.outsideVault
            }
        }
        let candidate = rootReal.appendingPathComponent(cleaned)
        let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = rootReal.path.hasSuffix("/") ? rootReal.path : rootReal.path + "/"
        guard resolved.path == rootReal.path || resolved.path.hasPrefix(rootPrefix) else {
            throw Failure.outsideVault
        }
        return resolved
    }

    /// Walks the vault safely (skipping dot-folders, excluded folders, and symlink escapes).
    public func indexNotes(in root: URL, settings: LocalVaultSettings = .load()) -> [LocalVaultNote] {
        let fm = FileManager.default
        let rootReal = root.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = rootReal.path.hasSuffix("/") ? rootReal.path : rootReal.path + "/"
        let vaultName = rootReal.lastPathComponent
        var out: [LocalVaultNote] = []

        func walk(_ dir: URL, relDir: String) {
            guard let children = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            for item in children {
                let name = item.lastPathComponent
                if name.hasPrefix(".") { continue }
                let resolved = item.resolvingSymlinksInPath().standardizedFileURL
                // Reject any symlink escaping the vault root
                guard resolved.path.hasPrefix(rootPrefix) else { continue }
                let vals = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
                if vals?.isDirectory == true {
                    if isExcludedFolder(name, settings: settings) { continue }
                    let nextRel = relDir.isEmpty ? name : "\(relDir)/\(name)"
                    walk(resolved, relDir: nextRel)
                } else if name.lowercased().hasSuffix(".md") {
                    let relPath = relDir.isEmpty ? name : "\(relDir)/\(name)"
                    let content = (try? String(contentsOf: resolved, encoding: .utf8)) ?? ""
                    let title = Self.extractTitle(from: content, fallbackFile: name)
                    let date = Self.extractDate(from: name, content: content, modified: vals?.contentModificationDate)
                    let snippet = Self.extractSnippet(from: content)
                    let uri = Self.obsidianURI(vaultName: vaultName, relPath: relPath)
                    out.append(LocalVaultNote(
                        relPath: relPath,
                        folder: relDir.isEmpty ? "Vault" : relDir.split(separator: "/").first.map(String.init) ?? relDir,
                        title: title,
                        date: date,
                        snippet: snippet,
                        obsidianUri: uri,
                        content: nil,
                        actionItems: []
                    ))
                }
            }
        }

        walk(rootReal, relDir: "")
        return out.sorted { ($0.date ?? "", $0.title.lowercased()) > ($1.date ?? "", $1.title.lowercased()) }
    }

    public func browse(subpath: String, in root: URL, settings: LocalVaultSettings = .load()) throws -> LocalVaultListing {
        let fm = FileManager.default
        let clean = subpath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let rootReal = root.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = rootReal.path.hasSuffix("/") ? rootReal.path : rootReal.path + "/"
        let targetDir = clean.isEmpty ? rootReal : try safeURL(relPath: clean, root: root, settings: settings)
        let prefix = clean.isEmpty ? "" : clean + "/"
        let vaultName = rootReal.lastPathComponent

        var folderCounts: [String: Int] = [:]
        var directNotes: [LocalVaultNote] = []

        func countMarkdown(in dir: URL) -> Int {
            guard let children = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { return 0 }
            var total = 0
            for item in children {
                let name = item.lastPathComponent
                if name.hasPrefix(".") { continue }
                let resolved = item.resolvingSymlinksInPath().standardizedFileURL
                guard resolved.path.hasPrefix(rootPrefix) else { continue }
                if (try? resolved.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    if isExcludedFolder(name, settings: settings) { continue }
                    total += countMarkdown(in: resolved)
                } else if name.lowercased().hasSuffix(".md") {
                    total += 1
                }
            }
            return total
        }

        if let children = try? fm.contentsOfDirectory(
            at: targetDir,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            for item in children {
                let name = item.lastPathComponent
                if name.hasPrefix(".") { continue }
                let resolved = item.resolvingSymlinksInPath().standardizedFileURL
                guard resolved.path.hasPrefix(rootPrefix) else { continue }
                let vals = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
                if vals?.isDirectory == true {
                    if isExcludedFolder(name, settings: settings) { continue }
                    let count = countMarkdown(in: resolved)
                    if count > 0 { folderCounts[name] = count }
                } else if name.lowercased().hasSuffix(".md") {
                    let relPath = prefix + name
                    let content = (try? String(contentsOf: resolved, encoding: .utf8)) ?? ""
                    directNotes.append(LocalVaultNote(
                        relPath: relPath,
                        folder: clean.isEmpty ? "Vault" : clean.split(separator: "/").first.map(String.init) ?? clean,
                        title: Self.extractTitle(from: content, fallbackFile: name),
                        date: Self.extractDate(from: name, content: content, modified: vals?.contentModificationDate),
                        snippet: Self.extractSnippet(from: content),
                        obsidianUri: Self.obsidianURI(vaultName: vaultName, relPath: relPath),
                        content: nil,
                        actionItems: []
                    ))
                }
            }
        }
        directNotes.sort { ($0.date ?? "", $0.title.lowercased()) > ($1.date ?? "", $1.title.lowercased()) }

        let folders = folderCounts.map { name, count in
            LocalVaultFolder(name: name, path: prefix + name, noteCount: count)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        var crumbs = [LocalVaultListing.Crumb(name: root.lastPathComponent, path: "")]
        if !clean.isEmpty {
            var acc = ""
            for part in clean.split(separator: "/").map(String.init) {
                acc = acc.isEmpty ? part : "\(acc)/\(part)"
                crumbs.append(LocalVaultListing.Crumb(name: part, path: acc))
            }
        }

        return LocalVaultListing(path: clean, crumbs: crumbs, folders: folders, notes: directNotes)
    }

    public func search(
        query: String,
        folderFilter: String = "all",
        limit: Int = 30,
        in root: URL,
        settings: LocalVaultSettings = .load()
    ) -> [LocalVaultNote] {
        let fm = FileManager.default
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let terms = q.split(whereSeparator: \.isWhitespace).map(String.init)
        let rootReal = root.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = rootReal.path.hasSuffix("/") ? rootReal.path : rootReal.path + "/"
        let vaultName = rootReal.lastPathComponent
        let filterLower = folderFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hasFolderFilter = !filterLower.isEmpty && filterLower != "all"

        var scored: [(score: Int, note: LocalVaultNote)] = []

        func walk(_ dir: URL, relDir: String) {
            guard let children = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            for item in children {
                let name = item.lastPathComponent
                if name.hasPrefix(".") { continue }
                let resolved = item.resolvingSymlinksInPath().standardizedFileURL
                guard resolved.path.hasPrefix(rootPrefix) else { continue }
                let vals = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
                if vals?.isDirectory == true {
                    if isExcludedFolder(name, settings: settings) { continue }
                    let nextRel = relDir.isEmpty ? name : "\(relDir)/\(name)"
                    walk(resolved, relDir: nextRel)
                } else if name.lowercased().hasSuffix(".md") {
                    let relPath = relDir.isEmpty ? name : "\(relDir)/\(name)"
                    if hasFolderFilter {
                        let firstFolder = relPath.split(separator: "/").first.map { String($0).lowercased() } ?? ""
                        if firstFolder != filterLower && !relPath.lowercased().hasPrefix(filterLower + "/") {
                            continue
                        }
                    }
                    let body = (try? String(contentsOf: resolved, encoding: .utf8)) ?? ""
                    let title = Self.extractTitle(from: body, fallbackFile: name)
                    let date = Self.extractDate(from: name, content: body, modified: vals?.contentModificationDate)
                    let baseSnippet = Self.extractSnippet(from: body)
                    let folder = relDir.isEmpty ? "Vault" : relDir.split(separator: "/").first.map(String.init) ?? relDir
                    let note = LocalVaultNote(
                        relPath: relPath,
                        folder: folder,
                        title: title,
                        date: date,
                        snippet: baseSnippet,
                        obsidianUri: Self.obsidianURI(vaultName: vaultName, relPath: relPath),
                        content: nil,
                        actionItems: []
                    )
                    if terms.isEmpty {
                        scored.append((1, note))
                        continue
                    }
                    let titleLower = title.lowercased()
                    let pathLower = relPath.lowercased()
                    let bodyLower = body.lowercased()

                    var score = 0
                    var matchedAll = true
                    for term in terms {
                        if titleLower.contains(term) { score += 10 }
                        else if pathLower.contains(term) { score += 5 }
                        else if bodyLower.contains(term) { score += 2 }
                        else { matchedAll = false; break }
                    }
                    if matchedAll {
                        var enriched = note
                        if let firstTerm = terms.first {
                            enriched.snippet = Self.snippetAround(term: firstTerm, in: body) ?? baseSnippet
                        }
                        scored.append((score, enriched))
                    }
                }
            }
        }

        walk(rootReal, relDir: "")
        scored.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            return ($0.note.date ?? "") > ($1.note.date ?? "")
        }
        return Array(scored.prefix(max(1, limit)).map(\.note))
    }

    public func readNote(relPath: String, in root: URL, settings: LocalVaultSettings = .load()) throws -> LocalVaultNote {
        let url = try safeURL(relPath: relPath, root: root, settings: settings)
        let content = try String(contentsOf: url, encoding: .utf8)
        let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        let cleanRel = relPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let name = url.lastPathComponent
        let folder = cleanRel.contains("/") ? String(cleanRel.split(separator: "/").first ?? "") : "Vault"
        let actionItems = NoteToDos.find(in: content, meeting: false).map(\.title)
        return LocalVaultNote(
            relPath: cleanRel,
            folder: folder,
            title: Self.extractTitle(from: content, fallbackFile: name),
            date: Self.extractDate(from: name, content: content, modified: vals?.contentModificationDate),
            snippet: Self.extractSnippet(from: content),
            obsidianUri: Self.obsidianURI(vaultName: root.lastPathComponent, relPath: cleanRel),
            content: content,
            actionItems: actionItems
        )
    }

    /// Creates a new meeting prep note strictly using POSIX `O_CREAT | O_EXCL` so existing files
    /// are NEVER overwritten. Automatically appends `-2`, `-3`, ... on collision.
    @discardableResult
    public func createPrepNote(
        title: String,
        date: String,
        body: String? = nil,
        itemKey: String? = nil,
        in root: URL,
        settings: LocalVaultSettings = .load()
    ) throws -> LocalVaultNote {
        let subfolder = settings.prepNotesSubfolder
            .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let safeFolder = subfolder.isEmpty ? "Meeting Notes" : subfolder
        let targetDir = try safeURL(relPath: safeFolder, root: root, settings: settings)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        let slug = title
            .replacingOccurrences(of: #"[\\/:*?"<>|]+"#, with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = slug.isEmpty ? "Meeting" : String(slug.prefix(80))
        let dayPrefix = date.count >= 10 ? String(date.prefix(10)) : DateParser.day.string(from: .now)
        let baseName = "\(dayPrefix) - \(cleanTitle)"

        let markdown = body ?? """
        ---
        title: "\(cleanTitle.replacingOccurrences(of: "\"", with: "\\\""))"
        date: \(dayPrefix)
        tags: [meeting-prep]
        ---

        # \(cleanTitle)

        Goal: 

        1. 

        Good to know:
        - 
        """

        // Strictly non-destructive atomic file creation using O_CREAT | O_EXCL.
        var createdFileURL: URL?
        var createdRelPath: String = ""
        for attempt in 1...99 {
            let fileName = attempt == 1 ? "\(baseName).md" : "\(baseName)-\(attempt).md"
            let relPath = "\(safeFolder)/\(fileName)"
            let candidate = try safeURL(relPath: relPath, root: root, settings: settings)
            let fd = Darwin.open(candidate.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
            if fd >= 0 {
                defer { Darwin.close(fd) }
                let bytes = Array(markdown.utf8)
                let written = bytes.withUnsafeBytes { ptr -> Int in
                    guard let base = ptr.baseAddress else { return 0 }
                    return Darwin.write(fd, base, bytes.count)
                }
                if written < 0 {
                    throw Failure.writeFailed(errno)
                }
                createdFileURL = candidate
                createdRelPath = relPath
                break
            } else if errno == EEXIST {
                continue
            } else {
                throw Failure.writeFailed(errno)
            }
        }
        guard createdFileURL != nil else { throw Failure.fileExists }
        if let itemKey, !itemKey.isEmpty {
            _ = setPinned(itemKey: itemKey, relPath: createdRelPath, pinned: true)
        }
        return try readNote(relPath: createdRelPath, in: root, settings: settings)
    }

    // MARK: - Pinning & Matching

    public func pinnedPaths(for itemKey: String) -> [String] {
        lock.withLock {
            let map = defaults.dictionary(forKey: pinsKey) as? [String: [String]] ?? [:]
            return map[itemKey] ?? []
        }
    }

    @discardableResult
    public func setPinned(itemKey: String, relPath: String, pinned: Bool) -> [String] {
        lock.withLock {
            var map = defaults.dictionary(forKey: pinsKey) as? [String: [String]] ?? [:]
            var list = map[itemKey] ?? []
            if pinned {
                if !list.contains(relPath) { list.insert(relPath, at: 0) }
            } else {
                list.removeAll { $0 == relPath }
            }
            if list.isEmpty { map.removeValue(forKey: itemKey) } else { map[itemKey] = list }
            defaults.set(map, forKey: pinsKey)
            return list
        }
    }

    public func match(
        itemKey: String,
        title: String,
        date: String,
        in root: URL,
        settings: LocalVaultSettings = .load()
    ) -> (pinned: [LocalVaultNote], exact: [LocalVaultNote], previous: [LocalVaultNote]) {
        let all = indexNotes(in: root, settings: settings)
        let byPath = Dictionary(uniqueKeysWithValues: all.map { ($0.relPath, $0) })
        let pinned = pinnedPaths(for: itemKey).compactMap { byPath[$0] }
        let pinnedSet = Set(pinned.map(\.relPath))

        let tokens = title.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { $0.count >= 3 && !["the", "and", "for", "with", "meeting", "sync", "call"].contains($0) }

        guard !tokens.isEmpty else { return (pinned, [], []) }

        let dayPrefix = String(date.prefix(10))
        var exact: [LocalVaultNote] = []
        var previous: [LocalVaultNote] = []

        for note in all where !pinnedSet.contains(note.relPath) {
            let hay = "\(note.title) \(note.relPath)".lowercased()
            let hits = tokens.filter { hay.contains($0) }.count
            guard hits > 0, (tokens.count == 1 || hits >= min(2, tokens.count)) else { continue }
            if !dayPrefix.isEmpty && (note.date == dayPrefix || note.relPath.contains(dayPrefix)) {
                exact.append(note)
            } else {
                previous.append(note)
            }
        }
        return (pinned, Array(exact.prefix(5)), Array(previous.prefix(6)))
    }

    // MARK: - Markdown metadata extraction

    private static func extractTitle(from content: String, fallbackFile: String) -> String {
        for raw in content.components(separatedBy: .newlines).prefix(20) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("# ") {
                let heading = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !heading.isEmpty { return heading }
            }
        }
        return fallbackFile.replacingOccurrences(of: #"\.md$"#, with: "", options: [.regularExpression, .caseInsensitive])
    }

    private static func extractDate(from fileName: String, content: String, modified: Date?) -> String? {
        if let match = fileName.firstMatch(of: #/(\d{4}-\d{2}-\d{2})/#) {
            return String(match.1)
        }
        for raw in content.components(separatedBy: .newlines).prefix(12) {
            if let match = raw.firstMatch(of: #/^date:\s*(\d{4}-\d{2}-\d{2})/#) {
                return String(match.1)
            }
        }
        return modified.map { DateParser.day.string(from: $0) }
    }

    private static func extractSnippet(from content: String) -> String {
        var inFrontmatter = false
        var lines: [String] = []
        for (i, raw) in content.components(separatedBy: .newlines).enumerated() {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if i == 0 && t == "---" { inFrontmatter = true; continue }
            if inFrontmatter {
                if t == "---" { inFrontmatter = false }
                continue
            }
            if t.isEmpty || t.hasPrefix("#") { continue }
            lines.append(t)
            if lines.count >= 2 { break }
        }
        return String(lines.joined(separator: " ").prefix(180))
    }

    private static func snippetAround(term: String, in body: String) -> String? {
        guard let range = body.range(of: term, options: .caseInsensitive) else { return nil }
        let start = body.index(range.lowerBound, offsetBy: -50, limitedBy: body.startIndex) ?? body.startIndex
        let end = body.index(range.upperBound, offsetBy: 110, limitedBy: body.endIndex) ?? body.endIndex
        return String(body[start..<end])
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func obsidianURI(vaultName: String, relPath: String) -> String {
        var comps = URLComponents()
        comps.scheme = "obsidian"
        comps.host = "open"
        comps.queryItems = [
            URLQueryItem(name: "vault", value: vaultName),
            URLQueryItem(name: "file", value: relPath),
        ]
        return comps.url?.absoluteString ?? ""
    }
}
