import Foundation

/// The category the member chose for each merchant (an expense's title), kept on this device per
/// account. It learns from expenses the member saves or edits, never from guesses.
///
/// - Each save is a vote, and the majority of the last `historyLength` votes for a merchant wins,
///   the newest one breaking a tie. One gift from the drugstore doesn't move the merchant for good.
/// - Changing an expense's category is a correction: it clears the older votes, so the very next
///   payment there already goes to the category chosen.
struct MerchantCategoryMemory {
    static let standard = MerchantCategoryMemory(defaults: .standard)
    /// Enough for anyone's regular places; the least recently chosen go first.
    static let limit = 500
    /// How many of a merchant's latest choices are counted.
    static let historyLength = 5

    let defaults: UserDefaults

    private struct Entry: Codable {
        /// The winning category, `SpendCategory.id`.
        var categoryId: String
        var chosenAt: Date
        /// The latest choices, oldest first. Missing in entries saved before votes existed.
        var recent: [String]?
    }

    func remember(
        _ category: SpendCategory, for merchant: String?, userId: UUID, correction: Bool = false, at date: Date = Date()
    ) {
        guard let key = merchant.flatMap(Self.key(for:)) else { return }
        var entries = load(userId: userId)
        var votes = correction ? [] : entries[key].map { $0.recent ?? [$0.categoryId] } ?? []
        votes.append(category.id)
        votes = Array(votes.suffix(Self.historyLength))
        entries[key] = Entry(categoryId: Self.winner(of: votes), chosenAt: date, recent: votes)
        if entries.count > Self.limit {
            let kept = entries.sorted { $0.value.chosenAt > $1.value.chosenAt }.prefix(Self.limit)
            entries = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: Self.defaultsKey(userId))
    }

    func categoryId(for merchant: String, userId: UUID) -> String? {
        guard let key = Self.key(for: merchant) else { return nil }
        return load(userId: userId)[key]?.categoryId
    }

    /// The most common vote; of equal ones, the one chosen most recently. `votes` is oldest first.
    private static func winner(of votes: [String]) -> String {
        var counts: [String: Int] = [:]
        for vote in votes { counts[vote, default: 0] += 1 }
        let top = counts.values.max() ?? 0
        return votes.last { counts[$0] == top } ?? ""
    }

    /// The merchant's words without store numbers, so "ORLEN STACJA 123" and "Orlen Stacja 456"
    /// are one place. A name made only of numbers keeps them.
    static func key(for merchant: String) -> String? {
        let words = MerchantCategory.words(merchant)
        let named = words.filter { !$0.contains(where: \.isNumber) }
        let key = (named.isEmpty ? words : named).joined(separator: " ")
        return key.isEmpty ? nil : key
    }

    private static func defaultsKey(_ userId: UUID) -> String {
        "loam.merchantCategories.\(userId.uuidString.lowercased())"
    }

    private func load(userId: UUID) -> [String: Entry] {
        guard let data = defaults.data(forKey: Self.defaultsKey(userId)),
              let entries = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return entries
    }
}
