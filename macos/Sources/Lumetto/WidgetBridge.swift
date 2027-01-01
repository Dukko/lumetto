// Hands the widgets what they need: the sign-in cookie, the choices that hide things, and the last
// overview. Then asks WidgetKit to redraw. Shared with the iOS app, so no AppKit or UIKit here.
import Foundation
import WebKit
import WidgetKit

@MainActor
enum WidgetBridge {
    private static var pending: Task<Void, Never>?
    private static var lastPrefs: Shared.Prefs?
    private static let ioQueue = DispatchQueue(label: "app.lumetto.widgetbridge", qos: .utility)

    /// Redraws the widgets, once for a burst of changes.
    static func reload() {
        pending?.cancel()
        pending = Task {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    static func publish(_ prefs: Shared.Prefs) {
        guard Shared.folder != nil, lastPrefs != prefs else { return }
        lastPrefs = prefs
        ioQueue.async {
            if Shared.read(Shared.Prefs.self, .prefs) != prefs {
                Shared.write(prefs, .prefs)
            }
        }
        reload()
    }

    /// After a load from the server. `raw` is kept only when its days include the ones widgets show.
    static func publish(overview raw: Data?) async {
        guard Shared.folder != nil else { return }
        if let raw {
            ioQueue.async { Shared.write(raw, .overview) }
        }
        if !API.credentials.hasCFAccessServiceToken {
            let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
                .filter { serverURL.host()!.hasSuffix($0.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))) }
            if let cookie = HTTPCookie.requestHeaderFields(with: cookies)["Cookie"], cookie != API.credentials.cookie {
                API.update { $0.cookie = cookie }
            }
        }
        reload()
    }

    /// The cookie is no good any more. A token and another server address stay.
    static func signedOut() {
        if API.credentials.cookie != nil { API.update { $0.cookie = nil } }
        lastPrefs = nil
        ioQueue.async {
            Shared.remove(.overview)
            Shared.remove(.checked)
        }
        reload()
    }
}
