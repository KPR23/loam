import Foundation

/// One thing an edit changed on an expense, for the history to show as "before → after".
/// The backend stores it with the edit; a field this version doesn't know is skipped.
struct ActivityChange: Decodable, Hashable, Sendable {
    enum Field: String, Sendable {
        case title, merchant, amount, category, date, note, payer, split

        var label: String {
            switch self {
            case .title: String(localized: "Title")
            case .merchant: String(localized: "Merchant")
            case .amount: String(localized: "Amount")
            case .category: String(localized: "Category")
            case .date: String(localized: "Date")
            case .note: String(localized: "Note")
            case .payer: String(localized: "Paid by")
            case .split: String(localized: "split-noun", defaultValue: "Split")
            }
        }
    }

    struct Person: Decodable, Hashable, Sendable {
        let name: String
        let amountMinor: Int

        private enum CodingKeys: String, CodingKey {
            case name
            case amountMinor = "amount_minor"
        }
    }

    let field: Field
    /// The old and new value as text; nil when the field was empty. For an amount, the minor units.
    let from: String?
    let to: String?
    let fromCurrency: String?
    let toCurrency: String?
    /// Who owed what before and after, for a split.
    let fromPeople: [Person]
    let toPeople: [Person]

    init(
        field: Field, from: String? = nil, to: String? = nil, fromCurrency: String? = nil, toCurrency: String? = nil,
        fromPeople: [Person] = [], toPeople: [Person] = []
    ) {
        self.field = field
        self.from = from
        self.to = to
        self.fromCurrency = fromCurrency
        self.toCurrency = toCurrency
        self.fromPeople = fromPeople
        self.toPeople = toPeople
    }

    private enum CodingKeys: String, CodingKey {
        case field, from, to
        case fromCurrency = "from_currency"
        case toCurrency = "to_currency"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard let field = Field(rawValue: try values.decode(String.self, forKey: .field)) else {
            throw DecodingError.dataCorruptedError(forKey: .field, in: values, debugDescription: "Unknown field")
        }
        self.field = field
        fromCurrency = try values.decodeIfPresent(String.self, forKey: .fromCurrency)
        toCurrency = try values.decodeIfPresent(String.self, forKey: .toCurrency)
        if field == .split {
            from = nil
            to = nil
            fromPeople = (try? values.decode([Person].self, forKey: .from)) ?? []
            toPeople = (try? values.decode([Person].self, forKey: .to)) ?? []
        } else {
            from = Self.text(in: values, forKey: .from)
            to = Self.text(in: values, forKey: .to)
            fromPeople = []
            toPeople = []
        }
    }

    /// A text or number value as text; nil for null or missing.
    private static func text(in values: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys) -> String? {
        if let string = try? values.decodeIfPresent(String.self, forKey: key) { return string }
        if let number = try? values.decodeIfPresent(Int.self, forKey: key) { return String(number) }
        return nil
    }

    // MARK: - Display

    /// The old value as the history shows it.
    var fromText: String { display(from, currency: fromCurrency, people: fromPeople) }

    /// The new value as the history shows it.
    var toText: String { display(to, currency: toCurrency, people: toPeople) }

    private func display(_ value: String?, currency: String?, people: [Person]) -> String {
        switch field {
        case .split:
            guard !people.isEmpty else { return String(localized: "Not shared") }
            return people.map { "\(ServerName.localized($0.name)): \(Self.money($0.amountMinor, currency: currency))" }.joined(separator: "\n")
        case .amount:
            guard let value, let minor = Int(value) else { return String(localized: "None") }
            return Self.money(minor, currency: currency)
        case .category:
            guard let value, !value.isEmpty else { return String(localized: "None") }
            return ExpenseCategory(rawValue: value)?.displayName ?? value
        case .date:
            guard let value, let date = Self.day.date(from: String(value.prefix(10))) else { return value ?? String(localized: "None") }
            return date.formatted(date: .abbreviated, time: .omitted)
        case .payer:
            guard let value, !value.isEmpty else { return String(localized: "None") }
            return ServerName.localized(value)
        case .title, .merchant, .note:
            guard let value, !value.isEmpty else { return String(localized: "None") }
            return value
        }
    }

    private static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static func money(_ minor: Int, currency: String?) -> String {
        MoneyFormatter.string(from: Money(amountMinor: minor, currencyCode: currency ?? AppPreferences.defaultCurrencyCode))
    }
}

/// Decodes a list and drops the entries this version can't read, instead of failing the whole row.
struct LossyChanges: Decodable, Sendable {
    let values: [ActivityChange]

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var values: [ActivityChange] = []
        while !container.isAtEnd {
            if let change = try? container.decode(ActivityChange.self) {
                values.append(change)
            } else {
                _ = try? container.decode(Discard.self)
            }
        }
        self.values = values
    }

    private struct Discard: Decodable {}
}
