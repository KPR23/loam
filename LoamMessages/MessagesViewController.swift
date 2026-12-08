import Messages
import SwiftUI

final class MessagesViewController: MSMessagesAppViewController {
    private let host = UIHostingController(rootView: SignInStatusView(account: nil))

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.view.backgroundColor = .clear
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    /// Messages can keep the extension alive while someone signs in or out in the app.
    override func willBecomeActive(with conversation: MSConversation) {
        super.willBecomeActive(with: conversation)
        host.rootView = SignInStatusView(account: SignedInAccount.current)
    }
}
