// The capture control opens the app, so its intent is built into the app as well as the widgets.
#if os(iOS)
import AppIntents
import Foundation

/// What a control asked the app to do, picked up when it comes to the front.
@MainActor
enum AppInbox {
    enum Action { case capture }
    static var pending: Action?
    static let arrived = Notification.Name("lumetto.inbox")
    static func put(_ action: Action) {
        pending = action
        NotificationCenter.default.post(name: arrived, object: nil)
    }
}

struct OpenCaptureIntent: AppIntent {
    static let title: LocalizedStringResource = "Quick capture"
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult {
        AppInbox.put(.capture)
        return .result()
    }
}

#endif
