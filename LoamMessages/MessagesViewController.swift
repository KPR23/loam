import Messages
import SwiftUI

final class MessagesViewController: MSMessagesAppViewController {
    private let model = MessagesModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        model.expand = { [weak self] in self?.requestPresentationStyle(.expanded) }
        model.insert = { [weak self] outgoing, visit in self?.insert(outgoing, visit: visit) }
        let host = UIHostingController(rootView: MessagesRootView(model: model))
        addChild(host)
        view.backgroundColor = .systemGroupedBackground
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.backgroundColor = .clear
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        host.didMove(toParent: self)
    }

    #if DEBUG
    // A phone can show a blank Messages drawer without generating a crash report.
    // Record only the build and host dimensions, never the chat or the screen contents.
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        UserDefaults.standard.set("\(build) \(view.bounds.size)", forKey: "loam.messages.lastPresentation")
    }
    #endif

    override func willBecomeActive(with conversation: MSConversation) {
        super.willBecomeActive(with: conversation)
        open(conversation.selectedMessage, in: conversation)
    }

    override func willResignActive(with conversation: MSConversation) {
        super.willResignActive(with: conversation)
        model.close()
    }

    override func didSelect(_ message: MSMessage, conversation: MSConversation) {
        super.didSelect(message, conversation: conversation)
        open(message, in: conversation)
    }

    private func open(_ message: MSMessage?, in conversation: MSConversation) {
        // Messages can deliver activation before the view is on screen.
        loadViewIfNeeded()
        let route: MessagesModel.Route
        if let reminder = PaymentReminder(url: message?.url) {
            route = .reminder(reminder)
        } else if let id = RepaymentMessageLink.repaymentId(from: message?.url) {
            route = .repayment(id)
        } else if let id = ExpenseMessageLink.expenseId(from: message?.url) {
            route = .expense(id)
        } else {
            route = .start
        }
        model.open(route, participants: conversation.remoteParticipantIdentifiers)
    }

    private func insert(_ outgoing: MessagesModel.Outgoing, visit: UUID) {
        guard let conversation = activeConversation else {
            model.insertionFailed(visit: visit)
            return
        }
        let pending = model.pendingSplit
        conversation.insert(LoamBubble.message(outgoing)) { [weak self] error in
            Task { @MainActor in
                if error == nil, case .expense(let id) = outgoing { pending?.finish(id) }
                guard let self, self.model.visit == visit else { return }
                if error == nil { self.dismiss() } else { self.model.insertionFailed(visit: visit) }
            }
        }
    }
}
