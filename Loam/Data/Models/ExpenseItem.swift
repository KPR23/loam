import Foundation

/// Where an item came from. Scanning a receipt will fill the same rows people add by hand.
enum ExpenseItemSource: String, Codable, Hashable, Sendable {
    case manual
    case scan
}

/// One line of what an expense was made of, like a line on a receipt.
///
/// What no item covers is the expense's "unlisted" remainder, which is not stored: it is the
/// total minus the items, and the app splits it like an item.
struct ExpenseItemRecord: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var amountMinor: Int
    /// The people it is split equally among. Nil means everyone in the expense.
    var assigneeIds: [UUID]?
    var quantity: Double?
    var source: ExpenseItemSource

    init(
        id: UUID = UUID(),
        name: String,
        amountMinor: Int,
        assigneeIds: [UUID]? = nil,
        quantity: Double? = nil,
        source: ExpenseItemSource = .manual
    ) {
        self.id = id
        self.name = name
        self.amountMinor = amountMinor
        self.assigneeIds = assigneeIds
        self.quantity = quantity
        self.source = source
    }

    /// Everything but the id and name is optional, so older saved copies decode.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        amountMinor = try container.decode(Int.self, forKey: .amountMinor)
        assigneeIds = try container.decodeIfPresent([UUID].self, forKey: .assigneeIds)
        quantity = try container.decodeIfPresent(Double.self, forKey: .quantity)
        source = try container.decodeIfPresent(ExpenseItemSource.self, forKey: .source) ?? .manual
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, amountMinor, assigneeIds, quantity, source
    }
}

/// The wire shape of an item, as stored in `expense_item` and sent in `save_expense`.
struct ExpenseItemDTO: Codable, Sendable, Hashable {
    var id: UUID?
    var expenseId: UUID?
    var position: Int?
    var name: String
    var amountMinor: Int
    var assigneeIds: [UUID]?
    var quantity: Double?
    var source: ExpenseItemSource?

    enum CodingKeys: String, CodingKey {
        case id
        case expenseId = "expense_id"
        case position
        case name
        case amountMinor = "amount_minor"
        case assigneeIds = "assignee_ids"
        case quantity
        case source
    }

    init(_ record: ExpenseItemRecord) {
        id = record.id
        name = record.name
        amountMinor = record.amountMinor
        assigneeIds = record.assigneeIds
        quantity = record.quantity
        source = record.source
    }

    func toRecord() -> ExpenseItemRecord {
        ExpenseItemRecord(
            id: id ?? UUID(),
            name: name,
            amountMinor: amountMinor,
            assigneeIds: assigneeIds,
            quantity: quantity,
            source: source ?? .manual
        )
    }

    /// Items in the order they were saved in.
    static func records(_ rows: [ExpenseItemDTO]?) -> [ExpenseItemRecord] {
        (rows ?? [])
            .enumerated()
            .sorted { ($0.element.position ?? $0.offset, $0.offset) < ($1.element.position ?? $1.offset, $1.offset) }
            .map { $0.element.toRecord() }
    }
}
