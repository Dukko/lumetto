import SwiftUI
import UIKit

/// The share sheet's entry point. Everything on screen is `ShareView`.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let context = extensionContext
        let host = UIHostingController(rootView: ShareView(
            items: context?.inputItems as? [NSExtensionItem] ?? [],
            done: { context?.completeRequest(returningItems: nil) },
            cancel: { context?.cancelRequest(withError: CocoaError(.userCancelled)) }
        ))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}
