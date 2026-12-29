import AppKit
import LumettoCore
import SwiftUI

/// The calendar event or Trello card that notes get pinned to.
struct PinTarget: Hashable {
    let itemKey: String
    let label: String
}

/// Opens a note link only if it uses the scheme it is supposed to.
private func open(_ string: String?, schemes: [String]) {
    guard let string, let url = URL(string: string), let scheme = url.scheme?.lowercased(), schemes.contains(scheme) else { return }
    NSWorkspace.shared.open(url)
}

/// Native macOS Security-Scoped folder picker for selecting any local Markdown / Obsidian vault.
@MainActor
func pickLocalVaultFolder() -> Bool {
    let panel = NSOpenPanel()
    panel.title = "Choose Markdown / Obsidian Vault Folder"
    panel.prompt = "Select Vault"
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    guard panel.runModal() == .OK, let url = panel.url else { return false }
    do {
        try LocalVaultEngine.shared.saveFolderBookmark(url)
        return true
    } catch {
        return false
    }
}

private struct NoteRow<Actions: View>: View {
    let note: VaultNote
    let openNote: () -> Void
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .top) {
            Button(action: openNote) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(note.folder ?? "").font(.caption2.bold()).foregroundStyle(Color.brass)
                        Text(note.date ?? "").font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Text(note.title ?? note.relPath)
                    if let snippet = note.snippet, !snippet.isEmpty {
                        Text(snippet).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let uri = note.obsidianUri, !uri.isEmpty {
                Button("Open") { open(uri, schemes: ["obsidian"]) }.help("Open in Obsidian")
            }
            actions
        }
        .controlSize(.small)
    }
}

// MARK: - Vault search and reader

/// Search any bookmarked Markdown / Obsidian vault and read a note.
struct VaultView: View {
    var pinTarget: PinTarget?
    @EnvironmentObject var store: Store
    @ObservedObject private var entitlements = EntitlementStore.shared
    @Environment(\.dismiss) private var dismiss
    @StateObject private var query: Box<String>
    @StateObject private var scope = Box("all")
    @StateObject private var results = Box<[VaultNote]?>(nil)
    @StateObject private var path: Box<String?>
    @StateObject private var failure = Box<String?>(nil)
    @StateObject private var folder = Box("")
    @StateObject private var listing = Box<VaultListing?>(nil)
    @StateObject private var rootFolders = Box<[VaultFolder]>([])
    @StateObject private var pins = Box<[VaultNote]>([])
    @StateObject private var suggestions = Box<[VaultSuggestion]?>(nil)
    @StateObject private var reloadTick = Box(0)
    private let openedOnNote: Bool

    init(pinTarget: PinTarget? = nil, query: String = "", path: String? = nil) {
        self.pinTarget = pinTarget
        _query = StateObject(wrappedValue: Box(query))
        _path = StateObject(wrappedValue: Box(path))
        openedOnNote = path != nil
    }

    var body: some View {
        if !entitlements.has(.vaultIntegration) {
            PaywallSheet(highlightedFeature: .vaultIntegration)
        } else {
            VStack(spacing: 0) {
                if store.isLocalMode && !store.isVaultConfigured {
                    unconfiguredView
                } else if let notePath = path.value {
                    NoteReader(path: notePath, pinTarget: pinTarget, back: openedOnNote ? nil : { path.value = nil },
                               isPinned: isPinned(notePath), togglePin: { togglePin(notePath) },
                               backLabel: browsing ? "Back to Folders" : "Back to Results")
                } else {
                    search
                }
                Divider()
                HStack {
                    if store.isLocalMode && !store.isDemoMode && store.isVaultConfigured {
                        Button("Change Vault Folder…") {
                            if pickLocalVaultFolder() {
                                folder.value = ""
                                reloadTick.value += 1
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                    Spacer()
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                .padding(10)
            }
            .frame(width: 620, height: 640)
            .task(id: reloadTick.value) {
                if let found = try? await store.pinnedNotes() { pins.value = found }
                if let root = try? await store.browseVault("") { rootFolders.value = root.folders }
                guard pinTarget == nil, !openedOnNote, !store.isLocalMode else { return }
                let candidates = await store.vaultCandidates(pinned: Set(pins.value.map(\.relPath)))
                let ranked = await VaultRanker.rank(candidates)
                if !Task.isCancelled { suggestions.value = ranked }
            }
        }
    }

    private var unconfiguredView: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "folder.badge.plus").font(.largeTitle).foregroundStyle(Color.brass)
            Text("Connect a Markdown or Obsidian Vault").font(.headline)
            Text("Choose any local folder. Hidden dot-folders, private, backups, templates, and node_modules are excluded automatically.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 400)
            Button("Choose Vault Folder…") {
                if pickLocalVaultFolder() { reloadTick.value += 1 }
            }
            .buttonStyle(.borderedProminent).tint(Color.brass)
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var browsing: Bool { query.value.trimmingCharacters(in: .whitespaces).isEmpty }
    private func isPinned(_ relPath: String) -> Bool { pins.value.contains { $0.relPath == relPath } }

    private func togglePin(_ relPath: String) {
        Task {
            do {
                pins.value = try await store.setPinned(relPath, !isPinned(relPath))
                failure.value = nil
            } catch {
                failure.value = "Couldn't change the pin: \(error.localizedDescription)"
            }
        }
    }

    private func row(_ note: VaultNote) -> some View {
        NoteRow(note: note, openNote: { path.value = note.relPath }) {
            if pinTarget == nil {
                let pinned = isPinned(note.relPath)
                Button(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.fill" : "pin") { togglePin(note.relPath) }
                    .labelStyle(.iconOnly)
                    .help(pinned ? "Unpin from the vault" : "Pin to the top of the vault")
            }
        }
    }

    @ViewBuilder private var suggested: some View {
        let shown = suggestions.value?.filter { !isPinned($0.id) }
        if let shown, !shown.isEmpty {
            Section("✨ Suggested") {
                ForEach(shown) { suggestion in
                    HStack {
                        Button { path.value = suggestion.id } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(suggestion.note.title ?? suggestion.id).lineLimit(1)
                                Text(suggestion.reason).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Button("Pin", systemImage: "pin") { togglePin(suggestion.id) }
                        Button("Dismiss", systemImage: "xmark") {
                            VaultUsage.dismiss(suggestion.id)
                            suggestions.value?.removeAll { $0.id == suggestion.id }
                        }
                    }
                    .labelStyle(.iconOnly)
                    .controlSize(.small)
                }
            }
        }
    }

    private var folders: some View {
        VStack(alignment: .leading, spacing: 8) {
            let shown = listing.value?.path == folder.value ? listing.value : nil
            if let crumbs = shown?.breadcrumbs, !folder.value.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(crumbs) { crumb in
                            if crumb != crumbs.first { Image(systemName: "chevron.right").font(.caption2) }
                            Button(crumb.name) { folder.value = crumb.path }
                                .buttonStyle(.borderless)
                                .disabled(crumb.path == folder.value)
                        }
                    }
                }
                .scrollIndicators(.never)
            }
            List {
                if folder.value.isEmpty && pinTarget == nil { suggested }
                if folder.value.isEmpty && !pins.value.isEmpty {
                    Section("Pinned") { ForEach(pins.value) { row($0) } }
                }
                if let shown {
                    if !shown.folders.isEmpty {
                        Section("Folders") {
                            ForEach(shown.folders) { sub in
                                Button { folder.value = sub.path } label: {
                                    HStack {
                                        Label(sub.name, systemImage: "folder")
                                        Spacer()
                                        Text("\(sub.noteCount) note\(sub.noteCount == 1 ? "" : "s")")
                                            .font(.caption).foregroundStyle(.secondary)
                                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    if !shown.notes.isEmpty {
                        Section("Notes") { ForEach(shown.notes) { row($0) } }
                    }
                }
            }
            .overlay { if shown == nil && failure.value == nil { ProgressView() } }
        }
        .task(id: "\(folder.value)|\(reloadTick.value)") {
            do {
                let found = try await store.browseVault(folder.value)
                if Task.isCancelled { return }
                listing.value = found
                failure.value = nil
            } catch {
                if !Task.isCancelled { failure.value = error.localizedDescription }
            }
        }
    }

    private var search: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(pinTarget.map { "Pin note — \($0.label)" } ?? (store.vaultDisplayName ?? "Markdown Vault"))
                .font(.headline)
            TextField("Search notes in your vault…", text: $query.value).textFieldStyle(.roundedBorder)
            if browsing {
                if let message = failure.value { warning(message) }
                folders
            } else {
                matches(of: query.value)
            }
        }
        .padding(16)
    }

    private func warning(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(Color.brass)
    }

    private func matches(of text: String) -> some View {
        let topFolders = Array(rootFolders.value.prefix(4))
        return VStack(alignment: .leading, spacing: 10) {
            if !topFolders.isEmpty {
                Picker("Folder", selection: $scope.value) {
                    Text("All").tag("all")
                    ForEach(topFolders) { f in
                        Text(f.name).tag(f.name.lowercased())
                    }
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            if let message = failure.value { warning(message) }
            List(results.value ?? []) { row($0) }
            .overlay {
                if results.value == nil && failure.value == nil { ProgressView() }
                if results.value?.isEmpty == true {
                    Text("No matching notes found.").foregroundStyle(.secondary)
                }
            }
        }
        .task(id: text + "\u{0}" + scope.value) {
            try? await Task.sleep(for: .milliseconds(180))
            if Task.isCancelled { return }
            do {
                let found = try await store.searchVault(query: text, scope: scope.value, limit: 30)
                if Task.isCancelled { return }
                results.value = found
                failure.value = nil
            } catch {
                if !Task.isCancelled { failure.value = error.localizedDescription }
            }
        }
    }
}

private struct NoteReader: View {
    let path: String
    let pinTarget: PinTarget?
    let back: (() -> Void)?
    let isPinned: Bool
    let togglePin: () -> Void
    let backLabel: String
    @EnvironmentObject var store: Store
    @StateObject private var note = Box<VaultNote?>(nil)
    @StateObject private var message = Box<String?>(nil)
    @StateObject private var selection = Box("")

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if let back { Button(backLabel, systemImage: "chevron.left", action: back) }
                Spacer()
                if let loaded = note.value {
                    if let target = pinTarget {
                        Button("Pin to Item", systemImage: "pin") { pin(loaded, to: target) }
                    } else {
                        Button(isPinned ? "Pinned" : "Pin", systemImage: isPinned ? "pin.fill" : "pin", action: togglePin)
                    }
                    if let gUrl = loaded.granolaUrl, !gUrl.isEmpty {
                        Button("Granola") { open(gUrl, schemes: ["https", "http"]) }
                            .help("Open meeting in Granola")
                    }
                    Button("Copy for Granola") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(GranolaMarkdown.format(loaded.content ?? ""), forType: .string)
                        message.value = "Copied for Granola"
                    }
                    .help("Copy clean Markdown formatted for pasting into Granola")
                    if let uri = loaded.obsidianUri, !uri.isEmpty {
                        Button("Open in Obsidian") { open(uri, schemes: ["obsidian"]) }
                    }
                }
            }
            if let text = message.value { Text(text).font(.callout).foregroundStyle(Color.brass) }
            if let loaded = note.value {
                Text(loaded.title ?? loaded.relPath).font(.title3.bold())
                Text([loaded.folder, loaded.date, loaded.relPath].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        actionItems(loaded)
                        NoteText(markdown: loaded.content ?? "", promote: { promote($0, to: $1, from: loaded) },
                                 selected: { selection.value = $0 })
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                selectionBar(loaded)
            } else {
                Spacer()
                if message.value == nil { ProgressView().frame(maxWidth: .infinity) }
                Spacer()
            }
        }
        .padding(16)
        .task(id: path) {
            do {
                let loaded = try await store.readVaultNote(path: path)
                note.value = loaded
                VaultUsage.opened(loaded)
            } catch {
                message.value = "Could not load note: \(error.localizedDescription)"
            }
        }
    }

    @ViewBuilder private func actionItems(_ loaded: VaultNote) -> some View {
        if let items = loaded.actionItems, !items.isEmpty {
            GroupBox("Action items (\(items.count))") {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack {
                        Text(item).frame(maxWidth: .infinity, alignment: .leading)
                        Button("+ Rem") { promote(item, to: .reminder, from: loaded) }
                        Button("+ Trello") { promote(item, to: .card, from: loaded) }
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private func pin(_ loaded: VaultNote, to target: PinTarget) {
        Task {
            do {
                try await store.pinVaultNote(itemKey: target.itemKey, relPath: loaded.relPath, pinned: true)
                message.value = "Pinned to \(target.label)"
            } catch {
                message.value = error.localizedDescription
            }
        }
    }

    private func promote(_ text: String, to kind: CaptureKind, from loaded: VaultNote) {
        Task { message.value = await store.promote(text, to: kind, from: loaded) }
    }

    @ViewBuilder private func selectionBar(_ loaded: VaultNote) -> some View {
        HStack {
            if selection.value.isEmpty {
                Text("Select text, or right-click a line, to make a reminder or card.")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer()
            } else {
                Text("“\(selection.value)”").lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Button("+ Rem") { promote(selection.value, to: .reminder, from: loaded) }
                Button("+ Trello") { promote(selection.value, to: .card, from: loaded) }
            }
        }
        .controlSize(.small)
        .frame(height: 24)
    }
}

// MARK: - Meeting context inside the event and card editors

private struct VaultRequest: Identifiable {
    let id = UUID()
    var query = ""
    var path: String?
}

struct ObsidianSection: View {
    let target: PinTarget
    let title: String
    let date: String
    let account: String
    let isEvent: Bool
    @EnvironmentObject var store: Store
    @ObservedObject private var entitlements = EntitlementStore.shared
    @StateObject private var matches = Box<VaultMatches?>(nil)
    @StateObject private var failure = Box<String?>(nil)
    @StateObject private var request = Box<VaultRequest?>(nil)
    @StateObject private var busy = Box(false)

    private var day: String {
        guard let parsed = DateParser.parse(date) else { return date }
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: parsed)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    var body: some View {
        Section {
            if !entitlements.has(.vaultIntegration) {
                HStack {
                    Text("Link Markdown & Obsidian notes with Lumetto Pro.")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Upgrade") { entitlements.paywallFeature = .vaultIntegration }
                        .buttonStyle(.bordered)
                }
            } else if store.isLocalMode && !store.isVaultConfigured {
                Button("Choose Markdown Vault Folder…") {
                    if pickLocalVaultFolder() { Task { await load() } }
                }
            } else {
                if let message = failure.value { Text("Vault unavailable: \(message)").foregroundStyle(.secondary) }
                if let found = matches.value {
                    group("Pinned", found.pinned, pinned: true)
                    group("Matched for this date", found.exactMatches)
                    group("Previous meetings", found.previousMatches)
                    if (found.pinned ?? []).isEmpty && (found.exactMatches ?? []).isEmpty && (found.previousMatches ?? []).isEmpty {
                        Text(isEvent ? "No matching notes yet. Create a prep note or pin one from your vault."
                                     : "No notes pinned yet. Pin any Markdown note from your vault.")
                            .foregroundStyle(.secondary)
                    }
                } else if failure.value == nil {
                    Text("Checking vault…").foregroundStyle(.secondary)
                }
            }
        } header: {
            HStack {
                Text("Vault")
                ProBadge(feature: .vaultIntegration)
                Spacer()
                if entitlements.has(.vaultIntegration) {
                    if isEvent { Button("+ Prep Note", action: createPrepNote).disabled(busy.value) }
                    Button("+ Pin Note") { request.value = VaultRequest(query: title) }
                }
            }
        }
        .task { if entitlements.has(.vaultIntegration) { await load() } }
        .sheet(item: $request.value, onDismiss: { Task { await load() } }) { open in
            VaultView(pinTarget: target, query: open.query, path: open.path).environmentObject(store)
        }
    }

    @ViewBuilder private func group(_ name: String, _ notes: [VaultNote]?, pinned: Bool = false) -> some View {
        if let notes, !notes.isEmpty {
            Text(name).font(.caption.bold()).foregroundStyle(.secondary)
            ForEach(notes) { note in
                NoteRow(note: note, openNote: { request.value = VaultRequest(path: note.relPath) }) {
                    if pinned { Button("Unpin") { unpin(note) } }
                }
            }
        }
    }

    private func load() async {
        guard !store.isLocalMode || store.isVaultConfigured else { return }
        do {
            matches.value = try await store.matchVault(itemKey: target.itemKey, title: isEvent ? title : "", date: isEvent ? day : "")
            failure.value = nil
        } catch {
            failure.value = error.localizedDescription
        }
    }

    private func unpin(_ note: VaultNote) {
        Task {
            do {
                try await store.pinVaultNote(itemKey: target.itemKey, relPath: note.relPath, pinned: false)
                await load()
            } catch {
                failure.value = error.localizedDescription
            }
        }
    }

    private func createPrepNote() {
        busy.value = true
        Task {
            do {
                let note = try await store.createVaultPrepNote(title: title, date: day, account: account, itemKey: target.itemKey)
                request.value = VaultRequest(path: note.relPath)
                await load()
            } catch {
                failure.value = error.localizedDescription
            }
            busy.value = false
        }
    }
}
