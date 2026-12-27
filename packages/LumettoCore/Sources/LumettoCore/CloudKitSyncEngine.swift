// Private CloudKit sync engine (CKSyncEngine) for container iCloud.app.lumetto.client.
// Syncs calendars, calendarColors, hiddenEvents, taskLists, icons, appearance, layout,
// newItems (including contextMode), and timeblockLinks across macOS & iOS with zero server cost.
import CloudKit
import Foundation

public struct CloudPreferenceRecord: Codable, Equatable, Sendable {
    public var group: String
    public var key: String
    public var value: PrefValue?
    public var updatedAt: String
    public var device: String

    public init(group: String, key: String, value: PrefValue?, updatedAt: String, device: String) {
        self.group = group
        self.key = key
        self.value = value
        self.updatedAt = updatedAt
        self.device = device
    }

    public var recordName: String { "\(group)|\(key)" }
}

public enum CloudKitSyncStatus: Equatable, Sendable {
    case idle
    case unavailable(String)
    case syncing
    case synced(Date)
    case error(String)
}

@MainActor
public final class CloudKitSyncManager: NSObject, ObservableObject {
    public static let shared = CloudKitSyncManager()

    nonisolated public static let containerIdentifier = "iCloud.app.lumetto.client"
    nonisolated public static let zoneID = CKRecordZone.ID(zoneName: "LumettoSettingsZone", ownerName: CKCurrentUserDefaultName)
    nonisolated public static let preferenceRecordType = "LumettoPreference"
    nonisolated public static let timeblockRecordType = "LumettoTimeblockLink"

    /// Sync groups managed in private CloudKit (Plan 001).
    public static let syncedGroups: Set<String> = [
        "calendars", "calendarColors", "hiddenEvents", "taskLists",
        "icons", "appearance", "layout", "newItems", "timeblockLinks"
    ]
    /// Keys under `newItems` synced via CloudKit (includes contextMode in addition to SettingsMerge.newItemKeys).
    public static let cloudNewItemKeys: [String] = SettingsMerge.newItemKeys + ["contextMode"]

    @Published public private(set) var status: CloudKitSyncStatus = .idle

    /// Callbacks wired by SettingsSync / LocalTimeblockStore to apply remote records.
    public var onRemotePreference: (@MainActor (CloudPreferenceRecord) -> Void)?
    public var onRemotePreferenceDeleted: (@MainActor (String, String) -> Void)?
    public var onRemoteTimeblock: (@MainActor (Timeblock) -> Void)?
    public var onRemoteTimeblockDeleted: (@MainActor (String) -> Void)?

    private var syncEngine: CKSyncEngine?
    private var pendingPreferences: [String: CloudPreferenceRecord] = [:]
    private var pendingTimeblocks: [String: Timeblock] = [:]
    private let stateKey = "lumetto.cloudkit.syncEngineState"
    private let defaults = UserDefaults.standard
    private var started = false

    private override init() {
        super.init()
    }

    /// Starts CKSyncEngine safely. If the build lacks iCloud entitlements (e.g. ad-hoc CLI builds
    /// or unsigned simulator runs) or the user is signed out of iCloud, stays gracefully `.unavailable`.
    public func startIfAvailable() async {
        guard !started else { return }
        guard Self.hasCloudKitEntitlement() else {
            status = .unavailable("iCloud sync requires a signed build with iCloud enabled.")
            return
        }
        let container = CKContainer(identifier: Self.containerIdentifier)
        do {
            let account = try await container.accountStatus()
            guard account == .available else {
                status = .unavailable("Sign in to iCloud to sync preferences across devices.")
                return
            }
            let savedState: CKSyncEngine.State.Serialization? = defaults.data(forKey: stateKey).flatMap {
                try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0)
            }
            let config = CKSyncEngine.Configuration(
                database: container.privateCloudDatabase,
                stateSerialization: savedState,
                delegate: self
            )
            let engine = CKSyncEngine(config)
            self.syncEngine = engine
            self.started = true
            // Ensure custom zone exists on first launch.
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
            status = .syncing
            try? await engine.fetchChanges()
            status = .synced(.now)
        } catch {
            status = .unavailable(error.localizedDescription)
        }
    }

    public func enqueuePreference(_ record: CloudPreferenceRecord) {
        guard Self.syncedGroups.contains(record.group) else { return }
        pendingPreferences[record.recordName] = record
        guard let engine = syncEngine else { return }
        let recordID = CKRecord.ID(recordName: record.recordName, zoneID: Self.zoneID)
        engine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
    }

    public func enqueuePreferenceDelete(group: String, key: String) {
        let name = "\(group)|\(key)"
        pendingPreferences.removeValue(forKey: name)
        guard let engine = syncEngine else { return }
        let recordID = CKRecord.ID(recordName: name, zoneID: Self.zoneID)
        engine.state.add(pendingRecordZoneChanges: [.deleteRecord(recordID)])
    }

    public func enqueueTimeblock(_ block: Timeblock) {
        pendingTimeblocks[block.eventKey] = block
        guard let engine = syncEngine else { return }
        let recordID = CKRecord.ID(recordName: "tb|\(block.eventKey)", zoneID: Self.zoneID)
        engine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
    }

    public func enqueueTimeblockDelete(eventKey: String) {
        pendingTimeblocks.removeValue(forKey: eventKey)
        guard let engine = syncEngine else { return }
        let recordID = CKRecord.ID(recordName: "tb|\(eventKey)", zoneID: Self.zoneID)
        engine.state.add(pendingRecordZoneChanges: [.deleteRecord(recordID)])
    }

    public func syncNow() async {
        if !started { await startIfAvailable() }
        guard let engine = syncEngine else { return }
        status = .syncing
        do {
            try await engine.sendChanges()
            try await engine.fetchChanges()
            status = .synced(.now)
        } catch {
            status = .error(error.localizedDescription)
        }
    }

    private func persistState(_ serialization: CKSyncEngine.State.Serialization) {
        if let data = try? JSONEncoder().encode(serialization) {
            defaults.set(data, forKey: stateKey)
        }
    }

    /// Checks whether the running process carries iCloud container entitlements so unsigned
    /// command-line builds, Personal Team dev builds, or XCTest harnesses never hit a CloudKit trap.
    private static func hasCloudKitEntitlement() -> Bool {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let value = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-container-identifiers" as CFString, nil)
        guard let containers = value as? [String] else { return false }
        return containers.contains(containerIdentifier)
        #elseif targetEnvironment(simulator)
        return false
        #else
        guard Bundle.main.bundleIdentifier?.hasPrefix("app.lumetto.") == true else { return false }
        // Development, Ad-Hoc, and TestFlight builds embed a provisioning profile with exact entitlements.
        if let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
           let data = try? Data(contentsOf: url),
           let text = String(data: data, encoding: .isoLatin1),
           let start = text.range(of: "<plist"),
           let end = text.range(of: "</plist>"),
           let plistData = String(text[start.lowerBound..<end.upperBound]).data(using: .utf8),
           let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
           let entitlements = plist["Entitlements"] as? [String: Any] {
            let containers = entitlements["com.apple.developer.icloud-container-identifiers"] as? [String] ?? []
            let services = entitlements["com.apple.developer.icloud-services"] as? [String] ?? []
            return containers.contains(containerIdentifier) && services.contains("CloudKit")
        }
        // App Store builds strip embedded.mobileprovision and carry production CloudKit entitlements.
        return true
        #endif
    }
}

extension CloudKitSyncManager: CKSyncEngineDelegate {
    nonisolated public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) {
        switch event {
        case .stateUpdate(let update):
            Task { @MainActor in
                self.persistState(update.stateSerialization)
            }
        case .accountChange(let change):
            Task { @MainActor in
                switch change.changeType {
                case .signIn:
                    self.status = .syncing
                case .signOut, .switchAccounts:
                    self.status = .unavailable("iCloud account changed or signed out.")
                @unknown default:
                    break
                }
            }
        case .fetchedRecordZoneChanges(let changes):
            for modification in changes.modifications {
                let record = modification.record
                if record.recordType == Self.preferenceRecordType,
                   let group = record["group"] as? String,
                   let key = record["key"] as? String,
                   let updatedAt = record["updatedAt"] as? String {
                    let value: PrefValue? = (record["valueJSON"] as? String).flatMap {
                        try? JSONDecoder().decode(PrefValue.self, from: Data($0.utf8))
                    }
                    let device = record["device"] as? String ?? "cloud"
                    let item = CloudPreferenceRecord(group: group, key: key, value: value, updatedAt: updatedAt, device: device)
                    Task { @MainActor in self.onRemotePreference?(item) }
                } else if record.recordType == Self.timeblockRecordType,
                          let json = record["payloadJSON"] as? String,
                          let block = try? JSONDecoder().decode(Timeblock.self, from: Data(json.utf8)) {
                    Task { @MainActor in self.onRemoteTimeblock?(block) }
                }
            }
            for deletion in changes.deletions {
                let name = deletion.recordID.recordName
                if name.hasPrefix("tb|") {
                    let eventKey = String(name.dropFirst(3))
                    Task { @MainActor in self.onRemoteTimeblockDeleted?(eventKey) }
                } else {
                    let parts = name.split(separator: "|", maxSplits: 1).map(String.init)
                    if parts.count == 2 {
                        Task { @MainActor in self.onRemotePreferenceDeleted?(parts[0], parts[1]) }
                    }
                }
            }
        case .sentRecordZoneChanges(let sent):
            let savedNames = sent.savedRecords.map { $0.recordID.recordName }
            Task { @MainActor in
                for name in savedNames {
                    self.pendingPreferences.removeValue(forKey: name)
                    if name.hasPrefix("tb|") {
                        self.pendingTimeblocks.removeValue(forKey: String(name.dropFirst(3)))
                    }
                }
                self.status = .synced(.now)
            }
        default:
            break
        }
    }

    nonisolated public func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let pending = syncEngine.state.pendingRecordZoneChanges
        guard !pending.isEmpty else { return nil }
        let (prefs, blocks) = await MainActor.run { (self.pendingPreferences, self.pendingTimeblocks) }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { recordID in
            let name = recordID.recordName
            if name.hasPrefix("tb|") {
                let eventKey = String(name.dropFirst(3))
                guard let block = blocks[eventKey],
                      let data = try? JSONEncoder().encode(block),
                      let json = String(data: data, encoding: .utf8) else { return nil }
                let rec = CKRecord(recordType: Self.timeblockRecordType, recordID: recordID)
                rec["payloadJSON"] = json
                return rec
            } else {
                guard let pref = prefs[name] else { return nil }
                let rec = CKRecord(recordType: Self.preferenceRecordType, recordID: recordID)
                rec["group"] = pref.group
                rec["key"] = pref.key
                rec["updatedAt"] = pref.updatedAt
                rec["device"] = pref.device
                if let val = pref.value, let data = try? JSONEncoder().encode(val),
                   let json = String(data: data, encoding: .utf8) {
                    rec["valueJSON"] = json
                } else {
                    rec["valueJSON"] = nil
                }
                return rec
            }
        }
    }
}
