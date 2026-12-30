// What is synced between devices, and the rules for merging it. The Store side is in Preferences.swift.
import Foundation

public enum SyncGroup: String, CaseIterable, Identifiable, Sendable {
    case calendars, calendarColors, taskLists, appearance, layout, newItems, icons, hiddenEvents
    /// Not a server group: it turns the Vault usage sync on and off.
    case vault
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .calendars: "Calendars"
        case .calendarColors: "Calendar colors"
        case .taskLists: "Task lists"
        case .appearance: "Theme"
        case .layout: "Calendar layout"
        case .newItems: "New item defaults"
        case .icons: "Icons"
        case .hiddenEvents: "Hidden events"
        case .vault: "Vault suggestions"
        }
    }
    /// A Mac and a phone usually want their own look and layout.
    public var startsOn: Bool { self != .appearance && self != .layout }
    /// The switch itself stays on this device.
    public var isOn: Bool { UserDefaults.standard.object(forKey: "sync." + rawValue) as? Bool ?? startsOn }
}

/// A setting's value as the server holds it.
public enum PrefValue: Codable, Equatable, Sendable {
    case bool(Bool), number(Double), string(String)

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let flag = try? value.decode(Bool.self) { self = .bool(flag) }
        else if let number = try? value.decode(Double.self) { self = .number(number) }
        else { self = .string(try value.decode(String.self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .bool(let flag): try value.encode(flag)
        case .number(let number): try value.encode(number)
        case .string(let text): try value.encode(text)
        }
    }
    public var json: Any {
        switch self {
        case .bool(let flag): flag
        case .number(let number): number == number.rounded() ? Int(exactly: number) ?? number as Any : number
        case .string(let text): text
        }
    }
    public var flag: Bool? { if case .bool(let flag) = self { flag } else { nil } }
    public var int: Int? { if case .number(let number) = self { Int(exactly: number) } else { nil } }
    public var text: String? { if case .string(let text) = self { text } else { nil } }
}

/// The decisions `SettingsSync` makes, kept apart from the Store so they can be tested.
public enum SettingsMerge {
    /// The "newItems" keys these apps own. The server holds others too, such as the web's
    /// "contextMode": those are left alone, never read from here, written or deleted.
    public static let newItemKeys = [
        "defaultAccount",
        "defaultMinutes",
        "defaultReminderList",
        "defaultWorkCalendar",
        "defaultPersonalCalendar",
        "defaultTrelloList",
        "autoFocusTime",
    ]
    /// Prefix for synced per-task auto-planning exclusions stored in the `newItems` group (`unplannable:<normalizedTitle>`).
    public static let unplannablePrefix = "unplannable:"

    /// Last writer wins: a change made here and not yet sent beats an older one from the server.
    public static func keepsLocal(dirty: Bool, mine: String?, theirs: String) -> Bool {
        guard dirty, let at = DateParser.parse(mine), let other = DateParser.parse(theirs) else { return false }
        return at > other
    }

    /// Whether a visibility choice is done with. One naming a reminder list or iCloud calendar that
    /// hasn't loaded yet waits, or it would be overwritten by this device's "off".
    public static func visibilitySettled(key: String, matched: Bool) -> Bool {
        matched || !key.hasPrefix("reminders/") && !key.hasPrefix("icloud/")
    }

    /// A server that doesn't know iCloud calendars yet turns them down: those wait to be sent again.
    public static func isEarly(rejectedKey: String) -> Bool { rejectedKey.hasPrefix("icloud/") }
}
