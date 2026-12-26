import CryptoKit
import Foundation

/// Reads a Splitwise CSV export (Account → Export as spreadsheet) and turns it into Loam
/// expenses and repayments. Pure logic: no storage, no network.
///
/// Each export row holds the net balance of every person (paid − owed). Loam keeps a single
/// payer per expense, so a row is importable when exactly one person paid.
enum SplitwiseImport {
    /// Stored on each imported expense and seen by friends in their own language, so it stays English.
    static let importNote = "Imported from Splitwise"

    struct Row: Equatable, Sendable {
        var index: Int
        /// Position among earlier rows with the same date, text, amounts and balances.
        var occurrence = 0
        var date: Date
        var description: String
        var category: String
        var costMinor: Int
        var currency: String
        /// Net balance in minor units per column, parallel to `Export.people`.
        var nets: [Int]
        var isPayment: Bool

        /// What makes a row itself, independent of where it sits in the file.
        var identity: String {
            let day = SplitwiseImport.dayString(date)
            return "\(day)|\(description)|\(costMinor)|\(currency)|\(nets)"
        }
    }

    struct Export: Equatable, Sendable {
        var people: [String]
        var rows: [Row]
    }

    enum ParseError: LocalizedError, Equatable {
        case notSplitwise
        case noRows

        var errorDescription: String? {
            switch self {
            case .notSplitwise: return String(localized: "This doesn’t look like a Splitwise export. Export your group as a spreadsheet (CSV) and try again.")
            case .noRows: return String(localized: "No expenses found in this file.")
            }
        }
    }

    enum SkipReason: Equatable, Sendable {
        case notInvolvingYou
        case multiplePayers
        case invalid
        /// Loam stores amounts in the currencies it supports only.
        case unsupportedCurrency
    }

    struct PlannedExpense: Equatable, Sendable {
        var expense: ExpenseRecord
        /// Position in the file, which keeps same-day rows in the order they happened.
        var order: Int
    }

    struct PlannedPayment: Equatable, Sendable {
        var order: Int
        var operationId: UUID
        var personId: UUID
        /// True when the other person paid you.
        var isReceived: Bool
        var amountMinor: Int
        var currency: String
        var note: String?
        var date: Date
    }

    struct Plan: Equatable, Sendable {
        var expenses: [PlannedExpense] = []
        var payments: [PlannedPayment] = []
        var skipped: [(row: Int, reason: SkipReason)] = []

        static func == (lhs: Plan, rhs: Plan) -> Bool {
            lhs.expenses == rhs.expenses && lhs.payments == rhs.payments
                && lhs.skipped.map(\.row) == rhs.skipped.map(\.row)
        }
    }

    // MARK: - Parsing

    static func parse(_ text: String) throws -> Export {
        let records = csvRecords(text)
        guard let headerIndex = records.firstIndex(where: { isHeader($0) }) else { throw ParseError.notSplitwise }
        let header = records[headerIndex].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let people = Array(header.dropFirst(5)).filter { !$0.isEmpty }
        guard !people.isEmpty else { throw ParseError.notSplitwise }

        var rows: [Row] = []
        for (offset, record) in records.dropFirst(headerIndex + 1).enumerated() {
            guard record.count >= 5 + people.count else { continue }
            let description = record[1].trimmingCharacters(in: .whitespacesAndNewlines)
            // The footer line, and blank separator lines, carry no date.
            guard let date = parseDate(record[0]), description.lowercased() != "total balance" else { continue }
            guard let cost = parseMinor(record[3]) else { continue }
            var nets: [Int] = []
            for column in 0..<people.count { nets.append(parseMinor(record[5 + column]) ?? 0) }
            let category = record[2].trimmingCharacters(in: .whitespacesAndNewlines)
            rows.append(Row(
                index: offset,
                date: date,
                description: description,
                category: category,
                costMinor: abs(cost),
                currency: record[4].trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
                nets: nets,
                isPayment: isPayment(category: category, description: description)
            ))
        }
        var seen: [String: Int] = [:]
        for i in rows.indices {
            let key = rows[i].identity
            rows[i].occurrence = seen[key, default: 0]
            seen[key, default: 0] += 1
        }
        guard !rows.isEmpty else { throw ParseError.noRows }
        return Export(people: people, rows: rows)
    }

    /// Repayments: "X paid Y" in the Payment category, and the settle-up lines Splitwise writes
    /// in the account's language.
    private static func isPayment(category: String, description: String) -> Bool {
        if category.caseInsensitiveCompare("Payment") == .orderedSame { return true }
        let settle = ["settle all balances", "rozlicz wszystkie salda"]
        return settle.contains(description.lowercased())
    }

    private static func isHeader(_ record: [String]) -> Bool {
        guard record.count > 5 else { return false }
        let names = record.prefix(5).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        return names == ["date", "description", "category", "cost", "currency"]
    }

    static func dayString(_ date: Date) -> String {
        let parts = AppPreferences.calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static func parseDate(_ raw: String) -> Date? {
        let formatter = DateFormatter()
        formatter.calendar = AppPreferences.calendar
        formatter.timeZone = AppPreferences.calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return formatter.date(from: String(trimmed.prefix(10)))
    }

    /// "12.34", "12,34", "1,234.56", "-5" → minor units. Nil when it isn't a number, or is
    /// larger than the server's 32-bit amounts, which also keeps a row's sums from overflowing.
    static func parseMinor(_ raw: String) -> Int? {
        var text = raw.filter { !$0.isWhitespace && $0 != "\u{00A0}" }
        guard !text.isEmpty else { return nil }
        var negative = false
        if text.hasPrefix("-") { negative = true; text.removeFirst() }
        guard !text.isEmpty, text.allSatisfy({ ($0.isASCII && $0.isNumber) || $0 == "." || $0 == "," }) else { return nil }
        let lastSeparator = text.lastIndex(where: { $0 == "." || $0 == "," })
        var whole = text
        var fraction = ""
        if let lastSeparator {
            let tail = text[text.index(after: lastSeparator)...]
            let hasBoth = text.contains(".") && text.contains(",")
            let sameSeparatorCount = text.filter { $0 == text[lastSeparator] }.count
            if hasBoth || tail.count <= 2 || sameSeparatorCount == 1 && tail.count != 3 {
                whole = String(text[..<lastSeparator])
                fraction = String(tail)
            }
        }
        whole = whole.filter { $0.isASCII && $0.isNumber }
        guard fraction.count <= 2, fraction.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        guard let major = Int(whole.isEmpty ? "0" : whole) else { return nil }
        guard let fractionDigits = fraction.isEmpty ? 0 : Int(fraction) else { return nil }
        let fractionMinor = fraction.count == 1 ? fractionDigits * 10 : fractionDigits
        let (scaled, overflow) = major.multipliedReportingOverflow(by: 100)
        guard !overflow else { return nil }
        let (value, addOverflow) = scaled.addingReportingOverflow(fractionMinor)
        guard !addOverflow, value <= Int(Int32.max) else { return nil }
        return negative ? -value : value
    }

    /// RFC 4180 records: quoted fields, doubled quotes, newlines inside quotes, BOM.
    static func csvRecords(_ text: String) -> [[String]] {
        var records: [[String]] = []
        var record: [String] = []
        var field = ""
        var inQuotes = false
        var characters = Array(text.unicodeScalars.map(Character.init))
        if characters.first == "\u{FEFF}" { characters.removeFirst() }
        var i = 0
        while i < characters.count {
            let c = characters[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < characters.count, characters[i + 1] == "\"" { field.append("\""); i += 1 } else { inQuotes = false }
                } else {
                    field.append(c)
                }
            } else if c == "\"" {
                inQuotes = true
            } else if c == "," {
                record.append(field); field = ""
            } else if c == "\n" || c == "\r\n" || c == "\r" {
                record.append(field); field = ""
                if !(record.count == 1 && record[0].isEmpty) { records.append(record) }
                record = []
            } else {
                field.append(c)
            }
            i += 1
        }
        if !field.isEmpty || !record.isEmpty {
            record.append(field)
            records.append(record)
        }
        return records
    }

    // MARK: - Planning

    /// People who appear with a non-zero balance in a row that involves `meIndex`.
    /// Only these need a Loam person.
    static func involvedPeople(in export: Export, meIndex: Int) -> [Int] {
        var involved = Set<Int>()
        for row in export.rows where row.nets[meIndex] != 0 {
            for (column, net) in row.nets.enumerated() where column != meIndex && net != 0 { involved.insert(column) }
        }
        return involved.sorted()
    }

    /// - Parameters:
    ///   - meIndex: the column that is the signed-in person.
    ///   - mapping: Loam user id per other column (placeholders).
    ///   - pendingUsers: mapped people with an account, who still have to accept their shares.
    static func plan(_ export: Export, meIndex: Int, me: UUID, mapping: [Int: UUID], pendingUsers: Set<UUID> = [], now: Date = Date()) -> Plan {
        var plan = Plan()
        for row in export.rows {
            guard row.nets[meIndex] != 0 else { plan.skipped.append((row.index, .notInvolvingYou)); continue }
            guard row.currency.isEmpty || AppPreferences.supportedCurrencies.contains(row.currency) else {
                plan.skipped.append((row.index, .unsupportedCurrency)); continue
            }
            let payers = row.nets.indices.filter { row.nets[$0] > 0 }
            guard payers.count == 1, let payerColumn = payers.first else { plan.skipped.append((row.index, .multiplePayers)); continue }
            func user(_ column: Int) -> UUID? { column == meIndex ? me : mapping[column] }
            guard let payerId = user(payerColumn) else { plan.skipped.append((row.index, .invalid)); continue }

            if row.isPayment {
                let recipients = row.nets.indices.filter { row.nets[$0] < 0 }
                guard recipients.count == 1, let recipientColumn = recipients.first,
                      payerColumn == meIndex || recipientColumn == meIndex,
                      let recipientId = user(recipientColumn), row.costMinor > 0
                else { plan.skipped.append((row.index, .invalid)); continue }
                let other = payerColumn == meIndex ? recipientId : payerId
                plan.payments.append(PlannedPayment(
                    order: row.index,
                    operationId: stableId("payment", me, row, people: export.people),
                    personId: other,
                    isReceived: recipientColumn == meIndex,
                    amountMinor: row.costMinor,
                    currency: row.currency.isEmpty ? AppPreferences.defaultCurrencyCode : row.currency,
                    note: Self.importNote,
                    date: row.date
                ))
                continue
            }

            var owed: [(UUID, Int)] = []
            var othersOwed = 0
            var valid = row.costMinor > 0
            for (column, net) in row.nets.enumerated() where column != payerColumn && net < 0 {
                guard let id = user(column) else { valid = false; break }
                owed.append((id, -net)); othersOwed += -net
            }
            let payerOwed = row.costMinor - othersOwed
            guard valid, payerOwed >= 0 else { plan.skipped.append((row.index, .invalid)); continue }
            let shares = ([(payerId, payerOwed)] + owed).map { id, amount in
                pendingUsers.contains(id)
                    ? ExpenseShareRecord(userId: id, amountMinor: amount, status: .pending)
                    : ExpenseShareRecord(userId: id, amountMinor: amount, status: .accepted, respondedAt: now)
            }
            plan.expenses.append(PlannedExpense(expense: ExpenseRecord(
                id: stableId("expense", me, row, people: export.people),
                amountMinor: row.costMinor,
                currency: row.currency.isEmpty ? AppPreferences.defaultCurrencyCode : row.currency,
                category: mapCategory(row.category),
                title: row.description.isEmpty ? nil : row.description,
                note: Self.importNote,
                spentAt: row.date,
                paidBy: payerId,
                createdBy: me,
                shares: shares,
                createdAt: now,
                updatedAt: now
            ), order: row.index))
        }
        return plan
    }

    /// Who a Splitwise person becomes in Loam.
    enum Target: Hashable, Sendable {
        case new
        case existing(UUID)
    }

    /// An expense is the same one when day, amount, currency, payer and everyone's share match.
    /// Titles and categories are ignored, since they are edited freely after the fact.
    static func duplicateKey(_ expense: ExpenseRecord) -> String {
        let shares = expense.shares
            .filter { $0.amountMinor > 0 }
            .map { "\($0.userId.uuidString):\($0.amountMinor)" }
            .sorted()
            .joined(separator: ",")
        return "\(dayString(expense.spentAt))|\(expense.amountMinor)|\(expense.currency)|\(expense.paidBy.uuidString)|\(shares)"
    }

    /// Planned expenses that don't already exist, matched one for one so two identical
    /// purchases in the file are not both swallowed by a single existing one.
    static func newExpenses(_ planned: [PlannedExpense], existing: [ExpenseRecord]) -> (new: [PlannedExpense], duplicates: Int) {
        let plannedIds = Set(planned.map(\.expense.id))
        let existingIds = Set(existing.map(\.id))
        // Rows already imported are matched by id first, so they don't also use up an
        // existing expense that a different, new row should be compared against.
        var remaining: [String: Int] = [:]
        for expense in existing where !plannedIds.contains(expense.id) { remaining[duplicateKey(expense), default: 0] += 1 }
        var fresh: [PlannedExpense] = []
        var duplicates = 0
        for item in planned {
            if existingIds.contains(item.expense.id) { duplicates += 1; continue }
            let key = duplicateKey(item.expense)
            if let count = remaining[key], count > 0 {
                remaining[key] = count - 1
                duplicates += 1
            } else {
                fresh.append(item)
            }
        }
        return (fresh, duplicates)
    }

    struct Candidate: Equatable, Sendable {
        var id: UUID
        var name: String
    }

    /// The Loam person a Splitwise name most likely is. Exact names win, then "Julia D." against
    /// "Julia Dębiec" (same first name, matching last initial or prefix), then a first name that
    /// only one candidate has. Nil when it would be a guess between several people.
    static func suggestMatch(for name: String, in candidates: [Candidate]) -> UUID? {
        let target = tokens(name)
        guard let first = target.first else { return nil }
        let exact = candidates.filter { tokens($0.name) == target }
        if exact.count == 1 { return exact[0].id }
        let close = candidates.filter { candidate in
            let other = tokens(candidate.name)
            guard other.first == first else { return false }
            guard target.count > 1, other.count > 1 else { return false }
            let (a, b) = (target.last!, other.last!)
            return a.hasPrefix(b) || b.hasPrefix(a)
        }
        if close.count == 1 { return close[0].id }
        let sameFirst = candidates.filter { tokens($0.name).first == first }
        // A first name alone is only enough when one side has no last name to contradict it.
        guard sameFirst.count == 1, exact.isEmpty, close.isEmpty else { return nil }
        return target.count == 1 || tokens(sameFirst[0].name).count == 1 ? sameFirst[0].id : nil
    }

    private static func tokens(_ name: String) -> [String] {
        name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "ł", with: "l")
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    static func mapCategory(_ splitwise: String) -> ExpenseCategory {
        let name = splitwise.lowercased()
        let words = name.split { !$0.isLetter }.map(String.init)
        func has(_ keywords: String...) -> Bool {
            keywords.contains { key in words.contains { $0 == key || (key.count >= 5 && $0.hasPrefix(key)) } }
        }
        if has("grocer", "supermarket") { return .groceries }
        if has("dining", "restaurant", "coffee", "food", "liquor") { return .dining }
        if has("heat", "electric", "water", "trash", "internet", "phone", "utilit", "cleaning") { return .utilities }
        if has("taxi", "bus", "train", "car", "fuel", "gas", "parking", "bicycle", "transport") { return .transport }
        if has("hotel", "plane", "vacation", "trip") { return .travel }
        if has("rent", "mortgage", "household", "furniture", "home", "maintenance", "lawn", "pet", "pets") { return .housing }
        if has("medical", "health", "pharmac") { return .health }
        if has("movie", "music", "game", "games", "sport", "entertain", "party") { return .entertainment }
        if has("cloth", "electronic", "gift", "gifts", "shopping") { return .shopping }
        return .other
    }

    /// The same file produces the same ids, so importing it twice doesn't duplicate anything.
    static func stableId(_ kind: String, _ me: UUID, _ row: Row, people: [String]) -> UUID {
        let involved = row.nets.indices.filter { row.nets[$0] != 0 }.map { people[$0] }
        let key = "splitwise|\(kind)|\(me.uuidString)|\(row.identity)|\(involved)|\(row.occurrence)"
        var bytes = Array(SHA256.hash(data: Data(key.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}
