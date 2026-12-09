import Messages

/// The bubble an expense travels in.
enum ExpenseBubble {
    /// Passing the session of a bubble that is already in the conversation updates it in place.
    static func message(for expense: SharedExpenseSummary, status: ExpenseBubbleStatus, session: MSSession? = nil) -> MSMessage {
        let title = expense.displayTitle ?? String(localized: "Expense")
        let message = MSMessage(session: session ?? MSSession())
        message.url = ExpenseMessageLink.url(expenseId: expense.id)
        message.summaryText = String(localized: "Shared expense: \(title)")

        // The title is the only detail the bubble shows: amounts stay in the card, behind the sign-in.
        let layout = MSMessageTemplateLayout()
        layout.caption = title
        layout.subcaption = switch status {
        case .requested: String(localized: "Tap to accept or reject")
        case .accepted: String(localized: "Accepted")
        case .rejected: String(localized: "Rejected")
        }
        message.layout = layout
        return message
    }
}
