#if ASK_LOAM
import Foundation

/// The words of a question, and which of them have been understood so far.
struct SpendingQuestionWords {
    struct Word: Equatable {
        var original: String
        var normalized: String
        var isAfterComma = false
        /// Set for a date written in digits, "15.12.2025".
        var date: SpendingWrittenDate?
    }

    private(set) var words: [Word] = []
    private var used: Set<Int> = []

    /// Stands for a dash, which can join the ends of a range.
    static let dash = "~"

    init(_ text: String) {
        let datePattern = #"(?<![\d.,/-])(\d{4}-\d{1,2}-\d{1,2}|\d{1,2}[./-]\d{1,2}[./-](?:\d{4}|\d{2})|\d{1,2}[./]\d{1,2})(?![\d/-]|[.,]\d)"#
        var rest = Substring(text)
        while let range = rest.range(of: datePattern, options: .regularExpression) {
            addWords(rest[..<range.lowerBound])
            let written = String(rest[range])
            if let date = SpendingWrittenDate(written) {
                words.append(Word(original: written, normalized: written, date: date))
            } else {
                addWords(rest[range])
            }
            rest = rest[range.upperBound...]
        }
        addWords(rest)
    }

    /// Marks a word that comes right after a comma while the text is split into words.
    private static let comma: Character = "\u{1F}"

    private mutating func addWords(_ text: Substring) {
        // "December '25"
        let text = text.replacingOccurrences(of: #"(?<!\S)['’‘](\d{2})(?!\d)"#, with: "20$1", options: .regularExpression)
            .replacingOccurrences(of: #"\s*,\s+"#, with: " \(Self.comma)", options: .regularExpression)
        for part in text.replacingOccurrences(of: "[-–—]", with: " \(Self.dash) ", options: .regularExpression)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber && String($0) != Self.dash && $0 != Self.comma }) {
            let word = part.filter { $0 != Self.comma }
            guard !word.isEmpty else { continue }
            words.append(Word(original: word, normalized: SpendingWords.normalized(word), isAfterComma: part.first == Self.comma))
        }
        for index in words.indices where words[index].normalized == Self.dash { used.insert(index) }
    }

    func isUsed(_ index: Int) -> Bool { used.contains(index) }

    mutating func use(_ range: Range<Int>) { used.formUnion(range) }

    mutating func use(_ indices: Set<Int>) { used.formUnion(indices) }

    mutating func release(_ indices: Set<Int>) { used.subtract(indices) }

    func original(_ range: Range<Int>) -> String { words[range].map(\.original).joined(separator: " ") }

    // MARK: Phrases

    /// Whether `phrase` starts at `index`, whatever has been used already. In a phrase words are separated by
    /// spaces, "|" separates alternatives for one word and a trailing "*" allows any ending.
    func length(of phrase: String, at index: Int) -> Int? {
        let slots = phrase.split(separator: " ")
        guard index + slots.count <= words.count else { return nil }
        for (offset, slot) in slots.enumerated() {
            let word = words[index + offset].normalized
            let fits = slot.split(separator: "|").contains { option in
                option.hasSuffix("*") ? word.hasPrefix(option.dropLast()) : word == option
            }
            guard fits else { return nil }
        }
        return slots.count
    }

    func matches(_ phrases: [String], at index: Int) -> Bool { phrases.contains { length(of: $0, at: index) != nil } }

    func contains(_ phrases: [String]) -> Bool { words.indices.contains { matches(phrases, at: $0) } }

    func startsWith(_ phrases: [String]) -> Bool { matches(phrases, at: 0) }

    private func firstUnused(_ phrase: String) -> Range<Int>? {
        for index in words.indices {
            if let length = length(of: phrase, at: index), !(index..<index + length).contains(where: isUsed) { return index..<index + length }
        }
        return nil
    }

    /// Uses the first of `phrases` found among unused words.
    mutating func take(_ phrases: [String]) -> Range<Int>? {
        for phrase in phrases {
            if let range = firstUnused(phrase) {
                use(range)
                return range
            }
        }
        return nil
    }

    /// Uses all of `phrases`, or none when one is missing.
    mutating func takeAll(_ phrases: [String]) -> Bool {
        let before = used
        for phrase in phrases where take([phrase]) == nil {
            used = before
            return false
        }
        return true
    }

    func hasUnused(_ phrases: [String]) -> Bool {
        phrases.contains { firstUnused($0) != nil }
    }

    var hasUnusedNumber: Bool {
        words.indices.contains { !isUsed($0) && (words[$0].date != nil || Int(words[$0].normalized) != nil) }
    }

    func endsWithUnused(_ phrase: String) -> Bool {
        let start = words.count - phrase.split(separator: " ").count
        return start >= 0 && length(of: phrase, at: start) != nil && !(start..<words.count).contains(where: isUsed)
    }

    func hasUnusedWord(after word: String) -> Bool {
        words.indices.contains { index in
            words[index].normalized == word && index + 1 < words.count && !isUsed(index + 1)
                && !SpendingQuestionParser.plainWords.contains(words[index + 1].normalized)
        }
    }

    /// Where a name stands among unused words, whatever its ending. `introduced` wants "na" or "on" before it, except at `places`.
    func find(_ name: [String], introduced: Bool, or places: Set<Int> = []) -> Range<Int>? {
        guard name.count <= words.count else { return nil }
        for start in 0...(words.count - name.count) {
            let range = start..<start + name.count
            guard !range.contains(where: isUsed), zip(words[range], name).allSatisfy({ SpendingWords.isSame($0.normalized, $1) }) else { continue }
            // "Other" and "This" are categories only when nothing else explains them.
            if introduced, !places.contains(start) {
                guard start > 0, ["na", "on", "for", "kategorii", "kategoria", "category"].contains(words[start - 1].normalized) else { continue }
            }
            return range
        }
        return nil
    }

    /// "top 3", "5 największych". The number goes away, so "top 3 expenses" reads as "top expenses".
    mutating func takeLimit() -> Int? {
        let numbers = ["trzy": 3, "piec": 5, "dziesiec": 10, "three": 3, "five": 5, "ten": 10]
        for index in words.indices {
            guard let number = Int(words[index].normalized) ?? numbers[words[index].normalized], (1...10).contains(number) else { continue }
            let superlatives = ["top", "najwieksz*|najdrozsz*|najwyzsz*|biggest|largest|highest", "most expensive"]
            if index > 0 && matches(superlatives, at: index - 1) || matches(superlatives, at: index + 1) {
                words.remove(at: index)
                // Only dashes are used this early; they have moved along.
                used = Set(words.indices.filter { words[$0].normalized == Self.dash })
                return number
            }
        }
        return nil
    }
}

/// A date in digits, with or without its year.
struct SpendingWrittenDate: Equatable {
    var year: Int?
    var month: Int
    var day: Int

    init?(_ text: String) {
        let parts = text.split(whereSeparator: { "./-".contains($0) }).compactMap { Int($0) }
        guard parts.count >= 2 else { return nil }
        if parts.count == 3, parts[0] > 31 {
            (year, month, day) = (parts[0], parts[1], parts[2])
        } else {
            // "12/15/2025" can only be American; "05/06/2025" is where the iPhone's region says so.
            let monthFirst = text.contains("/") && (parts[1] > 12 || (parts[0] <= 12 && Locale.current.region == .unitedStates))
            (month, day) = monthFirst ? (parts[0], parts[1]) : (parts[1], parts[0])
            year = parts.count == 3 ? (parts[2] < 100 ? 2000 + parts[2] : parts[2]) : nil
        }
        guard (1...12).contains(month), (1...31).contains(day), year.map({ (1990...2100).contains($0) }) ?? true else { return nil }
    }
}
#endif
