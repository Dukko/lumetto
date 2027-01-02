import LumettoCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// iOS Vault views supporting both Local-First (Security-Scoped Bookmarks) and Self-Hosted modes.
// Gated by Lumetto Pro (`vault_integration`).

@MainActor
private final class PinBoard: ObservableObject {
    static let shared = PinBoard()
    @Published var notes: [VaultNote] = []
    @Published var failure: String?

    func contains(_ relPath: String) -> Bool { notes.contains { $0.relPath == relPath } }

    func load(_ store: Store) async {
        do { notes = try await store.pinnedNotes() } catch {}
    }

    func toggle(_ relPath: String, _ store: Store) async {
        do {
            notes = try await store.setPinned(relPath, !contains(relPath))
            failure = nil
        } catch {
            failure = "Couldn't change the pin: \(error.localizedDescription)"
        }
    }
}

private struct NoteLink: View {
    let note: VaultNote
    var selectedNote: Binding<String?>? = nil
    @EnvironmentObject var store: Store
    @ObservedObject private var pins = PinBoard.shared

    var body: some View {
        let isSelected = selectedNote?.wrappedValue == note.relPath
        Group {
            if let selectedNote {
                Button {
                    selectedNote.wrappedValue = note.relPath
                } label: {
                    label
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(isSelected ? Color.brass.opacity(0.16) : Color.surface)
            } else {
                NavigationLink {
                    NoteReader(path: note.relPath)
                } label: {
                    label
                }
            }
        }
        .swipeActions(edge: .leading) {
            Button(pins.contains(note.relPath) ? "Unpin" : "Pin",
                   systemImage: pins.contains(note.relPath) ? "pin.slash" : "pin") {
                Task { await pins.toggle(note.relPath, store) }
            }
            .tint(.brass)
        }
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(note.title ?? note.relPath)
            Text([note.folder, note.date].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(Color.brass)
            if let snippet = note.snippet, !snippet.isEmpty {
                Text(snippet).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }
}

private struct FolderView: View {
    let folder: VaultFolder
    var selectedNote: Binding<String?>? = nil
    @EnvironmentObject var store: Store
    @State private var listing: VaultListing?
    @State private var failure: String?

    var body: some View {
        List {
            if let failure { Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(Color.brass) }
            if let crumbs = listing?.breadcrumbs, crumbs.count > 1 {
                Text(crumbs.map(\.name).joined(separator: " › "))
                    .font(.caption).foregroundStyle(Color.muted).listRowBackground(Color.clear)
            }
            if let folders = listing?.folders, !folders.isEmpty {
                Section("Folders") { ForEach(folders) { FolderLink(folder: $0, selectedNote: selectedNote) } }
            }
            if let notes = listing?.notes, !notes.isEmpty {
                Section("Notes") { ForEach(notes) { NoteLink(note: $0, selectedNote: selectedNote).listRowBackground(Color.surface) } }
            }
        }
        .canvasBackground()
        .overlay {
            if listing == nil && failure == nil { ProgressView() }
            if let listing, listing.folders.isEmpty, listing.notes.isEmpty {
                ContentUnavailableView("Empty folder", systemImage: "folder")
            }
        }
        .navigationTitle(folder.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            listing = try await store.browseVault(folder.path)
            failure = nil
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}

private struct FolderLink: View {
    let folder: VaultFolder
    var selectedNote: Binding<String?>? = nil

    var body: some View {
        NavigationLink {
            FolderView(folder: folder, selectedNote: selectedNote)
        } label: {
            Label {
                HStack {
                    Text(folder.name)
                    Spacer()
                    Text("\(folder.noteCount)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            } icon: {
                Image(systemName: "folder").foregroundStyle(Color.brass)
            }
        }
        .listRowBackground(Color.surface)
    }
}

/// Notes pinned to or matching an event or card.
struct NotesSection: View {
    let itemKey: String
    let title: String?
    let date: Date?
    var account = "personal"
    @EnvironmentObject var store: Store
    @ObservedObject private var entitlements = EntitlementStore.shared
    @State private var pinned: [VaultNote] = []
    @State private var matched: [VaultNote]?
    @State private var failure: String?
    @State private var picking = false
    @State private var opened: NotePath?
    @State private var busy = false

    private var day: String {
        guard let date else { return "" }
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    var body: some View {
        Section {
            if !entitlements.has(.vaultIntegration) {
                Button { entitlements.paywallFeature = .vaultIntegration } label: {
                    HStack {
                        Label("Unlock Vault Notes", systemImage: "book.closed")
                        Spacer()
                        ProBadge(feature: .vaultIntegration)
                    }
                }
            } else if store.isLocalMode && !store.isVaultConfigured {
                Text("Select a Markdown or Obsidian folder in Settings → Connections to link notes.")
                    .foregroundStyle(.secondary)
            } else {
                if let failure { Text("Vault unavailable: \(failure)").foregroundStyle(.secondary) }
                ForEach(pinned) { note in
                    NoteLink(note: note)
                        .swipeActions(edge: .trailing) {
                            Button("Unpin here", systemImage: "pin.slash") { unpin(note) }.tint(.muted)
                        }
                        .contextMenu { Button("Unpin here", systemImage: "pin.slash") { unpin(note) } }
                }
                ForEach(matched ?? []) { NoteLink(note: $0) }
                if pinned.isEmpty && matched?.isEmpty != false && failure == nil {
                    Text(matched == nil ? "Checking vault…" : "No matching notes").foregroundStyle(.secondary)
                }
                if title != nil { Button("Prep note", systemImage: "square.and.pencil", action: prep).disabled(busy) }
                Button("Pin note", systemImage: "pin") { picking = true }
            }
        } header: {
            HStack(spacing: 6) {
                Text("Notes from your vault")
                ProBadge(feature: .vaultIntegration)
            }
        }
        .task { if entitlements.has(.vaultIntegration) { await load() } }
        .sheet(isPresented: $picking) { PinPicker(itemKey: itemKey, query: title ?? "") { Task { await load() } } }
        .sheet(item: $opened) { note in
            NavigationStack {
                NoteReader(path: note.id)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { opened = nil } } }
            }
        }
    }

    private func load() async {
        guard !store.isLocalMode || store.isVaultConfigured else { return }
        do {
            let found = try await store.matchVault(itemKey: itemKey, title: title ?? "", date: day)
            pinned = found.pinned ?? []
            var seen = Set(pinned.map(\.id))
            matched = ((found.exactMatches ?? []) + (found.previousMatches ?? [])).filter { seen.insert($0.id).inserted }
            failure = nil
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private func unpin(_ note: VaultNote) {
        Task {
            do {
                try await store.pinVaultNote(itemKey: itemKey, relPath: note.relPath, pinned: false)
                await load()
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func prep() {
        busy = true
        Task {
            do {
                let note = try await store.createVaultPrepNote(title: title ?? "", date: day, account: account, itemKey: itemKey)
                opened = NotePath(id: note.relPath)
                await load()
            } catch {
                failure = error.localizedDescription
            }
            busy = false
        }
    }
}

private struct NotePath: Identifiable {
    let id: String
}

private struct PinPicker: View {
    let itemKey: String
    @State var query: String
    let pinned: () -> Void
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var results: [VaultNote]?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                if let failure { Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(Color.brass) }
                ForEach(results ?? []) { note in
                    Button { pin(note) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(note.title ?? note.relPath).foregroundStyle(Color.parchment)
                            Text([note.folder, note.date].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(Color.brass)
                        }
                    }
                }
                if results?.isEmpty == true { Text("No notes found").foregroundStyle(.secondary) }
            }
            .navigationTitle("Pin a note")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search the vault")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
            .task(id: query) { await search() }
        }
    }

    private func search() async {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { results = nil; return }
        do {
            try await Task.sleep(for: .milliseconds(250))
            results = try await store.searchVault(query: query, scope: "all", limit: 30)
            failure = nil
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private func pin(_ note: VaultNote) {
        Task {
            do {
                try await store.pinVaultNote(itemKey: itemKey, relPath: note.relPath, pinned: true)
                pinned()
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

/// Pinned notes above the folders; typing searches everything instead.
struct VaultTab: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var entitlements = EntitlementStore.shared
    @ObservedObject private var pins = PinBoard.shared
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.lumettoTheme) private var activeTheme
    @State private var query = ""
    @State private var scope = "all"
    @State private var root: VaultListing?
    @State private var results: [VaultNote]?
    @State private var failure: String?
    @State private var suggestions: [VaultSuggestion] = []
    @State private var pickingFolder = false
    @State private var vaultTick = 0
    @State private var selectedNotePath: String?

    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        let _ = activeTheme
        Group {
            if !entitlements.has(.vaultIntegration) {
                NavigationStack {
                    proGate
                        .navigationTitle("Vault")
                }
            } else if store.isLocalMode && !store.isVaultConfigured {
                NavigationStack {
                    unconfiguredView
                        .navigationTitle("Vault")
                }
            } else if horizontalSizeClass == .regular {
                NavigationSplitView {
                    vaultList(selectedNote: $selectedNotePath)
                } detail: {
                    NavigationStack {
                        if let path = selectedNotePath {
                            NoteReader(path: path).id(path)
                        } else {
                            ContentUnavailableView(
                                "Select a note",
                                systemImage: "doc.text",
                                description: Text("Choose a note from your vault to read and promote action items.")
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.canvas)
                        }
                    }
                }
            } else {
                NavigationStack {
                    vaultList(selectedNote: nil)
                }
            }
        }
        .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                do {
                    try LocalVaultEngine.shared.saveFolderBookmark(url)
                    vaultTick += 1
                    failure = nil
                } catch {
                    failure = error.localizedDescription
                }
            }
        }
    }

    private var proGate: some View {
        VStack(spacing: 14) {
            Image(systemName: "book.closed").font(.largeTitle).foregroundStyle(Color.brass)
            HStack(spacing: 6) {
                Text("Markdown & Obsidian Vault").font(.headline)
                ProBadge(feature: .vaultIntegration)
            }
            Text("Search, browse, pin, and draft non-destructive meeting prep notes from any local folder.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            Button("Unlock Lumetto Pro") { entitlements.paywallFeature = .vaultIntegration }
                .buttonStyle(.borderedProminent).tint(Color.brass)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.canvas)
    }

    private var unconfiguredView: some View {
        VStack(spacing: 14) {
            Image(systemName: "folder.badge.plus").font(.largeTitle).foregroundStyle(Color.brass)
            Text("Connect a Markdown Vault").font(.headline)
            Text("Pick any local or iCloud Drive folder. Hidden dot-folders, private, backups, templates, and node_modules are excluded automatically.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            Button("Choose Vault Folder") { pickingFolder = true }
                .buttonStyle(.borderedProminent).tint(Color.brass)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.canvas)
    }

    private func vaultList(selectedNote: Binding<String?>?) -> some View {
        let topFolders = Array((root?.folders ?? []).prefix(4))
        return List {
            if let message = failure ?? pins.failure {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(Color.brass)
            }
            if searching {
                ForEach(results ?? []) { NoteLink(note: $0, selectedNote: selectedNote).listRowBackground(Color.surface) }
            } else {
                let suggested = suggestions.filter { !pins.contains($0.note.relPath) }
                if !suggested.isEmpty {
                    Section {
                        ForEach(suggested) { suggestionRow($0, selectedNote: selectedNote).listRowBackground(Color.surface) }
                    } header: {
                        Label("Suggested", systemImage: "sparkles")
                    }
                }
                if !pins.notes.isEmpty {
                    Section("Pinned") { ForEach(pins.notes) { NoteLink(note: $0, selectedNote: selectedNote).listRowBackground(Color.surface) } }
                }
                if let folders = root?.folders, !folders.isEmpty {
                    Section("Folders") { ForEach(folders) { FolderLink(folder: $0, selectedNote: selectedNote) } }
                }
                if let notes = root?.notes, !notes.isEmpty {
                    Section("Notes") { ForEach(notes) { NoteLink(note: $0, selectedNote: selectedNote).listRowBackground(Color.surface) } }
                }
            }
        }
        .canvasBackground()
        .overlay {
            if failure == nil && (searching ? results == nil : root == nil) { ProgressView() }
            if searching && results?.isEmpty == true { ContentUnavailableView.search }
        }
        .navigationTitle(store.vaultDisplayName ?? "Vault")
        .toolbar {
            if store.isLocalMode && !store.isDemoMode {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Folder", systemImage: "folder") { pickingFolder = true }
                }
            }
        }
        .searchable(text: $query, prompt: "Search your Markdown vault…")
        .searchScopes($scope) {
            Text("All").tag("all")
            ForEach(topFolders) { f in
                Text(f.name).tag(f.name.lowercased())
            }
        }
        .task(id: vaultTick) { await loadRoot() }
        .refreshable {
            await Task {
                await loadRoot()
                await store.forceRefresh(showFeedback: false)
            }.value
        }
        .task(id: query + "\u{0}" + scope) { await search() }
        .task(id: "\(pins.notes.map(\.relPath))\(store.events.count) \(store.reminders.count) \(store.cards.count)") {
            guard !store.isLocalMode else { return }
            let found = await store.vaultCandidates(pinned: Set(pins.notes.map(\.relPath)))
            let ranked = await VaultRanker.rank(found)
            if !Task.isCancelled { suggestions = ranked }
        }
    }

    private func suggestionRow(_ suggestion: VaultSuggestion, selectedNote: Binding<String?>?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let selectedNote {
                Button {
                    selectedNote.wrappedValue = suggestion.note.relPath
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(suggestion.note.title ?? suggestion.note.relPath)
                        Text(suggestion.reason).font(.caption).foregroundStyle(Color.brass)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                NavigationLink {
                    NoteReader(path: suggestion.note.relPath)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(suggestion.note.title ?? suggestion.note.relPath)
                        Text(suggestion.reason).font(.caption).foregroundStyle(Color.brass)
                    }
                }
            }
            HStack {
                Button("Pin", systemImage: "pin") { Task { await pins.toggle(suggestion.note.relPath, store) } }
                Button("Dismiss", systemImage: "xmark") {
                    VaultUsage.dismiss(suggestion.note.relPath)
                    withAnimation { suggestions.removeAll { $0.id == suggestion.id } }
                }
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private func loadRoot() async {
        await pins.load(store)
        do {
            root = try await store.browseVault("")
            failure = nil
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private func search() async {
        results = nil
        guard searching else {
            failure = nil
            return
        }
        try? await Task.sleep(for: .milliseconds(250))
        if Task.isCancelled { return }
        do {
            let found = try await store.searchVault(query: query, scope: scope, limit: 30)
            if Task.isCancelled { return }
            results = found
            failure = nil
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}

struct NoteReader: View {
    let path: String
    @EnvironmentObject var store: Store
    @ObservedObject private var pins = PinBoard.shared
    @Environment(\.openURL) private var openURL
    @State private var note: VaultNote?
    @State private var failure: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let note {
                    Text(note.title ?? note.relPath).font(.title2.bold())
                    if let items = note.actionItems, !items.isEmpty {
                        GroupBox("Action items") {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                                    HStack(alignment: .firstTextBaseline) {
                                        Text(item).frame(maxWidth: .infinity, alignment: .leading)
                                        Menu("Add", systemImage: "plus.circle") {
                                            Button("Reminder", systemImage: "checklist") { promote(item, .reminder, note) }
                                            Button("Trello Card", systemImage: "rectangle.stack.badge.plus") { promote(item, .card, note) }
                                        }
                                        .labelStyle(.iconOnly)
                                        .font(.title3)
                                        .frame(minWidth: 44, minHeight: 44)
                                        .contentShape(Rectangle())
                                    }
                                }
                            }
                        }
                    }
                    NoteText(markdown: note.content ?? "", promote: { promote($0, $1, note) })
                    Text("Touch and hold text to make a reminder or card.").font(.caption2).foregroundStyle(.secondary)
                } else if let failure {
                    Text(failure).foregroundStyle(Color.brass)
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
        }
        .background(Color.canvas)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button(pins.contains(path) ? "Unpin" : "Pin", systemImage: pins.contains(path) ? "pin.fill" : "pin") {
                Task { await pins.toggle(path, store) }
            }
            if let loaded = note {
                Button("Copy for Granola", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = GranolaMarkdown.format(loaded.content ?? "")
                }
                if let gRaw = loaded.granolaUrl, let gUrl = URL(string: gRaw), gUrl.scheme == "https" || gUrl.scheme == "http" {
                    Button("Granola", systemImage: "waveform") { openURL(gUrl) }
                }
            }
            if let link = note?.obsidianUri, let url = URL(string: link), url.scheme == "obsidian" {
                Button("Open in Obsidian", systemImage: "arrow.up.right.square") { openURL(url) }
            }
        }
        .task {
            await pins.load(store)
            do {
                let found = try await store.readVaultNote(path: path)
                note = found
                VaultUsage.opened(found)
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func promote(_ text: String, _ kind: CaptureKind, _ note: VaultNote) {
        Task { _ = await store.promote(text, to: kind, from: note) }
    }
}
