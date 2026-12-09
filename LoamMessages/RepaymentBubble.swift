import Messages

/// The bubble a repayment travels in. Like an expense bubble it shows no amount: that stays in the card.
enum RepaymentBubble {
    static func message(repaymentId: UUID) -> MSMessage {
        let message = MSMessage(session: MSSession())
        message.url = RepaymentMessageLink.url(repaymentId: repaymentId)
        message.summaryText = String(localized: "Settled up")

        let layout = MSMessageTemplateLayout()
        layout.caption = String(localized: "Settled up")
        layout.subcaption = String(localized: "Tap to see the details")
        message.layout = layout
        return message
    }
}
