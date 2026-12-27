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
        public init(title: String, start: Date, end: Date, join: URL?) {
            self.title = title
            self.start = start
            self.end = end
            self.join = join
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
