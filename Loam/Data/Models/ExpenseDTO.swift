import Foundation

/// Wire models for PostgREST (`snake_case`, `spent_at` as `yyyy-MM-dd`).
struct ExpenseShareDTO: Codable, Sendable, Hashable {
    var id: UUID?
    var expenseId: UUID?
    var userId: UUID
    var amountMinor: Int
    var status: ExpenseShareStatus?
    var respondedAt: Date?
    var acceptedViaTrust: Bool?
    var category: ExpenseCategory?
    /// Embedded `custom_category` row; only its owner can read it.
    var customCategory: CustomCategory?

    enum CodingKeys: String, CodingKey {
        case id
        case expenseId = "expense_id"
        case userId = "user_id"
        case amountMinor = "amount_minor"
        case status
        case respondedAt = "responded_at"
        case acceptedViaTrust = "accepted_via_trust"
        case category
        case customCategory = "custom_category"
    }

    func toRecord() -> ExpenseShareRecord {
        ExpenseShareRecord(
            id: id ?? UUID(),
            userId: userId,
            amountMinor: amountMinor,
            status: status ?? .accepted,
            respondedAt: respondedAt,
            acceptedViaTrust: acceptedViaTrust ?? false,
            category: category,
            customCategory: customCategory
        )
    }
}

struct ExpenseDTO: Codable, Sendable, Hashable {
    var id: UUID?
    var amountMinor: Int
    var currency: String
    var category: ExpenseCategory
    /// Embedded `custom_category` row, readable by everyone on the expense.
    var customCategory: CustomCategory?
    var title: String?
    var titleCorrectedByAI: Bool?
    var merchant: String?
    var merchantCorrectedByAI: Bool?
    var categoryCorrectedByAI: Bool?
    var aiCorrections: Int?
    var note: String?
    var location: ExpenseLocation?
    var spentAt: String
    var paidBy: UUID
    var createdBy: UUID
    var version: Int?
    var recurringId: UUID?
    var createdAt: Date?
    var updatedAt: Date?
    var refundedAt: Date?
    var expenseShare: [ExpenseShareDTO]?
    var expenseItem: [ExpenseItemDTO]?

    enum CodingKeys: String, CodingKey {
        case id
        case amountMinor = "amount_minor"
        case currency
        case category
        case customCategory = "custom_category"
        case title
        case titleCorrectedByAI = "title_corrected_by_ai"
        case merchant
        case merchantCorrectedByAI = "merchant_corrected_by_ai"
        case categoryCorrectedByAI = "category_corrected_by_ai"
        case aiCorrections = "ai_corrections"
        case note
        case location
        case spentAt = "spent_at"
        case paidBy = "paid_by"
        case createdBy = "created_by"
        case recurringId = "recurring_id"
        case version
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case refundedAt = "refunded_at"
        case expenseShare = "expense_share"
        case expenseItem = "expense_item"
    }

    func toRecord() -> ExpenseRecord? {
        guard let spent = CalendarDateCodec.date(from: spentAt) else { return nil }
        let shares = (expenseShare ?? []).map { $0.toRecord() }
        var record = ExpenseRecord(
            id: id ?? UUID(),
            amountMinor: amountMinor,
            currency: currency,
            category: category,
            customCategory: customCategory,
            title: title,
            merchant: merchant,
            note: note,
            location: location,
            spentAt: spent,
            paidBy: paidBy,
            createdBy: createdBy,
            version: version ?? 1,
            recurringId: recurringId,
            shares: shares,
            items: ExpenseItemDTO.records(expenseItem),
            createdAt: createdAt ?? Date(),
            updatedAt: updatedAt ?? Date(),
            titleCorrectedByAI: titleCorrectedByAI,
            merchantCorrectedByAI: merchantCorrectedByAI,
            categoryCorrectedByAI: categoryCorrectedByAI,
            refundedAt: refundedAt
        )
        record.aiCorrectionCount = aiCorrections
        return record
    }
}

/// Complete transaction payload. Consent fields are assigned by the server.
struct ExpenseInsertDTO: Encodable, Sendable {
    var id: UUID
    var amountMinor: Int
    var currency: String
    var category: ExpenseCategory
    var title: String?
    var merchant: String?
    var note: String?
    var location: ExpenseLocation?
    var spentAt: String
    var paidBy: UUID
    var recurringId: UUID?
    var customCategoryId: UUID?
    var shares: [ProposalShareDTO]
    var items: [ExpenseItemDTO]
    enum CodingKeys: String, CodingKey {
        case id, currency, category, title, merchant, note, location, shares, items
        case amountMinor = "amount_minor", spentAt = "spent_at", paidBy = "paid_by", recurringId = "recurring_id"
        case customCategoryId = "custom_category_id"
    }
    init(from record: ExpenseRecord) {
        id = record.id; amountMinor = record.amountMinor; currency = record.currency
        category = record.category; customCategoryId = record.customCategory?.id
        title = record.title; merchant = record.merchant; note = record.note; location = record.location
        spentAt = CalendarDateCodec.string(from: record.spentAt); paidBy = record.paidBy; recurringId = record.recurringId
        shares = record.shares.map { ProposalShareDTO(userId: $0.userId, amountMinor: $0.amountMinor) }
        items = record.items.map(ExpenseItemDTO.init)
    }

    /// `custom_category_id`, `merchant` and `items` are always sent, as null or empty when there
    /// is none: the server keeps the current value only when the key is missing (older builds).
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(amountMinor, forKey: .amountMinor)
        try container.encode(currency, forKey: .currency)
        try container.encode(category, forKey: .category)
        try container.encodeIfPresent(title, forKey: .title)
        try container.encode(merchant, forKey: .merchant)
        try container.encodeIfPresent(note, forKey: .note)
        try container.encodeIfPresent(location, forKey: .location)
        try container.encode(spentAt, forKey: .spentAt)
        try container.encode(paidBy, forKey: .paidBy)
        try container.encodeIfPresent(recurringId, forKey: .recurringId)
        try container.encode(customCategoryId, forKey: .customCategoryId)
        try container.encode(shares, forKey: .shares)
        try container.encode(items, forKey: .items)
    }
}
