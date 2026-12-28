#if os(iOS)
import ActivityKit
import Foundation

/// The Live Activity for one meeting, started by the app and drawn by the widget extension.
public struct MeetingActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable, Sendable {
        public var title: String
        public var start: Date
        public var end: Date
        public var join: URL?
        public var location: String?
        public var showTitleWhenLocked: Bool?
        public init(title: String, start: Date, end: Date, join: URL?, location: String? = nil, showTitleWhenLocked: Bool? = nil) {
            self.title = title
            self.start = start
            self.end = end
            self.join = join
            self.location = location
            self.showTitleWhenLocked = showTitleWhenLocked
        }
    }

    /// `Event.key`.
    public var eventKey: String
    public var account: String
    public init(eventKey: String, account: String) {
        self.eventKey = eventKey
        self.account = account
    }
}
#endif
