import Foundation

extension ActivityEvent {
    /// Names who did what to whom, for the expense's own history, which already shows its title.
    func sentence(viewerId: UUID) -> String { ActivityWording(event: self, viewerId: viewerId).sentence }

    /// Feed sentence that names the expense in bold, e.g. "Anna accepted **Dinner**".
    func headline(viewerId: UUID) -> AttributedString { ActivityWording(event: self, viewerId: viewerId).headline }
}

/// Puts an event into words. Each case spells out who did what to whom, so every language can
/// phrase "you" and another person's name its own way.
private struct ActivityWording {
    let event: ActivityEvent
    let viewerId: UUID

    private var byViewer: Bool { event.actorId == viewerId }
    private var toViewer: Bool { event.recipientId == viewerId }
    private var actor: String { event.actorDisplayName }
    private var recipientName: String? { event.recipientName.map(ServerName.localized) }
    private var recipient: String { recipientName ?? String(localized: "a participant") }
    /// The same at the start of a sentence.
    private var repayer: String { recipientName ?? String(localized: "Someone") }
    private var someone: String { recipientName ?? String(localized: "someone") }

    // MARK: History

    var sentence: String {
        switch event.kind {
        case .shared:
            return byViewer ? String(localized: "You shared an expense with \(people)") : String(localized: "\(actor) shared an expense with \(people)")
        case .accepted: return accepted
        case .rejected: return rejected
        case .proposalCreated: return proposalCreated
        case .proposalAccepted: return proposalAccepted
        case .proposalRejected: return proposalRejected
        case .edited:
            return byViewer ? String(localized: "You edited a shared expense") : String(localized: "\(actor) edited a shared expense")
        case .walletTitleCorrected, .walletMerchantCorrected, .walletCategoryCorrected, .walletMerchantReverted, .walletCategoryReverted:
            return walletChange
        case .participantRemoved:
            // Remote rows only reach the removed people; local rows also reach the actor.
            return byViewer ? String(localized: "You removed \(people) from an expense") : String(localized: "\(actor) removed you from an expense")
        case .deleted:
            return byViewer ? String(localized: "You deleted a shared expense") : String(localized: "\(actor) deleted a shared expense")
        case .autoAccepted:
            return byViewer
                ? String(localized: "Your expense was accepted automatically")
                : String(localized: "\(actor)'s expense was accepted automatically")
        case .proposalSuperseded:
            return byViewer
                ? String(localized: "Your suggested changes were replaced")
                : String(localized: "\(actor)'s suggested changes were replaced")
        case .repaymentRecorded:
            return byViewer ? String(localized: "You recorded a repayment to \(someone)") : String(localized: "\(actor) recorded a repayment to you")
        case .repaymentReceived:
            return byViewer ? String(localized: "You recorded a repayment from \(someone)") : String(localized: "\(actor) recorded a repayment from you")
        case .managedRepaymentRecorded: return String(localized: "\(actor) paid \(someone) back")
        case .managedRepaymentReceived: return String(localized: "\(someone) paid \(actor) back")
        case .repaymentReversed: return repaymentReversed
        case .refunded: return byViewer ? String(localized: "You marked this as a refund") : String(localized: "\(actor) marked this as a refund")
        case .refundUndone: return byViewer ? String(localized: "You undid the refund") : String(localized: "\(actor) undid the refund")
        case .shareCategoryChanged: return shareCategoryChanged
        }
    }

    private var accepted: String {
        switch (byViewer, toViewer) {
        case (true, true): String(localized: "You accepted your expense")
        case (true, false): String(localized: "You accepted \(recipient)'s expense")
        case (false, true): String(localized: "\(actor) accepted your expense")
        case (false, false): String(localized: "\(actor) accepted \(recipient)'s expense")
        }
    }

    private var rejected: String {
        switch (byViewer, toViewer) {
        case (true, true): String(localized: "You declined your expense")
        case (true, false): String(localized: "You declined \(recipient)'s expense")
        case (false, true): String(localized: "\(actor) declined your expense")
        case (false, false): String(localized: "\(actor) declined \(recipient)'s expense")
        }
    }

    private var proposalAccepted: String {
        switch (byViewer, toViewer) {
        case (true, true): String(localized: "You accepted your suggested changes")
        case (true, false): String(localized: "You accepted \(recipient)'s suggested changes")
        case (false, true): String(localized: "\(actor) accepted your suggested changes")
        case (false, false): String(localized: "\(actor) accepted \(recipient)'s suggested changes")
        }
    }

    private var proposalRejected: String {
        switch (byViewer, toViewer) {
        case (true, true): String(localized: "You declined your suggested changes")
        case (true, false): String(localized: "You declined \(recipient)'s suggested changes")
        case (false, true): String(localized: "\(actor) declined your suggested changes")
        case (false, false): String(localized: "\(actor) declined \(recipient)'s suggested changes")
        }
    }

    private var proposalCreated: String {
        switch (byViewer, toViewer) {
        case (true, _) where event.recipientId == nil: String(localized: "You suggested changes")
        case (false, _) where event.recipientId == nil: String(localized: "\(actor) suggested changes")
        case (true, true): String(localized: "You suggested changes to your expense")
        case (true, false): String(localized: "You suggested changes to \(recipient)'s expense")
        case (false, true): String(localized: "\(actor) suggested changes to your expense")
        case (false, false): String(localized: "\(actor) suggested changes to \(recipient)'s expense")
        }
    }

    private var repaymentReversed: String {
        byViewer ? String(localized: "You reversed a repayment to \(someone)") : String(localized: "\(actor) reversed a repayment to you")
    }

    /// What Apple Pay's automation changed after saving, or the member changed back.
    private var walletChange: String {
        let (title, previous) = (event.expenseTitle, event.previousExpenseTitle ?? event.expenseTitle)
        let (category, previousCategory) = (categoryName(event.categoryLabel), categoryName(event.previousCategoryLabel))
        let byAI = event.usedAppleIntelligence == true
        switch event.kind {
        case .walletTitleCorrected:
            return byAI
                ? String(localized: "Loam AI corrected the title from “\(previous)” to “\(title)”")
                : String(localized: "Title corrected automatically from “\(previous)” to “\(title)”")
        case .walletMerchantCorrected:
            return byAI
                ? String(localized: "Loam AI corrected the merchant from “\(previous)” to “\(title)”")
                : String(localized: "Merchant corrected automatically from “\(previous)” to “\(title)”")
        case .walletMerchantReverted: return String(localized: "You undid Loam AI’s merchant “\(previous)” and restored “\(title)”")
        case .walletCategoryReverted: return String(localized: "You undid Loam AI’s category “\(previousCategory)” and restored “\(category)”")
        default: return String(localized: "Loam AI changed the category from “\(previousCategory)” to “\(category)”")
        }
    }

    private var shareCategoryChanged: String {
        let new = categoryName(event.categoryLabel)
        guard let label = event.previousCategoryLabel else { return String(localized: "You set your share’s category to “\(new)”") }
        return String(localized: "You changed your share’s category from “\(categoryName(label))” to “\(new)”")
    }

    /// A built-in category's key shows in the reader's language; a custom category shows its own name.
    private func categoryName(_ label: String?) -> String {
        guard let label else { return event.category.displayName }
        return ExpenseCategory(rawValue: label)?.displayName ?? label
    }

    // MARK: Feed

    var headline: AttributedString {
        switch event.kind {
        case .walletTitleCorrected, .walletMerchantCorrected, .walletCategoryCorrected, .walletMerchantReverted, .walletCategoryReverted,
             .shareCategoryChanged, .managedRepaymentRecorded, .managedRepaymentReceived, .repaymentReversed:
            AttributedString(sentence)
        case .repaymentRecorded:
            AttributedString(byViewer ? String(localized: "You paid \(someone) back") : String(localized: "\(actor) paid you back"))
        case .repaymentReceived:
            AttributedString(byViewer
                ? String(localized: "\(repayer) paid you back")
                : String(localized: "You paid \(actor) back"))
        default: Self.emphasizing(event.expenseTitle, in: titledSentence)
        }
    }

    /// Stands in for the title, so a translation can put it anywhere in the sentence.
    private static let titleSlot = "\u{FFFC}"

    private var titledSentence: String {
        let title = Self.titleSlot
        switch event.kind {
        case .shared: return byViewer ? String(localized: "You shared \(title) with \(people)") : String(localized: "\(actor) shared \(title) with \(people)")
        case .accepted: return byViewer ? String(localized: "You accepted \(title)") : String(localized: "\(actor) accepted \(title)")
        case .rejected: return byViewer ? String(localized: "You declined \(title)") : String(localized: "\(actor) declined \(title)")
        case .proposalAccepted: return proposalAccepted(title)
        case .proposalRejected: return proposalRejected(title)
        case .edited: return byViewer ? String(localized: "You edited \(title)") : String(localized: "\(actor) edited \(title)")
        case .participantRemoved:
            return byViewer ? String(localized: "You removed \(people) from \(title)") : String(localized: "\(actor) removed you from \(title)")
        case .deleted: return byViewer ? String(localized: "You deleted \(title)") : String(localized: "\(actor) deleted \(title)")
        case .proposalCreated:
            return byViewer ? String(localized: "You suggested changes to \(title)") : String(localized: "\(actor) suggested changes to \(title)")
        case .autoAccepted: return String(localized: "\(title) was accepted automatically")
        case .proposalSuperseded:
            return byViewer ? String(localized: "Your changes to \(title) were replaced") : String(localized: "\(actor)'s changes to \(title) were replaced")
        case .refunded: return byViewer ? String(localized: "You marked \(title) as a refund") : String(localized: "\(actor) marked \(title) as a refund")
        case .refundUndone: return byViewer ? String(localized: "You undid the refund on \(title)") : String(localized: "\(actor) undid the refund on \(title)")
        // These name no expense.
        case .walletTitleCorrected, .walletMerchantCorrected, .walletCategoryCorrected, .walletMerchantReverted, .walletCategoryReverted,
             .shareCategoryChanged, .repaymentRecorded, .repaymentReceived, .managedRepaymentRecorded, .managedRepaymentReceived, .repaymentReversed:
            return sentence
        }
    }

    private func proposalAccepted(_ title: String) -> String {
        switch (byViewer, toViewer) {
        case (true, true): String(localized: "You accepted your changes to \(title)")
        case (true, false): String(localized: "You accepted \(recipient)'s changes to \(title)")
        case (false, true): String(localized: "\(actor) accepted your changes to \(title)")
        case (false, false): String(localized: "\(actor) accepted \(recipient)'s changes to \(title)")
        }
    }

    private func proposalRejected(_ title: String) -> String {
        switch (byViewer, toViewer) {
        case (true, true): String(localized: "You declined your changes to \(title)")
        case (true, false): String(localized: "You declined \(recipient)'s changes to \(title)")
        case (false, true): String(localized: "\(actor) declined your changes to \(title)")
        case (false, false): String(localized: "\(actor) declined \(recipient)'s changes to \(title)")
        }
    }

    // MARK: Names

    /// Puts the bold title where the translated sentence has `titleSlot`.
    private static func emphasizing(_ expenseTitle: String, in text: String) -> AttributedString {
        var title = AttributedString(expenseTitle)
        title.inlinePresentationIntent = .stronglyEmphasized
        guard let slot = text.range(of: titleSlot) else { return AttributedString(text) }
        return AttributedString(String(text[..<slot.lowerBound])) + title + AttributedString(String(text[slot.upperBound...]))
    }

    /// Recipient names with the viewer as "you", listed first.
    private var recipientMentions: [String] {
        let you = String(localized: "you", comment: "The person using the app, in a list of people")
        guard !event.recipientNames.isEmpty else { return [toViewer ? you : recipient] }
        guard event.recipientIds.count == event.recipientNames.count else { return event.recipientNames.map(ServerName.localized) }
        var others: [String] = []
        var includesViewer = false
        for (id, name) in zip(event.recipientIds, event.recipientNames) {
            if id == viewerId { includesViewer = true } else { others.append(ServerName.localized(name)) }
        }
        return includesViewer ? [you] + others : others
    }

    private var people: String {
        let names = recipientMentions
        switch names.count {
        case 0: return String(localized: "a participant")
        case 1: return names[0]
        case 2: return String(localized: "\(names[0]) and \(names[1])")
        default:
            let more = names.count - 2
            return String(localized: "\(names[0]), \(names[1]) and \(more) more")
        }
    }
}
