/// What Loam Free includes. The server enforces the same numbers.
enum FreePlan {
    /// With or without an account. Joining someone else's code is always free, so this never limits invitees.
    static let people = 1
    static let recurringExpenses = 2
    static let receiptScansPerMonth = 3
    static let proReceiptScansPerDay = 5

    /// Whether a Splitwise import fits the free plan: it may use the free place, and no other
    /// person without an account.
    static func allowsImport(newPeople: Int, placeholders: [SplitPartnerOption], hasFriends: Bool) -> Bool {
        placeholders.allSatisfy { $0.isFreePlaceholder == true } && newPeople <= (hasFriends ? 0 : people)
    }
}
