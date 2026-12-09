import Messages
import SwiftUI

final class MessagesViewController: MSMessagesAppViewController {
    private let model = MessagesModel()
    /// The session of the bubble that was opened, so that answering updates it.
    private var openedSession: MSSession?

    override func viewDidLoad() {
        super.viewDidLoad()
        model.didAnswer = { [weak self] expense, status in self?.updateBubble(for: expense, status: status) }
        model.didSettle = { [weak self] id in
            self?.activeConversation?.insert(RepaymentBubble.message(repaymentId: id)) { _ in }
            self?.dismiss()
        }
        let host = UIHostingController(rootView: MessagesRootView(model: model, send: { [weak self] in self?.send($0) }))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.view.backgroundColor = .clear
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    override func willBecomeActive(with conversation: MSConversation) {
        super.willBecomeActive(with: conversation)
        open(conversation.selectedMessage)
    }

    override func didSelect(_ message: MSMessage, conversation: MSConversation) {
        super.didSelect(message, conversation: conversation)
        open(message)
    }

    /// A tapped bubble opens its expense or repayment; anything else opens the list to send from.
    private func open(_ message: MSMessage?) {
        if let id = RepaymentMessageLink.repaymentId(from: message?.url) {
            openedSession = nil
            requestPresentationStyle(.expanded)
            model.showRepayment(id: id)
        } else if let id = ExpenseMessageLink.expenseId(from: message?.url) {
            openedSession = message?.session
            requestPresentationStyle(.expanded)
            model.showExpense(id: id)
        } else {
            openedSession = nil
            model.showExpenses()
        }
    }

    private func send(_ expense: SharedExpenseSummary) {
        activeConversation?.insert(ExpenseBubble.message(for: expense, status: .requested)) { _ in }
        dismiss()
    }

    private func updateBubble(for expense: SharedExpenseSummary, status: ExpenseBubbleStatus) {
        activeConversation?.insert(ExpenseBubble.message(for: expense, status: status, session: openedSession)) { _ in }
    }
}
