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

    func testLidoWaterReassignsTheRemainderWithoutChangingTheBill() {
        var lunch = draft(items: [
            ExpenseItemRecord(name: "Margherita", amountMinor: 4800, assigneeIds: [me]),
            ExpenseItemRecord(name: "Rigatoni", amountMinor: 4200, assigneeIds: [bob]),
            ExpenseItemRecord(name: "Caesar salad", amountMinor: 3600, assigneeIds: [carol]),
            ExpenseItemRecord(name: "Fries", amountMinor: 1800, assigneeIds: [me, bob]),
        ])
        XCTAssertEqual(amounts(lunch.shares(totalMinor: 16200, myUserId: me))[me], 6300)
        lunch.items.append(ExpenseItemRecord(name: "Sparkling water", amountMinor: 1200, assigneeIds: [bob, carol]))
        XCTAssertEqual(lunch.unlistedMinor(totalMinor: 16200), 600)
        XCTAssertEqual(amounts(lunch.shares(totalMinor: 16200, myUserId: me)), [me: 5900, bob: 5900, carol: 4400])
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

    func testOpeningAnOldPercentageSplitShowsItAsPercentagesOnTheRemainder() {
        let saved = expense(items: [], shares: [
            ExpenseShareRecord(userId: me, amountMinor: 700), ExpenseShareRecord(userId: bob, amountMinor: 300),
        ])
        let draft = ItemSplitDraft(expense: saved, myUserId: me)
        XCTAssertEqual(draft.mode, .items)
        XCTAssertEqual(draft.unlistedPercentages, [me: 70, bob: 30])
        XCTAssertNil(draft.unlistedCustomShares)
        XCTAssertEqual(amounts(draft.shares(totalMinor: 1000, myUserId: me)), [me: 700, bob: 300])
        XCTAssertNil(draft.validationError(totalMinor: 1000, myUserId: me))
    }

    func testOpeningAnOldExactSplitShowsItAsAmounts() {
        let saved = expense(items: [], shares: [
            ExpenseShareRecord(userId: me, amountMinor: 333), ExpenseShareRecord(userId: bob, amountMinor: 667),
        ])
        let draft = ItemSplitDraft(expense: saved, myUserId: me)
        XCTAssertEqual(draft.mode, .amounts)
        XCTAssertEqual(draft.exactAmounts, [me: 333, bob: 667])
        XCTAssertEqual(amounts(draft.shares(totalMinor: 1000, myUserId: me)), [me: 333, bob: 667])
        XCTAssertTrue(draft.savedItems(myUserId: me).isEmpty)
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

    // MARK: - Amounts and percentages

    func testAmountsModeUsesWhatWasTypedAndNeedsToAddUp() {
        var draft = draft()
        draft.setMode(.amounts, totalMinor: 1000, myUserId: me)
        XCTAssertEqual(draft.exactAmounts, [me: 334, bob: 333, carol: 333], "Starts from the split as it stands")
        draft.exactAmounts = [me: 100, bob: 200]
        XCTAssertEqual(draft.validationError(totalMinor: 1000, myUserId: me), "Enter an amount for every person.")
        draft.exactAmounts[carol] = 600
        XCTAssertEqual(draft.validationError(totalMinor: 1000, myUserId: me), "Exact shares must total the expense amount.")
        draft.exactAmounts[carol] = 700
        XCTAssertNil(draft.validationError(totalMinor: 1000, myUserId: me))
        XCTAssertEqual(amounts(draft.shares(totalMinor: 1000, myUserId: me)), [me: 100, bob: 200, carol: 700])
    }

    func testAmountsModeDoesNotSaveItems() {
        var draft = draft(items: [ExpenseItemRecord(name: "Milk", amountMinor: 300)])
        draft.setMode(.amounts, totalMinor: 1000, myUserId: me)
        XCTAssertTrue(draft.savedItems(myUserId: me).isEmpty)
        draft.setMode(.items, totalMinor: 1000, myUserId: me)
        XCTAssertEqual(draft.savedItems(myUserId: me).count, 1)
    }

    func testReopeningUnevenAmountsKeepsItemsUntilAmountsIsChosen() {
        let beer = ExpenseItemRecord(name: "Beer", amountMinor: 100)
        let saved = expense(items: [beer], shares: [
            ExpenseShareRecord(userId: me, amountMinor: 351), ExpenseShareRecord(userId: bob, amountMinor: 649),
        ])
        let draft = ItemSplitDraft(expense: saved, myUserId: me)
        XCTAssertEqual(draft.mode, .amounts)
        XCTAssertFalse(draft.clearsItemsOnSave)
        XCTAssertEqual(draft.savedItems(myUserId: me).map(\.name), ["Beer"])
    }

    func testStalePercentageEntriesAfterRemovingAPersonAreRejected() {
        var draft = draft()
        draft.partnerIds = [bob, carol]
        draft.unlistedPercentages = [me: 70, bob: 30, carol: 0]
        XCTAssertNil(draft.validationError(totalMinor: 1000, myUserId: me))
        draft.partnerIds = [bob]
        XCTAssertEqual(
            draft.validationError(totalMinor: 1000, myUserId: me),
            "Enter a percentage for every person.",
            "A leftover Carol entry must not accept a 70/30 Me/Bob split"
        )
        XCTAssertNil(draft.shares(totalMinor: 1000, myUserId: me).first { $0.amountMinor == 700 })
    }

    func testPercentagesSplitOnlyTheRemainder() {
        var draft = draft(items: [ExpenseItemRecord(name: "Beer", amountMinor: 400, assigneeIds: [bob])])
        draft.setUnlistedPercentages(true, myUserId: me)
        XCTAssertEqual(draft.unlistedPercentages?.values.reduce(0, +), 100)
        draft.unlistedPercentages = [me: 50, bob: 25, carol: 25]
        XCTAssertNil(draft.validationError(totalMinor: 1000, myUserId: me))
        // Beer 400 to Bob, then 600 split 300 / 150 / 150.
        XCTAssertEqual(amounts(draft.shares(totalMinor: 1000, myUserId: me)), [me: 300, bob: 550, carol: 150])
        draft.unlistedPercentages?[carol] = 30
        XCTAssertEqual(draft.validationError(totalMinor: 1000, myUserId: me), "Percentage shares must total 100%.")
        draft.setUnlistedPercentages(false, myUserId: me)
        XCTAssertNil(draft.unlistedPercentages)
    }

    func testTwoPeopleSplitByPercentageFillInTheOtherShare() {
        var draft = ItemSplitDraft()
        draft.partnerIds = [bob]
        draft.setUnlistedPercentages(true, myUserId: me)
        let both = [me, bob]
        draft.setUnlistedPercentage(30, for: me, among: both)
        XCTAssertEqual(draft.unlistedPercentages, [me: 30, bob: 70])
        // Editing the other side fills the first back in; nothing loops or drifts.
        draft.setUnlistedPercentage(45, for: bob, among: both)
        XCTAssertEqual(draft.unlistedPercentages, [me: 55, bob: 45])
        // An empty field is 0, and the other person gets everything.
        draft.setUnlistedPercentage(nil, for: me, among: both)
        XCTAssertEqual(draft.unlistedPercentages, [bob: 100])
        // Out of range is held to 0...100.
        draft.setUnlistedPercentage(250, for: me, among: both)
        XCTAssertEqual(draft.unlistedPercentages, [me: 100, bob: 0])
        XCTAssertNil(draft.validationError(totalMinor: 1000, myUserId: me))
    }

    func testThreePeopleKeepEachPercentageTheyType() {
        var draft = draft()
        draft.setUnlistedPercentages(true, myUserId: me)
        draft.setUnlistedPercentage(40, for: me, among: people)
        XCTAssertEqual(draft.unlistedPercentages?[me], 40)
        XCTAssertNotEqual(draft.unlistedPercentages?[bob], 60)
    }

    func testOpeningAnUnevenSplitWithItemsAndNoWholePercentagesReopensInAmounts() {
        let beer = ExpenseItemRecord(name: "Beer", amountMinor: 400, assigneeIds: [bob])
        // The 600 left is split 333 / 267, which no whole percentages give back.
        let saved = expense(items: [beer], shares: [
            ExpenseShareRecord(userId: me, amountMinor: 333), ExpenseShareRecord(userId: bob, amountMinor: 667),
        ])
        let draft = ItemSplitDraft(expense: saved, myUserId: me)
        XCTAssertEqual(draft.mode, .amounts)
        XCTAssertEqual(draft.exactAmounts, [me: 333, bob: 667])
        XCTAssertEqual(draft.items, [beer], "The items are still there when switching back")
        XCTAssertEqual(draft.savedItems(myUserId: me), [beer], "A title-only save keeps the items")
        XCTAssertEqual(amounts(draft.shares(totalMinor: 1000, myUserId: me)), [me: 333, bob: 667])
        XCTAssertNil(draft.validationError(totalMinor: 1000, myUserId: me))
    }

    func testItemChangesInASuggestionAreNoticedOnlyWhenTheyDiffer() {
        let beer = ExpenseItemRecord(name: "Beer", amountMinor: 400, assigneeIds: [bob])
        let saved = expense(items: [beer], shares: [
            ExpenseShareRecord(userId: me, amountMinor: 600), ExpenseShareRecord(userId: bob, amountMinor: 400),
        ])
        var proposal = ExpenseEditProposal(
            expenseId: saved.id, proposedBy: bob, amountMinor: 1000, category: .groceries,
            spentAt: saved.spentAt, paidBy: me, shares: saved.shares
        )
        XCTAssertFalse(EditProposalReviewCard.itemsChanged(expense: saved, proposal: proposal), "No items sent keeps them")
        proposal.items = [ExpenseItemRecord(name: "Beer", amountMinor: 400, assigneeIds: [bob])]
        XCTAssertFalse(EditProposalReviewCard.itemsChanged(expense: saved, proposal: proposal))
        proposal.items = [ExpenseItemRecord(name: "Beer", amountMinor: 500, assigneeIds: [bob])]
        XCTAssertTrue(EditProposalReviewCard.itemsChanged(expense: saved, proposal: proposal))
        proposal.items = []
        XCTAssertTrue(EditProposalReviewCard.itemsChanged(expense: saved, proposal: proposal))
        proposal.items = nil
        proposal.amountMinor = 1200
        XCTAssertTrue(
            EditProposalReviewCard.itemsChanged(expense: saved, proposal: proposal),
            "An older client changing the amount clears items"
        )
    }

    func testAnOlderClientsSuggestionThatChangesTheAmountAlsoRemovesItems() {
        let beer = ExpenseItemRecord(name: "Beer", amountMinor: 400, assigneeIds: [bob])
        let saved = expense(items: [beer], shares: [
            ExpenseShareRecord(userId: me, amountMinor: 600), ExpenseShareRecord(userId: bob, amountMinor: 400),
        ])
        let proposal = ExpenseEditProposal(
            expenseId: saved.id, proposedBy: bob, amountMinor: 1200, category: .groceries,
            spentAt: saved.spentAt, paidBy: me, shares: [
                ExpenseShareRecord(userId: me, amountMinor: 700), ExpenseShareRecord(userId: bob, amountMinor: 500),
            ]
        )
        XCTAssertTrue(EditProposalReviewCard.itemsChanged(expense: saved, proposal: proposal))
    }

    func testARetriedSaveWithNewServerItemIdsHasTheSameContent() {
        let first = ExpenseItemRecord(name: "Beer", amountMinor: 400, assigneeIds: [bob])
        let retried = ExpenseItemRecord(name: "Beer", amountMinor: 400, assigneeIds: [bob])
        let shares = [ExpenseShareRecord(userId: me, amountMinor: 600), ExpenseShareRecord(userId: bob, amountMinor: 400)]
        var a = expense(items: [first], shares: shares)
        var b = expense(items: [retried], shares: shares)
        b.id = a.id
        a.createdAt = b.createdAt
        XCTAssertNotEqual(first.id, retried.id)
        XCTAssertTrue(a.hasSameContent(as: b))
        b.items[0].amountMinor = 500
        XCTAssertFalse(a.hasSameContent(as: b))
    }
}
