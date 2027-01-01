import Foundation

enum ActivityEventKind: String, Codable, Sendable, CaseIterable {
    case shared = "shared"
    case accepted = "accepted"
    case rejected = "rejected"
    case edited = "edited"
    case walletTitleCorrected = "wallet_title_corrected"
    /// Apple Pay's merchant name cleaned up after saving. Older versions corrected the title instead.
    case walletMerchantCorrected = "wallet_merchant_corrected"
    /// Apple Intelligence chose an Apple Pay expense's category after it was saved.
    case walletCategoryCorrected = "wallet_category_corrected"
    case participantRemoved = "participant_removed"
    case deleted = "deleted"
    case proposalCreated = "proposal_created"
    case proposalAccepted = "proposal_accepted"
    case proposalRejected = "proposal_rejected"
    case autoAccepted = "auto_accepted"
    case proposalSuperseded = "proposal_superseded"
    case repaymentRecorded = "repayment_recorded"
    case repaymentReversed = "repayment_reversed"
    /// The person who was paid recorded it, so the actor is the receiver.
    case repaymentReceived = "repayment_received"
    /// Someone recorded a repayment with a person without an account whom the viewer added. Only the viewer sees it.
    case managedRepaymentRecorded = "managed_repayment_recorded"
    /// The same, recorded by the one who was paid, so the actor is the receiver.
    case managedRepaymentReceived = "managed_repayment_received"
    case refunded = "refunded"
    case refundUndone = "refund_undone"
    /// The viewer filed their own share of a shared expense under a category. Only they see it.
    case shareCategoryChanged = "share_category_changed"
    /// The member undid Apple Intelligence's title or category.
    case walletMerchantReverted = "wallet_merchant_reverted"
    case walletCategoryReverted = "wallet_category_reverted"

    /// A change Apple Pay's automation made to an expense after saving it.
    var isWalletCorrection: Bool {
        self == .walletTitleCorrected || self == .walletMerchantCorrected || self == .walletCategoryCorrected
    }

    var isRepayment: Bool {
        switch self {
        case .repaymentRecorded, .repaymentReversed, .repaymentReceived, .managedRepaymentRecorded, .managedRepaymentReceived: true
        default: false
        }
    }
}

struct ActivityEvent: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let occurredAt: Date
    let kind: ActivityEventKind
    let actorId: UUID
    let actorName: String
    let recipientId: UUID?
    let recipientName: String?
    let recipientNames: [String]
    /// Parallel to `recipientNames` when the backend provides it; empty for older rows.
    let recipientIds: [UUID]
    let expenseId: UUID?
    let repaymentId: UUID?
    let expenseTitle: String
    let previousExpenseTitle: String?
    let usedAppleIntelligence: Bool?
    /// For a category change: what the history names the old and new category (a built-in's key, or a custom name).
    let previousCategoryLabel: String?
    let categoryLabel: String?
    let category: ExpenseCategory
    let affectedShareMinor: Int
    let expenseTotalMinor: Int
    let currency: String
    /// For an edit: what it changed. Only the backend provides it.
    var changes: [ActivityChange] = []

    enum CodingKeys: String, CodingKey {
        case id, occurredAt, kind, actorId, actorName, recipientId, recipientName, recipientNames, recipientIds
        case expenseId, repaymentId, expenseTitle, previousExpenseTitle, usedAppleIntelligence, category, affectedShareMinor, expenseTotalMinor, currency
        case previousCategoryLabel, categoryLabel
    }

    init(id: UUID = UUID(), occurredAt: Date = Date(), kind: ActivityEventKind, actorId: UUID, actorName: String, recipientId: UUID? = nil, recipientName: String? = nil, recipientNames: [String] = [], recipientIds: [UUID] = [], expenseId: UUID? = nil, repaymentId: UUID? = nil, expenseTitle: String, previousExpenseTitle: String? = nil, usedAppleIntelligence: Bool? = nil, previousCategoryLabel: String? = nil, categoryLabel: String? = nil, category: ExpenseCategory, affectedShareMinor: Int, expenseTotalMinor: Int, currency: String, changes: [ActivityChange] = []) {
        self.id = id; self.occurredAt = occurredAt; self.kind = kind; self.actorId = actorId; self.actorName = actorName
        self.recipientId = recipientId; self.recipientName = recipientName; self.expenseId = expenseId
        self.recipientNames = recipientNames.isEmpty ? (recipientName.map { [$0] } ?? []) : recipientNames
        self.recipientIds = recipientIds.isEmpty ? (recipientId.map { [$0] } ?? []) : recipientIds
        self.repaymentId = repaymentId
        self.expenseTitle = expenseTitle; self.category = category; self.affectedShareMinor = affectedShareMinor
        self.previousExpenseTitle = previousExpenseTitle
        self.usedAppleIntelligence = usedAppleIntelligence
        self.previousCategoryLabel = previousCategoryLabel
        self.categoryLabel = categoryLabel
        self.expenseTotalMinor = expenseTotalMinor; self.currency = currency
        self.changes = changes
    }

    var actorDisplayName: String { ServerName.localized(actorName) }

    var symbolName: String {
        switch kind {
        case .shared: return "person.2.fill"
        case .accepted, .proposalAccepted, .autoAccepted: return "checkmark.circle.fill"
        case .rejected, .proposalRejected: return "xmark.circle.fill"
        case .edited, .proposalCreated: return "pencil.circle.fill"
        case .walletTitleCorrected, .walletMerchantCorrected: return usedAppleIntelligence == true ? "sparkles" : "pencil.circle.fill"
        case .walletCategoryCorrected: return "sparkles"
        case .walletMerchantReverted, .walletCategoryReverted: return "arrow.uturn.backward.circle.fill"
        case .participantRemoved, .deleted, .proposalSuperseded: return "trash.circle.fill"
        case .repaymentRecorded, .repaymentReceived, .managedRepaymentRecorded, .managedRepaymentReceived: return "\(RepaymentRecord.symbolName).circle.fill"
        case .repaymentReversed: return "arrow.uturn.backward.circle.fill"
        case .refunded: return "arrow.uturn.backward.circle.fill"
        case .refundUndone: return "arrow.uturn.forward.circle.fill"
        case .shareCategoryChanged: return "tag.circle.fill"
        }
    }
}

struct ActivityPage: Sendable {
    let events: [ActivityEvent]
    let hasMore: Bool
    /// ID of the last row the backend returned for this page, including rows
    /// this client could not show, so paging never stalls on them.
    let nextCursor: UUID?
}
