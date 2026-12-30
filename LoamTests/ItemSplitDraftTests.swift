import XCTest
@testable import Loam

final class ItemSplitDraftTests: XCTestCase {
    let me = TestUser.alice
    let bob = TestUser.bob
    let carol = TestUser.carol

    private var people: [UUID] { [me, bob, carol] }

    private func draft(items: [ExpenseItemRecord] = []) -> ItemSplitDraft {
        var draft = ItemSplitDraft()
        draft.partnerIds = [bob, carol]
        draft.items = items
        if !items.isEmpty { draft.mode = .items }
        return draft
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

    func testTappingSomeoneAfterAPersonLeftPicksJustThem() {
        // Alice and Bob had it; once Carol leaves, they are everyone and the chips say so.
        XCTAssertEqual(ItemSplitDraft.toggled([me, bob], userId: bob, participants: [me, bob]), [bob])
    }

    func testToggleAppliesToTheItemOrTheRemainder() {
        let milk = ExpenseItemRecord(name: "Milk", amountMinor: 300)
        var draft = draft(items: [milk])
        draft.toggleItem(milk.id, userId: carol, participants: people)
        XCTAssertEqual(draft.items.first?.assigneeIds, [carol])
        draft.assignItemToEveryone(milk.id)
        XCTAssertNil(draft.items.first?.assigneeIds)

        draft.toggleUnlisted(userId: bob, participants: people)
        XCTAssertEqual(draft.unlistedAssignees, [bob])
    }

    // MARK: - Who paid

    func testRemovingWhoeverPaidMakesItMe() {
        var draft = draft()
        draft.paidBy = bob
        draft.partnerIds.remove(carol)
        XCTAssertEqual(draft.payer(myUserId: me), bob, "Someone else leaving changes nothing")
        draft.partnerIds.remove(bob)
        XCTAssertEqual(draft.payer(myUserId: me), me)
    }

    func testAPayerWithoutAShareIsKept() {
        var draft = draft()
        let dan = UUID()
        draft.paidBy = dan
        draft.partnerIds.remove(bob)
        XCTAssertEqual(draft.payer(myUserId: me), dan)
    }

    // MARK: - Shares

    func testNobodyElseMeansTheWholeAmountIsMine() {
        var draft = ItemSplitDraft()
        draft.items = [ExpenseItemRecord(name: "Milk", amountMinor: 300, assigneeIds: [bob])]
        let shares = draft.shares(totalMinor: 1000, myUserId: me)
        XCTAssertEqual(shares, [.init(userId: me, amountMinor: 1000)])
        XCTAssertNil(draft.savedItems(myUserId: me).first?.assigneeIds, "Nobody to assign to in a personal expense")
    }

    func testItemsOfAnExpenseThatIsOnlyMineAreSavedAndWaitForPeople() {
        var draft = ItemSplitDraft()
        let receipt = ExpenseItemRecord(name: "Soup", amountMinor: 1500)
        draft.items = [receipt]
        draft.mode = .items

        XCTAssertFalse(draft.soloItemsNeedFixing(totalMinor: 2000))
        XCTAssertEqual(draft.savedItems(myUserId: me).map(\.name), ["Soup"])

        draft.partnerIds = [bob]
        XCTAssertEqual(draft.mode, .items)
        XCTAssertEqual(draft.savedItems(myUserId: me).map(\.name), ["Soup"])
    }

    func testItemsThatStopASoloExpenseFromSavingNeedFixing() {
        var draft = ItemSplitDraft()
        draft.items = [ExpenseItemRecord(name: "Soup", amountMinor: 1500)]

        XCTAssertTrue(draft.soloItemsNeedFixing(totalMinor: 1000))
        // No amount typed yet isn't the items' fault.
        XCTAssertFalse(draft.soloItemsNeedFixing(totalMinor: 0))

        draft.partnerIds = [bob]
        XCTAssertFalse(draft.soloItemsNeedFixing(totalMinor: 1000))
    }

    func testSharesFollowTheItems() {
        let beer = ExpenseItemRecord(name: "Beer", amountMinor: 400, assigneeIds: [bob])
        let draft = draft(items: [beer])
        XCTAssertEqual(amounts(draft.shares(totalMinor: 1000, myUserId: me)), [me: 200, bob: 600, carol: 200])
        XCTAssertEqual(draft.unlistedMinor(totalMinor: 1000), 600)
    }

    func testAnEqualSplitCanLeavePeopleOutButNotEveryone() {
        var draft = draft()
        XCTAssertEqual(draft.mode, .equal, "A new split is equal")
        draft.toggleEqual(userId: me, participants: people)
        XCTAssertEqual(amounts(draft.shares(totalMinor: 1000, myUserId: me)), [me: 0, bob: 500, carol: 500])
        draft.toggleEqual(userId: carol, participants: people)
        draft.toggleEqual(userId: bob, participants: people)
        XCTAssertEqual(draft.equalSharers(among: people), [bob], "The last person stays")
        draft.toggleEqual(userId: me, participants: people)
        draft.toggleEqual(userId: carol, participants: people)
        XCTAssertEqual(draft.equalSharers(among: people), people)
    }

    func testPeopleAddedAfterLeavingSomeoneOutShareAnEqualSplit() {
        let dave = UUID()
        var draft = draft()
        draft.toggleEqual(userId: carol, participants: people)
        draft.partnerIds = [bob, carol, dave]
        XCTAssertEqual(amounts(draft.shares(totalMinor: 900, myUserId: me)), [me: 300, bob: 300, carol: 0, dave: 300])
        draft.partnerIds = [bob]
        draft.partnerIds = [bob, carol]
        XCTAssertEqual(amounts(draft.shares(totalMinor: 900, myUserId: me)), [me: 300, bob: 300, carol: 300], "Added back, Carol is in again")
    }

    func testWhoHasTheRestAndWhoSharesEquallyAreSeparate() {
        var draft = draft(items: [ExpenseItemRecord(name: "Beer", amountMinor: 600)])
        draft.toggleUnlisted(userId: bob, participants: people)
        draft.setMode(.equal, totalMinor: 900, myUserId: me)
        XCTAssertEqual(amounts(draft.shares(totalMinor: 900, myUserId: me)), [me: 300, bob: 300, carol: 300])
        draft.setMode(.items, totalMinor: 900, myUserId: me)
        XCTAssertEqual(amounts(draft.shares(totalMinor: 900, myUserId: me)), [me: 200, bob: 500, carol: 200])
        draft.removeItems(atOffsets: IndexSet(integer: 0))
        XCTAssertEqual(amounts(draft.shares(totalMinor: 900, myUserId: me)), [me: 300, bob: 300, carol: 300], "No rest left to be Bob's")
    }

    func testLookingAtOtherModesKeepsWhatWasTyped() {
        var draft = draft()
        draft.setMode(.amounts, totalMinor: 1000, myUserId: me)
        draft.exactAmounts = [me: 123, bob: 333, carol: 544]
        for mode in [ItemSplitDraft.Mode.percentages, .equal, .items, .amounts] {
            draft.setMode(mode, totalMinor: 1000, myUserId: me)
        }
        XCTAssertEqual(draft.exactAmounts, [me: 123, bob: 333, carol: 544])
        draft.setMode(.equal, totalMinor: 1000, myUserId: me)
        draft.toggleEqual(userId: me, participants: people)
        draft.setMode(.amounts, totalMinor: 1000, myUserId: me)
        XCTAssertEqual(draft.exactAmounts, [me: 0, bob: 500, carol: 500], "Changed since, so it starts from the new split")
        draft.setMode(.equal, totalMinor: 1000, myUserId: me)
        draft.setMode(.amounts, totalMinor: 2000, myUserId: me)
        XCTAssertEqual(draft.exactAmounts, [me: 0, bob: 1000, carol: 1000], "A new total starts over too")
    }

    func testAnEqualSplitIgnoresItems() {
        var draft = draft(items: [ExpenseItemRecord(name: "Beer", amountMinor: 400, assigneeIds: [bob])])
        draft.setMode(.equal, totalMinor: 900, myUserId: me)
        XCTAssertEqual(amounts(draft.shares(totalMinor: 900, myUserId: me)), [me: 300, bob: 300, carol: 300])
    }

    func testItemsListedBeforeAddingPeopleStayTheWayToSplit() {
        var draft = ItemSplitDraft()
        let id = draft.addItem()
        XCTAssertEqual(draft.items.map(\.id), [id])
        draft.items[0] = ExpenseItemRecord(id: id, name: "Beer", amountMinor: 400)
        draft.partnerIds = [bob]
        XCTAssertEqual(draft.mode, .items)
        XCTAssertEqual(draft.savedItems(myUserId: me).map(\.name), ["Beer"])

        draft.partnerIds = []
        draft.removeItems(atOffsets: IndexSet(integer: 0))
        XCTAssertEqual(draft.mode, .equal, "With no items left there is nothing to split by")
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
        XCTAssertEqual(draft.mode, .items)
        XCTAssertEqual(draft.shares(totalMinor: 1000, myUserId: me), stored, "Saving unchanged gives the same split")
    }

    func testOpeningAPercentageSplitShowsItAsPercentages() {
        let saved = expense(items: [], shares: [
            ExpenseShareRecord(userId: me, amountMinor: 700), ExpenseShareRecord(userId: bob, amountMinor: 300),
        ])
        let draft = ItemSplitDraft(expense: saved, myUserId: me)
        XCTAssertEqual(draft.mode, .percentages)
        XCTAssertEqual(draft.percentages, [me: 70, bob: 30])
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

    func testOpeningAnEqualSplitShowsItAsEqual() {
        let saved = expense(items: [], shares: [
            ExpenseShareRecord(userId: me, amountMinor: 500), ExpenseShareRecord(userId: bob, amountMinor: 500),
        ])
        let draft = ItemSplitDraft(expense: saved, myUserId: me)
        XCTAssertEqual(draft.mode, .equal)
        XCTAssertTrue(draft.leftOutOfEqual.isEmpty)
    }

    func testOpeningASplitThatLeftSomeoneOutShowsWhoSharesIt() {
        let saved = expense(items: [], shares: [
            ExpenseShareRecord(userId: me, amountMinor: 0), ExpenseShareRecord(userId: bob, amountMinor: 1000),
        ])
        let draft = ItemSplitDraft(expense: saved, myUserId: me)
        XCTAssertEqual(draft.mode, .equal)
        XCTAssertEqual(draft.leftOutOfEqual, [me])
        XCTAssertEqual(amounts(draft.shares(totalMinor: 1000, myUserId: me)), [me: 0, bob: 1000])
    }

    func testSomeoneElseOpeningTheExpenseSplitsTheSameWay() {
        // Bob suggests changes: the creator still hands out cents first, so nothing shifts.
        let saved = expense(items: [], shares: [
            ExpenseShareRecord(userId: me, amountMinor: 334), ExpenseShareRecord(userId: bob, amountMinor: 333), ExpenseShareRecord(userId: carol, amountMinor: 333),
        ], total: 1000)
        let draft = ItemSplitDraft(expense: saved, myUserId: bob)
        XCTAssertEqual(draft.mode, .equal)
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

    func testOnlyItemsModeSavesItemsAndTheOthersWarn() {
        for mode in [ItemSplitDraft.Mode.equal, .percentages, .amounts] {
            var draft = draft(items: [ExpenseItemRecord(name: "Milk", amountMinor: 300)])
            XCTAssertFalse(draft.losesItemsOnSave)
            draft.setMode(mode, totalMinor: 1000, myUserId: me)
            XCTAssertTrue(draft.savedItems(myUserId: me).isEmpty)
            XCTAssertTrue(draft.losesItemsOnSave)
            draft.setMode(.items, totalMinor: 1000, myUserId: me)
            XCTAssertEqual(draft.savedItems(myUserId: me).count, 1)
            XCTAssertFalse(draft.losesItemsOnSave)
        }
    }

    func testDroppedItemsDontHaveToBeValid() {
        var draft = draft(items: [ExpenseItemRecord(name: "", amountMinor: 5000)])
        draft.setMode(.equal, totalMinor: 1000, myUserId: me)
        XCTAssertNil(draft.validationError(totalMinor: 1000, myUserId: me))
    }

    func testReopeningUnevenAmountsKeepsItemsUntilAmountsIsChosen() {
        let beer = ExpenseItemRecord(name: "Beer", amountMinor: 100)
        let saved = expense(items: [beer], shares: [
            ExpenseShareRecord(userId: me, amountMinor: 351), ExpenseShareRecord(userId: bob, amountMinor: 649),
        ])
        var draft = ItemSplitDraft(expense: saved, myUserId: me)
        XCTAssertEqual(draft.mode, .amounts)
        XCTAssertFalse(draft.losesItemsOnSave)
        XCTAssertEqual(draft.savedItems(myUserId: me).map(\.name), ["Beer"])
        // Looking at the items and coming back leaves the expense as it was saved.
        draft.setMode(.items, totalMinor: 1000, myUserId: me)
        draft.setMode(.amounts, totalMinor: 1000, myUserId: me)
        XCTAssertEqual(draft.exactAmounts, [me: 351, bob: 649])
        XCTAssertEqual(draft.savedItems(myUserId: me).map(\.name), ["Beer"])
        draft.setMode(.equal, totalMinor: 1000, myUserId: me)
        XCTAssertTrue(draft.losesItemsOnSave)
    }

    func testKeptItemsAboveANewTotalAreRejectedInAmountsMode() {
        var draft = draft(items: [ExpenseItemRecord(name: "Beer", amountMinor: 400)])
        draft.mode = .amounts
        draft.exactAmounts = [me: 100, bob: 100, carol: 100]
        XCTAssertEqual(draft.validationError(totalMinor: 300, myUserId: me), "The items add up to more than the expense total.")
        draft.clearsItemsOnSave = true
        XCTAssertNil(draft.validationError(totalMinor: 300, myUserId: me), "Dropped items don't have to fit")
    }

    func testPercentagesFollowThePeopleInTheExpense() {
        var draft = draft()
        draft.mode = .percentages
        draft.percentages = [me: 40, bob: 30, carol: 30]
        draft.partnerIds = [bob]
        XCTAssertEqual(draft.validationError(totalMinor: 1000, myUserId: me), "Percentage shares must total 100%.")
        draft.setPercentage(40, for: me, among: [me, bob])
        XCTAssertNil(draft.validationError(totalMinor: 1000, myUserId: me), "Carol's leftover entry doesn't count")
        XCTAssertEqual(amounts(draft.shares(totalMinor: 1000, myUserId: me)), [me: 400, bob: 600])
        draft.partnerIds = [bob, UUID()]
        XCTAssertEqual(draft.validationError(totalMinor: 1000, myUserId: me), "Enter a percentage for every person.")
    }

    func testPercentagesSplitTheWholeAmount() {
        var draft = draft()
        draft.setMode(.percentages, totalMinor: 1000, myUserId: me)
        XCTAssertEqual(draft.percentages.values.reduce(0, +), 100)
        draft.percentages = [me: 50, bob: 25, carol: 25]
        XCTAssertNil(draft.validationError(totalMinor: 1000, myUserId: me))
        XCTAssertEqual(amounts(draft.shares(totalMinor: 1000, myUserId: me)), [me: 500, bob: 250, carol: 250])
        draft.percentages[carol] = 30
        XCTAssertEqual(draft.validationError(totalMinor: 1000, myUserId: me), "Percentage shares must total 100%.")
    }

    func testPercentagesStartFromTheSplitAsItStands() {
        var draft = draft()
        draft.mode = .amounts
        draft.exactAmounts = [me: 100, bob: 200, carol: 700]
        draft.setMode(.percentages, totalMinor: 1000, myUserId: me)
        XCTAssertEqual(draft.percentages, [me: 10, bob: 20, carol: 70])

        draft.setMode(.amounts, totalMinor: 1000, myUserId: me)
        draft.exactAmounts = [me: 0, bob: 333, carol: 667]
        draft.setMode(.percentages, totalMinor: 1000, myUserId: me)
        XCTAssertEqual(draft.percentages, [me: 0, bob: 34, carol: 66], "The latest amounts win, as close as whole percentages get")
    }

    func testPercentagesStartEqualWithoutAnAmount() {
        var draft = draft()
        draft.setMode(.percentages, totalMinor: 0, myUserId: me)
        XCTAssertEqual(draft.percentages, [me: 34, bob: 33, carol: 33])
    }

    func testTheLeftoverPercentGoesToWhoeverPaid() {
        var draft = draft()
        draft.paidBy = carol
        draft.setMode(.percentages, totalMinor: 1000, myUserId: me)
        XCTAssertEqual(draft.percentages, [me: 33, bob: 33, carol: 34])
    }

    func testTwoPeopleSplitByPercentageFillInTheOtherShare() {
        var draft = ItemSplitDraft()
        draft.partnerIds = [bob]
        draft.setMode(.percentages, totalMinor: 1000, myUserId: me)
        let both = [me, bob]
        draft.setPercentage(30, for: me, among: both)
        XCTAssertEqual(draft.percentages, [me: 30, bob: 70])
        // Editing the other side fills the first back in; nothing loops or drifts.
        draft.setPercentage(45, for: bob, among: both)
        XCTAssertEqual(draft.percentages, [me: 55, bob: 45])
        // An empty field is 0, and the other person gets everything.
        draft.setPercentage(nil, for: me, among: both)
        XCTAssertEqual(draft.percentages, [bob: 100])
        // Out of range is held to 0...100.
        draft.setPercentage(250, for: me, among: both)
        XCTAssertEqual(draft.percentages, [me: 100, bob: 0])
        XCTAssertNil(draft.validationError(totalMinor: 1000, myUserId: me))
    }

    func testThreePeopleKeepEachPercentageTheyType() {
        var draft = draft()
        draft.setMode(.percentages, totalMinor: 1000, myUserId: me)
        draft.setPercentage(40, for: me, among: people)
        XCTAssertEqual(draft.percentages, [me: 40, bob: 33, carol: 33])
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

    func testItemsCoveringEverythingThatDisagreeWithTheSharesReopenInAmounts() {
        let beer = ExpenseItemRecord(name: "Beer", amountMinor: 1000, assigneeIds: [bob])
        let saved = expense(items: [beer], shares: [
            ExpenseShareRecord(userId: me, amountMinor: 400), ExpenseShareRecord(userId: bob, amountMinor: 600),
        ])
        let draft = ItemSplitDraft(expense: saved, myUserId: me)
        XCTAssertEqual(draft.mode, .amounts)
        XCTAssertEqual(amounts(draft.shares(totalMinor: 1000, myUserId: me)), [me: 400, bob: 600], "The saved balances stay")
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

    func testShortNamesTellPeopleWithTheSameFirstNameApart() {
        let people = ["Anna Kowalska", "anna Nowak", "Philip", "Julia van Dijk"].map { ItemParticipant(userId: UUID(), name: $0) }
        let names = ItemParticipant.shortNames(of: people)
        XCTAssertEqual(people.map { names[$0.userId] }, ["Anna K.", "anna N.", "Philip", "Julia"])
    }

    func testShortNamesTakeMoreOfTheLastNameWhenItsInitialIsSharedToo() {
        let people = ["Anna Kowalska", "Anna Klein", "Anna Kowal", "Anna"].map { ItemParticipant(userId: UUID(), name: $0) }
        let names = ItemParticipant.shortNames(of: people)
        XCTAssertEqual(people.map { names[$0.userId] }, ["Anna Kowals.", "Anna Kl.", "Anna Kowal", "Anna"])
    }
}
