import CoreGraphics
import Foundation

/// One piece of text the recognizer found on a receipt, with where it sat on the page.
/// `frame` is normalized (0...1) with the origin at the bottom left, as Vision reports it.
struct ReceiptTextLine: Equatable, Sendable {
    var text: String
    var frame: CGRect
}

/// One printed row, with where it started on the page when that is known.
struct ReceiptRow: Equatable, Sendable {
    var text: String
    /// The left edge of the row's first piece, normalized like `ReceiptTextLine.frame`.
    var minX: CGFloat?
    /// The width of one character in that piece, to measure an indent whatever the photo's scale.
    var characterWidth: CGFloat = 0

    /// Starts clearly to the right of `parent`: on a receipt, it belongs to what is above it.
    func isIndented(under parent: ReceiptRow) -> Bool {
        guard let minX, let parentX = parent.minX, parent.characterWidth > 0 else { return false }
        return minX - parentX > parent.characterWidth * 1.4
    }
}

/// What was read off a receipt. Amounts are in minor units; the currency is the form's.
struct ParsedReceipt: Equatable, Sendable {
    struct Item: Equatable, Sendable {
        var name: String
        var amountMinor: Int
        var quantity: Double?
    }

    var merchant: String?
    var date: Date?
    var totalMinor: Int?
    var items: [Item] = []
    /// Deposits paid that belong to no particular item. They are part of the total but never an item.
    var depositMinor = 0
    /// Which reading this is and why, shown by Dev and RC builds only.
    var readBy: String?

    var isEmpty: Bool { items.isEmpty && totalMinor == nil }
    var itemsMinor: Int { items.reduce(0) { $0 + $1.amountMinor } }
    /// The items, with the deposits that belong to none, add up to what the receipt says was paid.
    var isReconciled: Bool { !items.isEmpty && itemsMinor + depositMinor == totalMinor }

    /// Adds a following page of the same receipt: its total is the later one.
    mutating func append(_ page: ParsedReceipt) {
        merchant = merchant ?? page.merchant
        date = date ?? page.date
        totalMinor = page.totalMinor ?? totalMinor
        items += page.items
        depositMinor += page.depositMinor
    }
}

/// Turns recognized receipt text into items: rows are rebuilt from where the text sat, the last
/// amount on a row is the line's price, and a discount row lowers the item above it. Written for
/// Polish and English receipts, where an item is `name  qty x unit  total  TAX`.
enum ReceiptParser {
    static func parse(_ lines: [ReceiptTextLine], calendar: Calendar = .current) -> ParsedReceipt {
        parse(layout: layout(of: lines), calendar: calendar)
    }

    static func parse(rows: [String], calendar: Calendar = .current) -> ParsedReceipt {
        parse(layout: rows.map { ReceiptRow(text: $0) }, calendar: calendar)
    }

    static func parse(layout: [ReceiptRow], calendar: Calendar = .current) -> ParsedReceipt {
        var scan = Scan()
        var receipt = ParsedReceipt()
        for (index, printed) in layout.enumerated() {
            let row = printed.text
            if receipt.date == nil { receipt.date = date(in: row, calendar: calendar) }
            if receipt.merchant == nil, index < 5, isMerchantCandidate(row) { receipt.merchant = clean(row) }
            scan.read(printed, isDate: date(in: row, calendar: calendar) != nil)
        }
        receipt.items = scan.items.filter { $0.amountMinor > 0 }
        receipt.depositMinor = scan.depositMinor
        // Without a "to pay" line, deposits listed under the sum were paid on top of it.
        receipt.totalMinor = scan.dueMinor ?? scan.sumMinor.map { $0 + scan.depositsAfterSumMinor }
        return repaired(receipt)
    }

    /// Drops a row that gives the price left after a discount and was read as an item, if that
    /// makes the items add up. Its label has to say so: two things can cost the same.
    private static func repaired(_ receipt: ParsedReceipt) -> ParsedReceipt {
        guard let total = receipt.totalMinor, !receipt.isReconciled else { return receipt }
        let excess = receipt.itemsMinor + receipt.depositMinor - total
        let extra = receipt.items.indices.dropFirst().reversed().first { index in
            let item = receipt.items[index]
            return item.amountMinor == excess && receipt.items[index - 1].amountMinor == excess
                && matches(folded(item.name), netPricePattern)
        }
        guard let extra else { return receipt }
        var result = receipt
        result.items.remove(at: extra)
        return result
    }

    // MARK: - Rows

    /// Text on the same line of paper, left to right, top to bottom.
    static func rows(from lines: [ReceiptTextLine]) -> [String] {
        layout(of: lines).map(\.text)
    }

    static func layout(of lines: [ReceiptTextLine]) -> [ReceiptRow] {
        let sorted = lines
            .filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            .sorted { $0.frame.midY > $1.frame.midY }
        var groups: [[ReceiptTextLine]] = []
        for line in sorted {
            if let group = groups.last, let first = group.first,
               abs(first.frame.midY - line.frame.midY) <= max(first.frame.height, line.frame.height) * 0.6 {
                groups[groups.count - 1].append(line)
            } else {
                groups.append([line])
            }
        }
        return groups.map { group in
            let pieces = group.sorted { $0.frame.minX < $1.frame.minX }
            let texts = pieces.map { latin($0.text.trimmingCharacters(in: .whitespaces)) }
            return ReceiptRow(
                text: texts.joined(separator: "  "),
                minX: pieces.first?.frame.minX,
                characterWidth: pieces.first.map { $0.frame.width / CGFloat(max(1, texts[0].count)) } ?? 0
            )
        }
    }

    /// The recognizer sometimes answers with a Cyrillic letter that looks like the printed one,
    /// the tax letter "C" most of all.
    private static let lookalikes: [Character: Character] = [
        "А": "A", "В": "B", "С": "C", "Е": "E", "а": "a", "с": "c", "е": "e", "о": "o", "х": "x",
    ]

    private static func latin(_ text: String) -> String {
        String(text.map { lookalikes[$0] ?? $0 })
    }

    // MARK: - Amounts

    private struct Amount {
        var minor: Int
        var range: Range<String.Index>
    }

    /// Thousands may be spaced, "1 234,56", but only where a figure's column or label starts: in
    /// "Pampers 4 120,00" the 4 is part of the name.
    private static let amountPattern = regex(
        #"(?<![\d.,])(-?)\s?((?:(?<=^|^-|\s\s|\s\s-|pln\s|zł\s|zaplaty\s|zapłaty\s|suma\s|total\s|:\s)\d{1,3}(?: \d{3})+)|\d{1,6})"#
            + #"[.,](\d{2})(?!\d|[.,]\d)"#,
        options: .caseInsensitive
    )

    private static func amounts(in text: String) -> [Amount] {
        let whole = NSRange(text.startIndex..., in: text)
        return amountPattern.matches(in: text, range: whole).compactMap { match in
            guard let range = Range(match.range, in: text),
                  let units = Range(match.range(at: 2), in: text), let cents = Range(match.range(at: 3), in: text),
                  let major = Int(text[units].replacingOccurrences(of: " ", with: "")), let minor = Int(text[cents]) else { return nil }
            let negative = match.range(at: 1).length > 0
            return Amount(minor: (negative ? -1 : 1) * (major * 100 + minor), range: range)
        }
    }

    private static func lastAmount(in text: String) -> Amount? { amounts(in: text).last }

    /// Lowercased without Polish marks, so a recognizer that drops them still matches.
    private static func folded(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "ł", with: "l")
            .folding(options: .diacriticInsensitive, locale: Locale(identifier: "pl_PL"))
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    // Labels count at the start of a row, so a product with one of these words in its name stays.
    private static let duePattern = #"^\W*(kwota\s+)?(do\s*zaplaty|amount due|balance due|to pay|naleznosc)\b"#
    private static let sumPattern = #"^\W*(grand\s+)?(suma|razem|total)\b"#
    private static let notTotalPattern = #"\bptu\b|podatek|rabat|opust|upust|discount|\b(suma|razem|total)\s+(vat|tax)\b"#
    private static let discountPattern = #"[o0]pust|upust|rabat|discount|znizk|obnizk"#
    private static let discountSummaryPattern = #"lacznie|laczn[ya]|\brazem\b|\bsuma\b|\btotal\b|opusty|upusty|rabaty"#
    /// "Sp: A=10,48 B=9,50" and the PTU rows: figures about the sale, not things bought. A total
    /// that includes tax, such as "Total incl. VAT", is not one of them.
    private static let taxSummaryPattern = [
        #"^\W*sp\s*[:.]"#, #"\b[a-g]\s*=\s*\d"#, #"\bptu\b"#, "^\\W*sprzed", "opodatk", #"^\W*(vat|tax|podatek)\b"#,
        #"\b(suma|razem|total)\s+(vat|tax)\b"#, #"\b(vat|tax)\b.*\d\s*%"#,
    ].joined(separator: "|")
    private static let netPricePattern = #"\bpo$|^(cena po|netto)\b|\bnetto$"#
    private static let depositPattern = #"kaucj|zwrotn|opakowa|\bdeposit\b|\bpfand\b"#
    /// Narrower, for telling a deposit row from something bought: "Opakowanie prezentowe" is bought.
    private static let depositRowPattern = #"kaucj|zwrotn|\bdeposit\b|\bpfand\b"#
    private static let depositHeaderPattern = #"^\W*opakowania"#
    private static let ignoredPattern = #"fiskaln|\bnip\b\W*\d|^\W*(nip|gotowka|karta|card|cash|reszta|change|wplata|zaplacono|"#
        + #"platnosc|paragon|kasa|kasjer|sub\s?total|podsuma|tip|napiwek|visa|mastercard|blik)\b"#

    private static func isIgnored(_ folded: String) -> Bool {
        matches(folded, ignoredPattern) || matches(folded, taxSummaryPattern)
    }

    /// A row with a figure and nothing else but perhaps a currency or a tax letter.
    private static func isBareAmount(_ row: String) -> Bool {
        !amounts(in: row).isEmpty && matches(folded(row), #"^[^a-z]*(pln|zl|[a-g])?[^a-z]*$"#)
    }

    // MARK: - Reading row by row

    private struct Scan {
        var items: [ParsedReceipt.Item] = []
        var dueMinor: Int?
        var sumMinor: Int?
        var depositMinor = 0
        var depositsAfterSumMinor = 0

        private enum Total { case due, sum }
        private var pendingName: String?
        /// A total's label whose figure is on the next row.
        private var pendingTotal: Total?
        private var awaitsDiscount = false
        private var inDeposits = false
        /// The figure of an "Opakowania" header, until the lines under it are counted instead.
        private var headerDeposit: (minor: Int, item: Int?)?
        /// The item the next row may discount or add to: only the one directly above.
        private var discountable: Int?
        /// The row that item started on, to tell which rows are indented under it.
        private var parentRow: ReceiptRow?
        private var pendingRow: ReceiptRow?

        private var reachedTotal: Bool { dueMinor != nil || sumMinor != nil }

        mutating func read(_ printed: ReceiptRow, isDate: Bool) {
            let row = printed.text
            let lower = ReceiptParser.folded(row)
            if ReceiptParser.isBareAmount(row), let amount = ReceiptParser.lastAmount(in: row) {
                if let total = pendingTotal { record(total, amount.minor); return }
                if awaitsDiscount { discount(abs(amount.minor)); return }
            }
            pendingTotal = nil
            awaitsDiscount = false
            // A row with "qty x price" is something bought, whatever words its name has.
            let hasQuantity = ReceiptParser.quantityPattern(in: row) != nil

            if ReceiptParser.matches(lower, ReceiptParser.taxSummaryPattern) {
                forget()
            } else if !hasQuantity, ReceiptParser.matches(lower, ReceiptParser.discountPattern) {
                readDiscount(row, lower: lower)
            } else if !hasQuantity, let total = total(in: lower) {
                readTotal(total, row: row, lower: lower)
            } else if isDate || (!hasQuantity && ReceiptParser.isIgnored(lower)) {
                inDeposits = false
                forget()
            } else if !readIndented(printed) {
                readItem(printed, lower: lower, bare: ReceiptParser.isBareAmount(row))
            }
        }

        /// A row indented under an item, such as its deposit, changes that item's price and is
        /// never an item of its own. A row with no name of its own is a price line, not a child.
        private mutating func readIndented(_ printed: ReceiptRow) -> Bool {
            let row = printed.text
            guard pendingName == nil,
                  let index = discountable, items.indices.contains(index),
                  let parentRow, printed.isIndented(under: parentRow) else { return false }
            let quantity = ReceiptParser.quantityPattern(in: row)
            let cut = quantity?.range.lowerBound ?? ReceiptParser.lastAmount(in: row)?.range.lowerBound ?? row.endIndex
            guard ReceiptParser.productName(String(row[..<cut])).contains(where: \.isLetter) else { return false }
            guard let amount = linePrice(of: row) else { return true }
            if headerDeposit != nil {
                readDeposit(amount, isHeader: false)
            } else {
                items[index].amountMinor += amount
            }
            return true
        }

        /// The row's price, worked out when only the unit price made it onto the row.
        private func linePrice(of row: String) -> Int? {
            let found = ReceiptParser.amounts(in: row)
            if let quantity = ReceiptParser.quantityPattern(in: row),
               !found.contains(where: { $0.range.lowerBound >= quantity.range.upperBound }) {
                return Int((quantity.value * Double(quantity.unitMinor)).rounded())
            }
            return found.last?.minor
        }

        /// A deposit is part of the item above it. Under the total, or with nothing above it, it
        /// belongs to no item and only counts towards what was paid.
        private mutating func addDeposit(_ minor: Int) -> Int? {
            if reachedTotal { depositsAfterSumMinor += minor }
            if !reachedTotal, let index = discountable, items.indices.contains(index) {
                items[index].amountMinor += minor
                return index
            }
            depositMinor += minor
            return nil
        }

        private mutating func readDeposit(_ minor: Int, isHeader: Bool) {
            if !isHeader, let header = headerDeposit {
                if reachedTotal { depositsAfterSumMinor -= header.minor }
                if let index = header.item {
                    items[index].amountMinor -= header.minor
                } else {
                    depositMinor -= header.minor
                }
                headerDeposit = nil
            }
            let item = addDeposit(minor)
            if isHeader { headerDeposit = (minor, item) }
        }

        private mutating func readTotal(_ total: Total, row: String, lower: String) {
            inDeposits = false
            forget()
            // A deposit subtotal is neither the total nor something bought.
            guard !ReceiptParser.matches(lower, ReceiptParser.depositPattern) else { return }
            if let amount = ReceiptParser.lastAmount(in: row) {
                record(total, amount.minor)
            } else {
                pendingTotal = total
            }
        }

        private func total(in lower: String) -> Total? {
            guard !ReceiptParser.matches(lower, ReceiptParser.notTotalPattern) else { return nil }
            if ReceiptParser.matches(lower, ReceiptParser.duePattern) { return .due }
            return ReceiptParser.matches(lower, ReceiptParser.sumPattern) ? .sum : nil
        }

        /// The last of each wins: a subtotal can come before the total.
        private mutating func record(_ total: Total, _ minor: Int) {
            pendingTotal = nil
            guard minor > 0 else { return }
            switch total {
            case .due: dueMinor = minor
            case .sum:
                sumMinor = minor
                depositsAfterSumMinor = 0
            }
        }

        private mutating func forget() {
            pendingName = nil
            headerDeposit = nil
            discountable = nil
        }

        private mutating func readDiscount(_ row: String, lower: String) {
            pendingName = nil
            guard !reachedTotal, !ReceiptParser.matches(lower, ReceiptParser.discountSummaryPattern) else {
                discountable = nil
                return
            }
            let found = ReceiptParser.amounts(in: row).map(\.minor)
            // The minus is easily lost, so any figure here comes off the item above.
            if let minor = found.first(where: { $0 < 0 }) ?? found.first {
                discount(abs(minor))
            } else {
                awaitsDiscount = true
            }
        }

        private mutating func discount(_ minor: Int) {
            awaitsDiscount = false
            guard let index = discountable, items.indices.contains(index) else { return }
            items[index].amountMinor -= minor
            if items[index].amountMinor <= 0 {
                items.remove(at: index)
                if headerDeposit?.item == index { headerDeposit = nil }
                discountable = nil
            }
        }

        private mutating func readItem(_ printed: ReceiptRow, lower: String, bare: Bool) {
            let row = printed.text
            // The price after a discount, printed alone under it: already accounted for.
            if bare, pendingName == nil { return }
            let isHeader = ReceiptParser.matches(lower, ReceiptParser.depositHeaderPattern)
            if isHeader { inDeposits = true }
            let isDeposit = inDeposits || ReceiptParser.matches(lower, ReceiptParser.depositRowPattern)
            // Under the total only deposits are still part of what was paid.
            guard !reachedTotal || isDeposit else { forget(); return }

            let quantity = ReceiptParser.quantityPattern(in: row)
            guard let amount = linePrice(of: row) else {
                // A deposit heading names nothing bought, and leaves the item above open to its lines.
                pendingName = !isHeader && ReceiptParser.isNameCandidate(row) ? ReceiptParser.productName(row) : nil
                pendingRow = printed
                if !isHeader { discountable = nil }
                return
            }
            // A minus without a discount word is a return; nobody had it.
            guard amount > 0 else { forget(); return }

            let cut = quantity?.range.lowerBound ?? ReceiptParser.lastAmount(in: row)?.range.lowerBound ?? row.endIndex
            var name = ReceiptParser.productName(String(row[..<cut]))
            var start = printed
            if !name.contains(where: \.isLetter) {
                name = pendingName ?? ""
                start = pendingName == nil ? printed : pendingRow ?? printed
            }
            pendingName = nil
            guard name.contains(where: \.isLetter) else { discountable = nil; return }

            // The name can be on the row above its figures, so it is checked too.
            if isDeposit || ReceiptParser.matches(ReceiptParser.folded(name), ReceiptParser.depositRowPattern) {
                readDeposit(amount, isHeader: isHeader)
                return
            }
            headerDeposit = nil
            items.append(.init(name: ReceiptParser.tidy(name), amountMinor: amount, quantity: quantity?.value))
            discountable = items.count - 1
            parentRow = start
        }
    }

    // MARK: - Names and quantities

    private static let quantityRegex = regex(
        #"(\d+(?:[.,]\d{1,3})?)\s*(?:(?:szt\.?|pcs|kg|op\.?)?\s*[x×х*]|szt\.?|pcs|kg)\s*(?:@\s*)?(\d{1,6}[.,]\d{2})"#,
        options: .caseInsensitive
    )

    private static func quantityPattern(in text: String) -> (value: Double, unitMinor: Int, range: Range<String.Index>)? {
        let whole = NSRange(text.startIndex..., in: text)
        guard let match = quantityRegex.firstMatch(in: text, range: whole),
              let range = Range(match.range, in: text), let value = Range(match.range(at: 1), in: text),
              let price = Range(match.range(at: 2), in: text), let unit = amounts(in: String(text[price])).first,
              let quantity = Double(text[value].replacingOccurrences(of: ",", with: ".")), quantity > 0 else { return nil }
        return (quantity, unit.minor, range)
    }

    /// The product alone: no weight, unit price, tax letter, unit or product code.
    static func productName(_ text: String) -> String {
        var result = text
        // A weight such as "0,535" starts the figures even when the "x" after it was misread.
        if let weight = result.range(of: #"(?<=\s)\d{1,3}[.,]\d{3}(?!\d).*$"#, options: .regularExpression) {
            result.removeSubrange(weight)
        }
        result = result.replacingOccurrences(of: #"^\s*\d{5,}\s+"#, with: "", options: .regularExpression)
        var tokens = result.split(whereSeparator: \.isWhitespace).map(String.init)
        var droppedTaxLetter = false
        while let last = tokens.last, tokens.count > 1 {
            if matches(last, #"^([-\d.,]+|[x×*|]|(?i:kg|szt\.?))$"#) {
                tokens.removeLast()
            } else if !droppedTaxLetter, matches(last, "^[A-Ga-g]$") {
                droppedTaxLetter = true
                tokens.removeLast()
            } else {
                break
            }
        }
        result = tokens.joined(separator: " ")
        // A unit run into the name, as in "b.k.kg".
        result = result.replacingOccurrences(of: #"(?<=\.)(kg|szt)\.?$"#, with: "", options: .regularExpression)
        return String(clean(result).prefix(200))
    }

    /// Strips separators and stray punctuation from the ends of a line.
    private static func clean(_ text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        result = result.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        result = result.replacingOccurrences(of: #"[\s:*\-_|]+$"#, with: "", options: .regularExpression)
        return result.trimmingCharacters(in: .whitespaces)
    }

    /// SHOUTING receipts are easier to read in sentence case.
    private static func tidy(_ name: String) -> String {
        guard name == name.uppercased(), name != name.lowercased() else { return name }
        let lower = name.lowercased()
        return lower.prefix(1).uppercased() + lower.dropFirst()
    }

    private static func isNameCandidate(_ row: String) -> Bool {
        row.filter(\.isLetter).count >= 3 && !isIgnored(folded(row))
    }

    private static func isMerchantCandidate(_ row: String) -> Bool {
        let letters = row.filter(\.isLetter).count
        let digits = row.filter(\.isNumber).count
        return letters >= 3 && digits <= letters / 2 && amounts(in: row).isEmpty && !isIgnored(folded(row))
    }

    // MARK: - Dates

    private static func date(in text: String, calendar: Calendar) -> Date? {
        let whole = NSRange(text.startIndex..., in: text)
        func numbers(_ match: NSTextCheckingResult) -> [Int] {
            (1...3).compactMap { Range(match.range(at: $0), in: text).flatMap { Int(text[$0]) } }
        }
        var parts: DateComponents?
        if let match = isoDate.firstMatch(in: text, range: whole), case let n = numbers(match), n.count == 3 {
            parts = DateComponents(year: n[0], month: n[1], day: n[2])
        } else if let match = dayFirstDate.firstMatch(in: text, range: whole), case let n = numbers(match), n.count == 3 {
            parts = DateComponents(year: n[2], month: n[1], day: n[0])
        }
        guard let parts, let date = calendar.date(from: parts),
              calendar.dateComponents([.year, .month, .day], from: date) == parts.filtered,
              (2000...2100).contains(parts.year ?? 0) else { return nil }
        return date
    }

    private static let isoDate = regex(#"(?<!\d)(\d{4})[-./](\d{2})[-./](\d{2})(?!\d)"#)
    private static let dayFirstDate = regex(#"(?<!\d)(\d{2})[-./](\d{2})[-./](\d{4})(?!\d)"#)
}

/// Patterns written in this file; a typo shows up in the first test run.
private func regex(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression {
    do {
        return try NSRegularExpression(pattern: pattern, options: options)
    } catch {
        preconditionFailure("Invalid receipt pattern \(pattern): \(error)")
    }
}

private extension DateComponents {
    /// The year, month and day alone, to compare with what the calendar made of them.
    var filtered: DateComponents { DateComponents(year: year, month: month, day: day) }
}
