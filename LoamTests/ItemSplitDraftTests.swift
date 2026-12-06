import XCTest
@testable import Loam

final class ItemSplitDraftTests: XCTestCase {
    let me = UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!
    let bob = UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!
    let carol = UUID(uuidString: "CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC")!

    private var people: [UUID] { [me, bob, carol] }

    private func draft(items: [ExpenseItemRecord] = []) -> ItemSplitDraft {
        var draft = ItemSplitDraft()
        draft.partnerIds = [bob, carol]
        draft.items = items
        return draft
    }

    private func amounts(_ shares: [SplitCalculator.Share]) -> [UUID: Int] {
        Dictionary(uniqueKeysWithValues: shares.map { ($0.userId, $0.amountMinor) })
    }

    // MARK: - Tapping people

    func testTappingAPersonOnEveryoneAssignsJustThem() {
        XCTAssertEqual(ItemSplitDraft.toggled(nil, userId: bob, participants: people), [bob])
    }

    func testTappingMorePeopleSharesItAndTappingThemAgainRemovesThem() {
        var assignees = ItemSplitDraft.toggled(nil, userId: bob, participants: people)
        assignees = ItemSplitDraft.toggled(assignees, userId: me, participants: people)
        XCTAssertEqual(assignees, [me, bob])
        assignees = ItemSplitDraft.toggled(assignees, userId: bob, participants: people)
        XCTAssertEqual(assignees, [me])
    }

    func testRemovingTheLastPersonOrPickingEveryoneIsEveryoneAgain() {
        XCTAssertNil(ItemSplitDraft.toggled([bob], userId: bob, participants: people))
        XCTAssertNil(ItemSplitDraft.toggled([me, bob], userId: carol, participants: people))
    }

    func testToggleAppliesToTheItemOrTheRemainder() {
        let milk = ExpenseItemRecord(name: "Milk", amountMinor: 300)
        var draft = draft(items: [milk])
        draft.toggleItem(milk.id, userId: carol, participants: people)
        XCTAssertEqual(draft.items.first?.assigneeIds, [carol])
        draft.assignItemToEveryone(milk.id)
        XCTAssertNil(draft.items.first?.assigneeIds)

        draft.unlistedCustomShares = [me: 1, bob: 2, carol: 3]
        draft.toggleUnlisted(userId: bob, participants: people)
        XCTAssertEqual(draft.unlistedAssignees, [bob])
        XCTAssertNil(draft.unlistedCustomShares, "Picking someone replaces a split from before items")
    }

    // MARK: - Shares

    func testNobodyElseMeansTheWholeAmountIsMine() {
        var draft = ItemSplitDraft()
        draft.items = [ExpenseItemRecord(name: "Milk", amountMinor: 300, assigneeIds: [bob])]
        let shares = draft.shares(totalMinor: 1000, myUserId: me)
        XCTAssertEqual(shares, [.init(userId: me, amountMinor: 1000)])
        XCTAssertNil(draft.savedItems(myUserId: me).first?.assigneeIds, "Nobody to assign to in a personal expense")
    }

    func testSharesFollowTheItems() {
        let beer = ExpenseItemRecord(name: "Beer", amountMinor: 400, assigneeIds: [bob])
        let draft = draft(items: [beer])
        XCTAssertEqual(amounts(draft.shares(totalMinor: 1000, myUserId: me)), [me: 200, bob: 600, carol: 200])
        XCTAssertEqual(draft.unlistedMinor(totalMinor: 1000), 600)
    }

    func testAnUnevenSplitFromBeforeItemsIsKeptUntilSomeoneIsPicked() {
        var draft = draft()
        draft.unlistedCustomShares = [me: 200, bob: 300, carol: 500]
        XCTAssertTrue(draft.keepsCustomSplit(myUserId: me))
        XCTAssertEqual(amounts(draft.shares(totalMinor: 1000, myUserId: me)), [me: 200, bob: 300, carol: 500])
        // An item comes off the top and the rest keeps its proportions.
        draft.items = [ExpenseItemRecord(name: "Gum", amountMinor: 300, assigneeIds: [me])]
        XCTAssertEqual(amounts(draft.shares(totalMinor: 1000, myUserId: me)), [me: 300 + 140, bob: 210, carol: 350])
        draft.toggleUnlisted(userId: me, participants: people)
        XCTAssertFalse(draft.keepsCustomSplit(myUserId: me))
    }

    func testACustomSplitForOtherPeopleIsIgnored() {
        var draft = draft()
        draft.unlistedCustomShares = [me: 500, bob: 500]
        XCTAssertFalse(draft.keepsCustomSplit(myUserId: me), "Carol joined after it was saved")
        XCTAssertEqual(amounts(draft.shares(totalMinor: 900, myUserId: me)), [me: 300, bob: 300, carol: 300])
    }

    // MARK: - Opening an expense

    private func expense(items: [ExpenseItemRecord], shares: [ExpenseShareRecord], total: Int = 1000) -> ExpenseRecord {
        ExpenseRecord(amountMinor: total, category: .groceries, paidBy: me, createdBy: me, shares: shares, items: items)
    }

    func testOpeningAnExpenseRestoresItsItemsAndWhoTheRemainderWentTo() {
        let beer = ExpenseItemRecord(name: "Beer", amountMinor: 400, assigneeIds: [bob])
        let stored = ItemSplit.shares(totalMinor: 1000, items: [beer], unlistedAssignees: [me, carol], participants: people, paidBy: me)
        let saved = expense(items: [beer], shares: stored.map { ExpenseShareRecord(userId: $0.userId, amountMinor: $0.amountMinor) })
        let draft = ItemSplitDraft(expense: saved, myUserId: me)
        XCTAssertEqual(draft.partnerIds, [bob, carol])
        XCTAssertEqual(draft.items, [beer])
        XCTAssertEqual(draft.unlistedAssignees, [me, carol])
        XCTAssertNil(draft.unlistedCustomShares)
        XCTAssertEqual(draft.shares(totalMinor: 1000, myUserId: me), stored, "Saving unchanged gives the same split")
    }

    func testOpeningAnOldPercentageSplitKeepsItAsSaved() {
        let saved = expense(items: [], shares: [
            ExpenseShareRecord(userId: me, amountMinor: 700), ExpenseShareRecord(userId: bob, amountMinor: 300),
        ])
        let draft = ItemSplitDraft(expense: saved, myUserId: me)
        XCTAssertEqual(draft.unlistedCustomShares, [me: 700, bob: 300])
        XCTAssertEqual(amounts(draft.shares(totalMinor: 1000, myUserId: me)), [me: 700, bob: 300])
    }

    func testOpeningAnEqualSplitHasNoCustomShares() {
        let saved = expense(items: [], shares: [
            ExpenseShareRecord(userId: me, amountMinor: 500), ExpenseShareRecord(userId: bob, amountMinor: 500),
        ])
        let draft = ItemSplitDraft(expense: saved, myUserId: me)
        XCTAssertNil(draft.unlistedCustomShares)
        XCTAssertNil(draft.unlistedAssignees)
    }

    func testSomeoneElseOpeningTheExpenseSplitsTheSameWay() {
        // Bob suggests changes: the creator still hands out cents first, so nothing shifts.
        let saved = expense(items: [], shares: [
            ExpenseShareRecord(userId: me, amountMinor: 334), ExpenseShareRecord(userId: bob, amountMinor: 333), ExpenseShareRecord(userId: carol, amountMinor: 333),
        ], total: 1000)
        let draft = ItemSplitDraft(expense: saved, myUserId: bob)
        XCTAssertNil(draft.unlistedCustomShares)
        XCTAssertEqual(amounts(draft.shares(totalMinor: 1000, myUserId: bob, creatorId: me)), [me: 334, bob: 333, carol: 333])
    }

    // MARK: - Validation

    func testItemsAboveTheTotalAreRejected() {
        let draft = draft(items: [ExpenseItemRecord(name: "A", amountMinor: 600), ExpenseItemRecord(name: "B", amountMinor: 500)])
        XCTAssertNotNil(draft.validationError(totalMinor: 1000))
        XCTAssertNil(draft.validationError(totalMinor: 1100), "Unlisted is exactly zero")
    }

    func testEmptyRowsAreDroppedAndHalfFilledOnesRejected() {
        let blank = ExpenseItemRecord(name: "  ", amountMinor: 0)
        let milk = ExpenseItemRecord(name: "Milk", amountMinor: 300)
        var draft = draft(items: [blank, milk])
        XCTAssertEqual(draft.savedItems(myUserId: me).map(\.name), ["Milk"])
        XCTAssertNil(draft.validationError(totalMinor: 1000))
        draft.items.append(ExpenseItemRecord(name: "Tea", amountMinor: 0))
        XCTAssertNotNil(draft.validationError(totalMinor: 1000), "An item without an amount")
        draft.items[2] = ExpenseItemRecord(name: "", amountMinor: 50)
        XCTAssertNotNil(draft.validationError(totalMinor: 1000), "An item without a name")
    }

    func testASplitNeedsAnAmountAndTheEditsNeedSomeoneToSplitWith() {
        XCTAssertNotNil(draft().validationError(totalMinor: 0))
        XCTAssertNil(ItemSplitDraft().validationError(totalMinor: 0))
        XCTAssertNotNil(ItemSplitDraft().validationError(totalMinor: 500, requiresPartner: true))
        XCTAssertNil(draft().validationError(totalMinor: 500, requiresPartner: true))
    }
}
