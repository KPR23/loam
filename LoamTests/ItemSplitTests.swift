import XCTest
@testable import Loam

final class ItemSplitTests: XCTestCase {
    let alice = UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!
    let bob = UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!
    let carol = UUID(uuidString: "CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC")!

    private var everyone: [UUID] { [alice, bob, carol] }

    private func amounts(_ shares: [SplitCalculator.Share]) -> [UUID: Int] {
        Dictionary(uniqueKeysWithValues: shares.map { ($0.userId, $0.amountMinor) })
    }

    private func split(
        _ total: Int,
        items: [ExpenseItemRecord] = [],
        unlisted: [UUID]? = nil,
        participants: [UUID]? = nil,
        paidBy: UUID? = nil
    ) -> [UUID: Int] {
        amounts(ItemSplit.shares(
            totalMinor: total, items: items, unlistedAssignees: unlisted,
            participants: participants ?? everyone, paidBy: paidBy ?? alice
        ))
    }

    func testWithoutItemsTheRemainderIsTheWholeAmountSplitEqually() {
        XCTAssertEqual(split(900), [alice: 300, bob: 300, carol: 300])
        XCTAssertEqual(split(900, participants: [alice, bob]), [alice: 450, bob: 450])
    }

    func testAnItemAssignedToOnePersonIsTheirsAlone() {
        let beer = ExpenseItemRecord(name: "Beer", amountMinor: 400, assigneeIds: [bob])
        XCTAssertEqual(split(1000, items: [beer]), [alice: 200, bob: 600, carol: 200])
    }

    func testAnItemAssignedToASubsetIsSplitEquallyAmongThem() {
        let pizza = ExpenseItemRecord(name: "Pizza", amountMinor: 600, assigneeIds: [alice, carol])
        XCTAssertEqual(split(600, items: [pizza]), [alice: 300, bob: 0, carol: 300])
    }

    func testPayingEverythingForSomeoneElseCostsThePayerNothing() {
        let all = ExpenseItemRecord(name: "Dinner", amountMinor: 1000, assigneeIds: [bob])
        XCTAssertEqual(split(1000, items: [all], participants: [alice, bob], paidBy: alice), [alice: 0, bob: 1000])
        XCTAssertEqual(split(1000, unlisted: [bob], participants: [alice, bob], paidBy: alice), [alice: 0, bob: 1000])
    }

    func testUnlistedCanBeAssignedLikeAnItem() {
        let beer = ExpenseItemRecord(name: "Beer", amountMinor: 400, assigneeIds: [bob])
        XCTAssertEqual(split(1000, items: [beer], unlisted: [alice]), [alice: 600, bob: 400, carol: 0])
    }

    func testSharesAlwaysAddUpToTheTotal() {
        let items = [
            ExpenseItemRecord(name: "A", amountMinor: 101),
            ExpenseItemRecord(name: "B", amountMinor: 203, assigneeIds: [bob, carol]),
            ExpenseItemRecord(name: "C", amountMinor: 1, assigneeIds: [carol]),
        ]
        for total in [305, 306, 1000, 9999] {
            let shares = ItemSplit.shares(totalMinor: total, items: items, unlistedAssignees: [alice, bob], participants: everyone, paidBy: bob)
            XCTAssertEqual(shares.reduce(0) { $0 + $1.amountMinor }, total, "total \(total)")
            XCTAssertTrue(shares.allSatisfy { $0.amountMinor >= 0 })
            XCTAssertEqual(shares.map(\.userId), everyone, "Everyone is listed, in order")
        }
    }

    func testRemainderCentsGoToThePayerWhenTheyShareTheItem() {
        let item = ExpenseItemRecord(name: "Tea", amountMinor: 100)
        XCTAssertEqual(split(100, items: [item], paidBy: bob), [alice: 33, bob: 34, carol: 33])
    }

    func testRemainderCentsGoToTheFirstAssigneeWhenThePayerIsNotAmongThem() {
        let item = ExpenseItemRecord(name: "Tea", amountMinor: 101, assigneeIds: [bob, carol])
        // Alice paid, but isn't sharing it, so the first of them, in the expense's order, takes the cent.
        XCTAssertEqual(split(101, items: [item], paidBy: alice), [alice: 0, bob: 51, carol: 50])
    }

    func testAssigneesOutsideTheExpenseAreIgnored() {
        let stranger = UUID()
        let item = ExpenseItemRecord(name: "Gift", amountMinor: 300, assigneeIds: [stranger])
        XCTAssertEqual(split(300, items: [item]), [alice: 100, bob: 100, carol: 100])
        let mixed = ExpenseItemRecord(name: "Gift", amountMinor: 300, assigneeIds: [stranger, bob])
        XCTAssertEqual(split(300, items: [mixed]), [alice: 0, bob: 300, carol: 0])
    }

    func testUnlistedIsTheTotalMinusTheItemsAndCanGoNegative() {
        let items = [ExpenseItemRecord(name: "A", amountMinor: 300), ExpenseItemRecord(name: "B", amountMinor: 450)]
        XCTAssertEqual(ItemSplit.unlistedMinor(totalMinor: 1000, items: items), 250)
        XCTAssertEqual(ItemSplit.unlistedMinor(totalMinor: 700, items: items), -50)
    }

    func testOrderedParticipantsPutTheCreatorFirstAndTheRestInAStableOrder() {
        XCTAssertEqual(ItemSplit.orderedParticipants(creator: bob, others: [carol, alice, bob]), [bob, alice, carol])
        XCTAssertEqual(ItemSplit.orderedParticipants(creator: alice, others: Set([carol, bob])), [alice, bob, carol])
    }

    func testSanitizedItemsTrimNamesAndTreatEveryoneAsNil() {
        let items = [
            ExpenseItemRecord(name: "  Milk ", amountMinor: 100, assigneeIds: [alice, bob, carol]),
            ExpenseItemRecord(name: "Eggs", amountMinor: 100, assigneeIds: [UUID()]),
            ExpenseItemRecord(name: "Wine", amountMinor: 100, assigneeIds: [carol, UUID()]),
        ]
        let clean = ItemSplit.sanitized(items, participants: everyone)
        XCTAssertEqual(clean.map(\.name), ["Milk", "Eggs", "Wine"])
        XCTAssertEqual(clean.map(\.assigneeIds), [nil, nil, [carol]])
    }

    // MARK: - Opening a saved expense

    func testSeedRecognisesAnEqualRemainder() {
        let seed = ItemSplit.seedUnlisted(
            totalMinor: 900, items: [],
            storedShares: [.init(userId: alice, amountMinor: 300), .init(userId: bob, amountMinor: 300), .init(userId: carol, amountMinor: 300)],
            participants: everyone, paidBy: alice
        )
        XCTAssertEqual(seed, ItemSplit.UnlistedSeed(assignees: nil, customShares: nil))
    }

    func testSeedRecoversWhoTheRemainderWasAssignedTo() {
        let beer = ExpenseItemRecord(name: "Beer", amountMinor: 400, assigneeIds: [bob])
        let stored = ItemSplit.shares(totalMinor: 1000, items: [beer], unlistedAssignees: [alice, carol], participants: everyone, paidBy: alice)
        let seed = ItemSplit.seedUnlisted(totalMinor: 1000, items: [beer], storedShares: stored, participants: everyone, paidBy: alice)
        XCTAssertEqual(seed, ItemSplit.UnlistedSeed(assignees: [alice, carol], customShares: nil))
    }

    func testSeedKeepsAPercentageSplitFromBeforeItemsAsCustomShares() {
        // 20/30/50: not an equal split of anything, so it stays as saved until someone picks people.
        let stored: [SplitCalculator.Share] = [.init(userId: alice, amountMinor: 200), .init(userId: bob, amountMinor: 300), .init(userId: carol, amountMinor: 500)]
        let seed = ItemSplit.seedUnlisted(totalMinor: 1000, items: [], storedShares: stored, participants: everyone, paidBy: alice)
        XCTAssertNil(seed.assignees)
        XCTAssertEqual(seed.customShares, [alice: 200, bob: 300, carol: 500])
    }

    func testCustomSharesScaleToANewRemainder() {
        let scaled = ItemSplit.scaledCustomShares([alice: 200, bob: 300, carol: 500], to: 2000, participants: everyone, paidBy: alice)
        XCTAssertEqual(scaled, [alice: 400, bob: 600, carol: 1000])
        let uneven = ItemSplit.scaledCustomShares([alice: 1, bob: 2], to: 100, participants: [alice, bob], paidBy: alice)
        XCTAssertEqual(uneven?.values.reduce(0, +), 100)
        XCTAssertNil(ItemSplit.scaledCustomShares([:], to: 100, participants: everyone, paidBy: alice))
    }

    func testNothingRemainingNeedsNoSeed() {
        let all = ExpenseItemRecord(name: "All", amountMinor: 600)
        let stored = ItemSplit.shares(totalMinor: 600, items: [all], unlistedAssignees: nil, participants: everyone, paidBy: alice)
        XCTAssertEqual(
            ItemSplit.seedUnlisted(totalMinor: 600, items: [all], storedShares: stored, participants: everyone, paidBy: alice),
            ItemSplit.UnlistedSeed(assignees: nil, customShares: nil)
        )
    }

    func testSeedKeepsDisagreeingSharesSoAmountsModeCanPreserveThem() {
        // 800 item for Bob with 500/500 stored shares leaves Alice 500 and Bob -300.
        let beer = ExpenseItemRecord(name: "Beer", amountMinor: 800, assigneeIds: [bob])
        let stored: [SplitCalculator.Share] = [
            .init(userId: alice, amountMinor: 500), .init(userId: bob, amountMinor: 500),
        ]
        let seed = ItemSplit.seedUnlisted(
            totalMinor: 1000, items: [beer], storedShares: stored,
            participants: [alice, bob], paidBy: alice
        )
        XCTAssertEqual(seed.customShares, [alice: 500, bob: -300])
    }
}
