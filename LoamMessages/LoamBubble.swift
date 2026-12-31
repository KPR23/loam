import Messages
import SwiftUI

/// A single, neutral bubble for everyone in a group. Answers belong to individual shares.
@MainActor
enum LoamBubble {
    static func message(_ outgoing: MessagesModel.Outgoing) -> MSMessage {
        let message = MSMessage(session: MSSession())
        let layout = MSMessageTemplateLayout()
        switch outgoing {
        case .expense(let id):
            message.url = ExpenseMessageLink.url(expenseId: id)
            layout.caption = String(localized: "Shared expense")
            layout.subcaption = String(localized: "Tap to see your share")
        case .reminder(let reminder):
            message.url = reminder.url
            layout.caption = String(localized: "Payment reminder")
            layout.subcaption = String(localized: "Tap to check your balance")
        }
        message.summaryText = layout.caption
        message.accessibilityLabel = [layout.caption, layout.subcaption].compactMap { $0 }.joined(separator: ". ")
        let renderer = ImageRenderer(content: Image(.loamMark)
            .resizable().scaledToFit()
            .frame(width: 76, height: 76)
            .frame(width: 260, height: 94)
            .background(Color(uiColor: UIColor(hex: 0xFDFAF0))))
        renderer.scale = 3
        layout.image = renderer.uiImage
        message.layout = layout
        return message
    }
}
