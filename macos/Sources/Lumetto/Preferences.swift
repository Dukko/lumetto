// Keeps settings the same on the Mac, iPhone and web through the Lumetto server, one switch per
// group. Shared with the iOS app, so no AppKit or UIKit here.
import SwiftUI

@MainActor
final class SettingsSync: ObservableObject {
    static let shared = SettingsSync()

    private struct Entry: Codable {
        /// What to send, or what the server has that this device can't take yet.
        var value: PrefValue?
        /// What this device showed when last in step. Differing from it means a change made here.
        var seen: PrefValue?
        var at: String?
        var dirty = false
        var waiting = false
    }
    private struct Item: Decodable {
        var group: String, key: String
        var value: PrefValue?
        var updatedAt: String
    }
    private struct Rejected: Decodable {
        var group: String, key: String
    }
    private struct Reply: Decodable {
        var items: [Item]
        var version: Int
        var rejected: [Rejected]?
    }

    private weak var store: Store?
    private var observer: NSObjectProtocol?
    private var pending: Task<Void, Never>?
    private var syncing = false
    private var again = false
    private let defaults = UserDefaults.standard

    private var cachedEntries: [String: Entry]?
    private var entriesDirty = false

    private var entries: [String: Entry] {
        get {
            if let cachedEntries { return cachedEntries }
            let loaded = defaults.data(forKey: "prefEntries").flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
            cachedEntries = loaded
            return loaded
        }
        set {
            cachedEntries = newValue
            defaults.set(try? JSONEncoder().encode(newValue), forKey: "prefEntries")
            entriesDirty = false
        }
    }

    private func flushEntries() {
        guard entriesDirty, let cachedEntries else { return }
        defaults.set(try? JSONEncoder().encode(cachedEntries), forKey: "prefEntries")
        entriesDirty = false
    }
    /// Groups whose server values have been taken in since they were switched on.
    private var joined: Set<String> {
        get { Set(defaults.stringArray(forKey: "prefJoined") ?? []) }
        set { defaults.set(newValue.sorted(), forKey: "prefJoined") }
    }

    func attach(_ store: Store) {
        self.store = store
        wireCloudKit(store)
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
                                                          object: nil, queue: .main) { _ in
            Task { @MainActor in SettingsSync.shared.changedHere() }
        }
    }

    private func wireCloudKit(_ store: Store) {
        let cloud = CloudKitSyncManager.shared
        cloud.onRemotePreference = { [weak self, weak store] record in
            guard let self, let store else { return }
            let item = Item(group: record.group, key: record.key, value: record.value, updatedAt: record.updatedAt)
            self.take(item, store)
        }
        cloud.onRemotePreferenceDeleted = { [weak self, weak store] group, key in
            guard let self, let store else { return }
            let item = Item(group: group, key: key, value: nil, updatedAt: Self.stamp())
            self.take(item, store)
        }
        cloud.onRemoteTimeblock = { [weak store] block in
            LocalTimeblockStore.shared.save(block, syncToCloud: false)
            if let store, store.isLocalMode {
                store.data.timeblocks = LocalTimeblockStore.shared.all()
            }
        }
        cloud.onRemoteTimeblockDeleted = { [weak store] eventKey in
            LocalTimeblockStore.shared.delete(eventKey: eventKey, syncToCloud: false)
            if let store, store.isLocalMode {
                store.data.timeblocks = LocalTimeblockStore.shared.all()
            }
        }
    }

    func setOn(_ group: SyncGroup, _ on: Bool) {
        objectWillChange.send()
        defaults.set(on, forKey: "sync." + group.rawValue)
        if group == .vault {
            if on { Task { await VaultUsage.sync() } }
            return
        }
        // Off keeps the values here. On again starts over, with the server's values first.
        if !on {
            joined.remove(group.rawValue)
            entries = entries.filter { !$0.key.hasPrefix(group.rawValue + "|") }
        } else {
            Task { await sync() }
        }
    }

    /// Task lists join after the first load, and a value for a list not here yet waits for it.
    func dataLoaded() {
        guard store?.isDemoMode != true else { return }
        // Also picks up choices for reminder lists that have only now loaded.
        let unsent = scan()
        let unjoined = SyncGroup.allCases.contains { $0 != .vault && $0.isOn && !joined.contains($0.rawValue) }
        if unsent || unjoined { Task { await sync() } }
    }

    private func changedHere() {
        guard store?.isDemoMode != true else { return }
        pending?.cancel()
        pending = Task {
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard scan() else { return }
            Task { await sync() }
        }
    }

    /// Notes what was changed on this device, with the time. True if something is waiting to go.
    @discardableResult
    private func scan() -> Bool {
        guard let store else { return false }
        let before = entries
        var all = before
        var changed = false
        for group in SyncGroup.allCases where group != .vault && group.isOn && joined.contains(group.rawValue) {
            let prefix = group.rawValue + "|"
            let keys = Set(explicit(group, store)).union(all.keys.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
            for key in keys {
                let id = prefix + key
                if let entry = all[id], entry.waiting {
                    if apply(group, key, entry.value, store) {
                        all[id] = Entry(value: entry.value, seen: local(group, key, store))
                        changed = true
                    }
                    continue
                }
                guard let now = local(group, key, store), all[id]?.seen != now else { continue }
                all[id] = Entry(value: now, seen: now, at: Self.stamp(), dirty: true)
                changed = true
            }
        }
        // Writing sends another change notice, so only write what is different.
        if changed { entries = all }
        return all.values.contains { $0.dirty }
    }

    /// Takes in the other devices' changes, then sends this one's. What fails is tried again later.
    /// In Local-First mode, syncs via private CloudKit (CKSyncEngine); in Self-Hosted mode, via the server.
    func sync() async {
        guard store?.isDemoMode != true else { return }
        guard !syncing else { again = true; return }
        syncing = true
        defer { syncing = false }
        if store?.isLocalMode == true {
            await syncViaCloudKit()
            return
        }
        repeat {
            again = false
            do {
                scan()
                try await fetch()
                try await send()
            } catch { return }
        } while again
    }

    private func syncViaCloudKit() async {
        guard let store else { return }
        // Ensure all enabled groups are marked joined for local change tracking
        for group in SyncGroup.allCases where group != .vault && group.isOn {
            if !joined.contains(group.rawValue) { joined.insert(group.rawValue) }
        }
        scan()
        var all = entries
        let dirty = all.filter { $0.value.dirty }
        for (id, entry) in dirty {
            let parts = id.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2, let at = entry.at else { continue }
            let reset = parts[0] == SyncGroup.calendarColors.rawValue && entry.value == .string("")
                || parts[0] == SyncGroup.icons.rawValue && entry.value == .string(Self.automatic)
                || parts[0] == SyncGroup.hiddenEvents.rawValue && entry.value == .string("")
                || (parts[0] == SyncGroup.newItems.rawValue && parts[1].hasPrefix(SettingsMerge.unplannablePrefix) && entry.value == .string(""))
            if reset {
                CloudKitSyncManager.shared.enqueuePreferenceDelete(group: parts[0], key: parts[1])
            } else {
                CloudKitSyncManager.shared.enqueuePreference(CloudPreferenceRecord(
                    group: parts[0], key: parts[1], value: entry.value, updatedAt: at, device: API.device
                ))
            }
            all[id]?.dirty = false
        }
        // Also sync contextMode under newItems in CloudKit (Plan 001)
        if SyncGroup.newItems.isOn, let ctx = defaults.string(forKey: "contextMode") {
            let id = "newItems|contextMode"
            if all[id]?.seen != .string(ctx) {
                let now = Self.stamp()
                all[id] = Entry(value: .string(ctx), seen: .string(ctx), at: now, dirty: false)
                CloudKitSyncManager.shared.enqueuePreference(CloudPreferenceRecord(
                    group: "newItems", key: "contextMode", value: .string(ctx), updatedAt: now, device: API.device
                ))
            }
        }
        if !dirty.isEmpty { entries = all }
        _ = store
        await CloudKitSyncManager.shared.syncNow()
    }

    private func get(_ groups: [SyncGroup], since: Int?) async throws -> Reply {
        var query = ["groups": groups.map(\.rawValue).joined(separator: ",")]
        if let since { query["since"] = String(since) }
        let raw = try await API.send("GET", "/preferences", query: query)
        return try JSONDecoder().decode(Reply.self, from: raw)
    }

    private func fetch() async throws {
        guard let store else { return }
        let on = SyncGroup.allCases.filter { $0 != .vault && $0.isOn }
        let known = on.filter { joined.contains($0.rawValue) }
        // Task lists wait for the first load. A device with no reminder lists still syncs Trello's.
        let loaded = store.data.trello != nil || !store.lists.isEmpty
        let new = on.filter { !joined.contains($0.rawValue) && ($0 != .taskLists || loaded) }
        var version: Int?
        if !known.isEmpty {
            let since = defaults.integer(forKey: "prefVersion")
            let reply = try await get(known, since: since)
            // The server's store was replaced, so join again.
            if reply.version < since {
                joined = []
                again = true
                return
            }
            for item in reply.items { take(item, store, flush: false) }
            flushEntries()
            version = reply.version
        }
        if !new.isEmpty {
            let reply = try await get(new, since: nil)
            for item in reply.items { take(item, store, flush: false) }
            // This device's own choices go up only where the server has none.
            var all = entries
            for group in new where group.isOn {
                for key in explicit(group, store) where all[group.rawValue + "|" + key] == nil {
                    guard let value = local(group, key, store) else { continue }
                    all[group.rawValue + "|" + key] = Entry(value: value, seen: value, at: Self.stamp(), dirty: true)
                }
                joined.insert(group.rawValue)
            }
            entries = all
            version = version ?? reply.version
        }
        if let version { defaults.set(version, forKey: "prefVersion") }
    }

    /// A value from the server or CloudKit. A newer change made here wins over it.
    private func take(_ item: Item, _ store: Store, flush: Bool = true) {
        // Alert dismissals share a group with these settings, and are Alerts' business.
        guard let group = SyncGroup(rawValue: item.group), group.isOn,
              !item.key.hasPrefix(Alerts.slotPrefix) else { return }
        let id = item.group + "|" + item.key
        var all = entries
        if let mine = all[id], SettingsMerge.keepsLocal(dirty: mine.dirty, mine: mine.at, theirs: item.updatedAt) { return }
        if apply(group, item.key, item.value, store) {
            all[id] = Entry(value: item.value, seen: local(group, item.key, store))
        } else {
            all[id] = Entry(value: item.value, waiting: true)
        }
        cachedEntries = all
        entriesDirty = true
        if flush { flushEntries() }
    }

    private func send() async throws {
        guard let store else { return }
        let batch = Array(entries.filter { $0.value.dirty }.prefix(500))
        guard !batch.isEmpty else { return }
        let items: [[String: Any]] = batch.compactMap { id, entry in
            let parts = id.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2, let value = entry.value, let at = entry.at else { return nil }
            // A color put back to Google's own, or an icon put back to automatic, is a reset. For
            // icons "" is a choice of its own: no icon.
            let reset = parts[0] == SyncGroup.calendarColors.rawValue && value == .string("")
                || parts[0] == SyncGroup.icons.rawValue && value == .string(Self.automatic)
                || parts[0] == SyncGroup.hiddenEvents.rawValue && value == .string("")
                || (parts[0] == SyncGroup.newItems.rawValue && parts[1].hasPrefix(SettingsMerge.unplannablePrefix) && value == .string(""))
            return ["group": parts[0], "key": parts[1], "value": reset ? NSNull() : value.json, "updatedAt": at]
        }
        let raw = try await API.send("PATCH", "/preferences", body: ["device": API.device, "items": items])
        let reply = try JSONDecoder().decode(Reply.self, from: raw)
        // Sent or rejected, it's done, unless it changed again while on the way.
        var all = entries
        var unchanged = Set<String>()
        // A server that doesn't know iCloud calendars yet turns them down: those wait.
        let early = Set((reply.rejected ?? []).filter { SettingsMerge.isEarly(rejectedKey: $0.key) }.map { $0.group + "|" + $0.key })
        for (id, entry) in batch where all[id]?.at == entry.at && !early.contains(id) {
            all[id]?.dirty = false
            unchanged.insert(id)
        }
        entries = all
        for item in reply.items where unchanged.contains(item.group + "|" + item.key) { take(item, store, flush: false) }
        flushEntries()
        if entries.contains(where: { $0.value.dirty && !early.contains($0.key) }) { again = true }
    }

    static func stamp() -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSxxx"
        return format.string(from: .now)
    }

    // MARK: Where each setting lives on this device

    /// Stands for an icon choice that was taken back. Not a symbol name.
    private static let automatic = "auto!"

    private var daysKey: String {
        #if os(macOS)
        "dayCount"
        #else
        "weekSpan"
        #endif
    }

    /// None until they're final, so nothing is compared against lists about to be replaced.
    private func reminderLists(_ store: Store) -> [ReminderList] { store.reminderListsReady ? store.lists : [] }

    /// Keys this device has a choice of its own for.
    private func explicit(_ group: SyncGroup, _ store: Store) -> [String] {
        switch group {
        case .calendars:
            return store.hiddenLists.filter { $0.hasPrefix("cal:") }.compactMap {
                syncKey($0.dropFirst(4).split(separator: ":", maxSplits: 1).joined(separator: "/"), store)
            }
        case .calendarColors: return store.calendarColors.keys.compactMap { syncKey($0, store) }
        case .taskLists:
            return store.hiddenLists.compactMap { key in
                if key.hasPrefix("list:") { return "trello/" + key.dropFirst(5) }
                return reminderLists(store).first { Store.reminderKey($0.id) == key }.map { "reminders/" + $0.title }
            }
        case .appearance: return ["theme"]
        case .layout: return ["firstHour", "lastHour", "openHour", "hourHeight", "dayCount", "showDone"]
        case .newItems:
            return SettingsMerge.newItemKeys + store.unplannableTasks.keys.map { SettingsMerge.unplannablePrefix + $0 }
        case .icons: return Array(Glyphs.shared.choices.keys)
        case .hiddenEvents: return Array(store.hiddenEvents.keys)
        case .vault: return []
        }
    }

    // iCloud calendar ids differ between devices, so those are matched by name.

    /// The server's key for a local "account/calendarId".
    private func syncKey(_ local: String, _ store: Store) -> String? {
        guard local.hasPrefix("icloud/") else { return local }
        return store.iCloudCalendars.first { "icloud/" + $0.id == local }.map { "icloud/" + $0.name }
    }
    private func calendarIDs(_ account: String, _ key: String, _ store: Store) -> [String] {
        account == ICloudCalendars.account ? store.iCloudCalendars.filter { $0.name == key }.map(\.id) : [key]
    }
    /// The local color keys a server key stands for.
    private func colorKeys(_ key: String, _ store: Store) -> [String] {
        let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return [] }
        return calendarIDs(parts[0], parts[1], store).map { parts[0] + "/" + $0 }
    }

    /// The keys of `hiddenLists` that a server key stands for.
    private func switches(_ group: SyncGroup, _ key: String, _ store: Store) -> [String] {
        let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return [] }
        if group == .calendars {
            return calendarIDs(parts[0], parts[1], store).map { Store.calendarKey(parts[0], $0) }
        }
        if parts[0] == "trello" { return [Store.trelloKey(parts[1])] }
        return reminderLists(store).filter { $0.title == parts[1] }.map { Store.reminderKey($0.id) }
    }

    private func local(_ group: SyncGroup, _ key: String, _ store: Store) -> PrefValue? {
        switch group {
        case .calendars, .taskLists:
            let keys = switches(group, key, store)
            return keys.isEmpty ? nil : .bool(keys.contains { store.isShown($0) })
        case .calendarColors:
            let keys = colorKeys(key, store)
            return keys.isEmpty ? nil : .string(keys.compactMap { store.calendarColors[$0] }.first ?? "")
        case .appearance:
            return key == "theme" ? defaults.string(forKey: key).map(PrefValue.string) : nil
        case .layout:
            if key == "showDone" { return (defaults.object(forKey: key) as? Bool).map(PrefValue.bool) }
            let stored = defaults.object(forKey: key == "dayCount" ? daysKey : key) as? Int
            return stored.map { .number(Double($0)) }
        case .newItems:
            if key.hasPrefix(SettingsMerge.unplannablePrefix) {
                let norm = String(key.dropFirst(SettingsMerge.unplannablePrefix.count))
                return .string(store.unplannableTasks[norm] ?? "")
            }
            guard SettingsMerge.newItemKeys.contains(key) else { return nil }
            if key == "defaultMinutes" { return (defaults.object(forKey: key) as? Int).map { .number(Double($0)) } }
            if key == "autoFocusTime" { return (defaults.object(forKey: key) as? Bool).map(PrefValue.bool) }
            guard let text = defaults.string(forKey: key) else { return nil }
            if key == "defaultWorkCalendar" || key == "defaultPersonalCalendar" {
                if text.hasPrefix("icloud::") {
                    let calId = String(text.dropFirst("icloud::".count))
                    return store.iCloudCalendars.first { $0.id == calId }.map { .string("icloud::" + $0.name) }
                }
                return .string(text)
            }
            if key != "defaultReminderList" || text.isEmpty { return .string(text) }
            // By name: the same Apple list has a different id on each device.
            return reminderLists(store).first { $0.id == text }.map { .string($0.title) }
        case .icons:
            return Glyphs.shared.choices[key].map { .string($0.symbol ?? Self.automatic) }
        case .hiddenEvents:
            // "" is "not hidden", so that unhiding here is seen as a change.
            return .string(store.hiddenEvents[key] ?? "")
        case .vault:
            return nil
        }
    }

    /// Puts a server value in place, ignoring one this device can't show. False if it has to wait.
    private func apply(_ group: SyncGroup, _ key: String, _ value: PrefValue?, _ store: Store) -> Bool {
        switch group {
        case .calendars, .taskLists:
            let keys = switches(group, key, store)
            for k in keys {
                let shown = value?.flag ?? !Store.startsHidden(k)
                if store.isShown(k) != shown { store.setShown(k, shown) }
            }
            return SettingsMerge.visibilitySettled(key: key, matched: !keys.isEmpty)
        case .calendarColors:
            let keys = colorKeys(key, store)
            if let value {
                guard let hex = value.text, Color(hexString: hex) != nil else { return true }
                for k in keys where store.calendarColors[k] != hex.lowercased() { store.calendarColors[k] = hex.lowercased() }
            } else {
                for k in keys where store.calendarColors[k] != nil { store.calendarColors[k] = nil }
            }
            return !keys.isEmpty
        case .appearance:
            guard key == "theme" else { return true }
            guard let value else { defaults.removeObject(forKey: key); return true }
            if let name = value.text, ["Brass", "Midnight", "Paper", "Match System"].contains(name) {
                defaults.set(name, forKey: key)
            }
        case .layout:
            let ranges = ["firstHour": 0...23, "lastHour": 1...24, "openHour": OpenHour.currentTime...23, "hourHeight": 30...120,
                          "dayCount": 1...14]
            let stored = key == "dayCount" ? daysKey : key
            guard key == "showDone" || ranges[key] != nil else { return true }
            guard let value else { defaults.removeObject(forKey: stored); return true }
            if key == "showDone" {
                if let on = value.flag { store.showDone = on }
            } else if let number = value.int, ranges[key]?.contains(number) == true {
                #if os(macOS)
                if key == "dayCount" { store.setDayCount(number); return true }
                #else
                if key == "dayCount" && number != 3 && number != 7 { return true }
                #endif
                defaults.set(number, forKey: stored)
                keepHoursInOrder(changed: key)
            }
        case .newItems:
            if key == "contextMode" {
                if let mode = value?.text, ["all", "work", "focus", "home"].contains(mode) {
                    defaults.set(mode, forKey: "contextMode")
                }
                return true
            }
            if key.hasPrefix(SettingsMerge.unplannablePrefix) {
                let norm = String(key.dropFirst(SettingsMerge.unplannablePrefix.count))
                guard !norm.isEmpty else { return true }
                if let label = value?.text, !label.isEmpty {
                    if store.unplannableTasks[norm] != label { store.unplannableTasks[norm] = label }
                } else {
                    if store.unplannableTasks[norm] != nil { store.unplannableTasks[norm] = nil }
                }
                return true
            }
            guard SettingsMerge.newItemKeys.contains(key) else { return true }
            guard let value else { defaults.removeObject(forKey: key); return true }
            if key == "defaultMinutes" {
                if let minutes = value.int, [15, 30, 45, 60, 90, 120].contains(minutes) { defaults.set(minutes, forKey: key) }
            } else if key == "autoFocusTime" {
                if let on = value.flag { defaults.set(on, forKey: key) }
            } else if key == "defaultAccount" {
                if let account = value.text, !account.isEmpty { defaults.set(account, forKey: key) }
            } else if key == "defaultTrelloList" {
                if let listId = value.text { defaults.set(listId, forKey: key) }
            } else if key == "defaultWorkCalendar" || key == "defaultPersonalCalendar" {
                if let raw = value.text {
                    if raw.isEmpty { defaults.set("", forKey: key); return true }
                    if raw.hasPrefix("icloud::") {
                        let name = String(raw.dropFirst("icloud::".count))
                        guard let match = store.iCloudCalendars.first(where: { $0.name == name || $0.id == name }) else {
                            return false
                        }
                        defaults.set("icloud::" + match.id, forKey: key)
                        return true
                    }
                    defaults.set(raw, forKey: key)
                }
            } else if let name = value.text {
                if name.isEmpty { defaults.set("", forKey: key); return true }
                guard let list = reminderLists(store).first(where: { $0.title == name }) else { return false }
                defaults.set(list.id, forKey: key)
            }
        case .icons:
            let mine = Glyphs.shared.choices[key]?.symbol
            if value == nil {
                if mine != nil { Glyphs.shared.choose(nil, for: key) }
            } else if let symbol = value?.text, symbol != mine {
                Glyphs.shared.choose(symbol, for: key)
            }
        case .hiddenEvents:
            // The web app saves a label, and true also means hidden.
            let label: String? = if let text = value?.text, !text.isEmpty { text }
                else if value?.flag == true { String(key.split(separator: "/", maxSplits: 2).last ?? "Event") }
                else { nil }
            if store.hiddenEvents[key] != label { store.hiddenEvents[key] = label }
        case .vault:
            break
        }
        return true
    }

    /// The hour grid can't run backwards, even for the moment between two values arriving.
    private func keepHoursInOrder(changed: String) {
        guard let first = defaults.object(forKey: "firstHour") as? Int,
              let last = defaults.object(forKey: "lastHour") as? Int, first >= last else { return }
        if changed == "firstHour" { defaults.set(first + 1, forKey: "lastHour") }
        else { defaults.set(last - 1, forKey: "firstHour") }
    }
}
