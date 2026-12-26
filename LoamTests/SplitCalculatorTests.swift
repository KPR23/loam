import XCTest
@testable import Loam

final class SplitCalculatorTests: XCTestCase {
    let alice = UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!
    let bob = UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!
    let carol = UUID(uuidString: "CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC")!

    func testEqualSplitEven() {
        let shares = SplitCalculator.equal(totalMinor: 1000, participants: [alice, bob], paidByUserId: alice)
        XCTAssertTrue(sharesSumEqualsTotal(shares, totalMinor: 1000))
        XCTAssertEqual(shares.first { $0.userId == alice }?.amountMinor, 500)
        XCTAssertEqual(shares.first { $0.userId == bob }?.amountMinor, 500)
    }

    func testEqualSplitRemainderGoesToPayer() {
        let shares = SplitCalculator.equal(totalMinor: 1001, participants: [alice, bob], paidByUserId: alice)
        XCTAssertTrue(sharesSumEqualsTotal(shares, totalMinor: 1001))
        let aliceShare = shares.first { $0.userId == alice }!.amountMinor
        let bobShare = shares.first { $0.userId == bob }!.amountMinor
        XCTAssertEqual(aliceShare + bobShare, 1001)
        XCTAssertEqual(abs(aliceShare - bobShare), 1)
        XCTAssertEqual(aliceShare, 501) // remainder to payer
    }

    func testThreeWayRemainderToPayer() {
        let shares = SplitCalculator.equal(
            totalMinor: 100,
            participants: [alice, bob, carol],
            paidByUserId: bob
        )
        XCTAssertTrue(sharesSumEqualsTotal(shares, totalMinor: 100))
        XCTAssertEqual(shares.first { $0.userId == bob }?.amountMinor, 34) // 33+33+34
    }

    func testPersonalExpenseIsOneFullShare() {
        let shares = SplitCalculator.personal(totalMinor: 2500, userId: alice)
        XCTAssertEqual(shares.count, 1)
        XCTAssertEqual(shares[0].amountMinor, 2500)
    }

    func testTwoPersonExactSplit() {
        let shares = SplitCalculator.twoPersonSplit(
            totalMinor: 999,
            mode: .exactAmount,
            myUserId: alice,
            partnerUserId: bob,
            paidByUserId: alice,
            myExactAmountMinor: 400
        )
        XCTAssertTrue(sharesSumEqualsTotal(shares, totalMinor: 999))
        XCTAssertEqual(shares.first { $0.userId == alice }?.amountMinor, 400)
        XCTAssertEqual(shares.first { $0.userId == bob }?.amountMinor, 599)
    }

    func testMultiPersonPercentageSplitGivesMineAndSplitsRemainder() {
        let shares = SplitCalculator.split(
            totalMinor: 1000,
            mode: .percentage,
            myUserId: alice,
            partnerUserIds: [bob, carol],
            paidByUserId: bob,
            myPercentage: 40
        )

        XCTAssertTrue(sharesSumEqualsTotal(shares, totalMinor: 1000))
        XCTAssertEqual(shares.first { $0.userId == alice }?.amountMinor, 400)
        XCTAssertEqual(shares.first { $0.userId == bob }?.amountMinor, 300)
        XCTAssertEqual(shares.first { $0.userId == carol }?.amountMinor, 300)
    }

    func testMultiPersonExactSplitGivesMineAndSplitsRemainder() {
        let shares = SplitCalculator.split(
            totalMinor: 1001,
            mode: .exactAmount,
            myUserId: alice,
            partnerUserIds: [bob, carol],
            paidByUserId: bob,
            myExactAmountMinor: 401
        )

        XCTAssertTrue(sharesSumEqualsTotal(shares, totalMinor: 1001))
        XCTAssertEqual(shares.first { $0.userId == alice }?.amountMinor, 401)
        XCTAssertEqual(shares.first { $0.userId == bob }?.amountMinor, 300)
        XCTAssertEqual(shares.first { $0.userId == carol }?.amountMinor, 300)
    }

    func testMultiPersonPercentageSplitUsesEveryParticipantInput() {
        let shares = SplitCalculator.split(
            totalMinor: 1000,
            mode: .percentage,
            myUserId: alice,
            partnerUserIds: [bob, carol],
            paidByUserId: alice,
            participantPercentages: [alice: 20, bob: 30, carol: 50]
        )

        XCTAssertEqual(shares.first { $0.userId == alice }?.amountMinor, 200)
        XCTAssertEqual(shares.first { $0.userId == bob }?.amountMinor, 300)
        XCTAssertEqual(shares.first { $0.userId == carol }?.amountMinor, 500)
        XCTAssertTrue(sharesSumEqualsTotal(shares, totalMinor: 1000))
    }

    func testMultiPersonExactSplitUsesEveryParticipantInput() {
        let shares = SplitCalculator.split(
            totalMinor: 1001,
            mode: .exactAmount,
            myUserId: alice,
            partnerUserIds: [bob, carol],
            paidByUserId: bob,
            participantExactAmountMinors: [alice: 101, bob: 400, carol: 500]
        )

        XCTAssertEqual(shares.first { $0.userId == alice }?.amountMinor, 101)
        XCTAssertEqual(shares.first { $0.userId == bob }?.amountMinor, 400)
        XCTAssertEqual(shares.first { $0.userId == carol }?.amountMinor, 500)
        XCTAssertTrue(sharesSumEqualsTotal(shares, totalMinor: 1001))
    }

    func testPayingEverythingForSomeoneElseIsValid() {
        let shares = SplitCalculator.split(
            totalMinor: 1000,
            mode: .percentage,
            myUserId: alice,
            partnerUserIds: [bob],
            paidByUserId: alice,
            participantPercentages: [alice: 0, bob: 100]
        )
        XCTAssertEqual(shares.first { $0.userId == alice }?.amountMinor, 0)
        XCTAssertEqual(shares.first { $0.userId == bob }?.amountMinor, 1000)
    }

    func testZeroPercentPayerNeverReceivesRemainder() {
        let shares = SplitCalculator.percentage(
            totalMinor: 1001,
            userPercentages: [(alice, 0), (bob, 50), (carol, 50)],
            paidByUserId: alice
        )
        XCTAssertTrue(sharesSumEqualsTotal(shares, totalMinor: 1001))
        XCTAssertEqual(shares.first { $0.userId == alice }?.amountMinor, 0)
    }

    func testRemainderGoesToFirstParticipantWhenPayerIsNotSplitting() {
        let shares = SplitCalculator.equal(totalMinor: 101, participants: [alice, bob], paidByUserId: carol)
        XCTAssertTrue(sharesSumEqualsTotal(shares, totalMinor: 101))
        XCTAssertEqual(shares.map(\.amountMinor).sorted(), [50, 51])
    }

    func testEqualSplitCountsDuplicateParticipantsOnce() {
        let shares = SplitCalculator.equal(totalMinor: 1000, participants: [alice, bob, bob], paidByUserId: alice)
        XCTAssertEqual(shares.count, 2)
        XCTAssertEqual(shares.first { $0.userId == bob }?.amountMinor, 500)
    }

    func testZeroTotalSplitsIntoZeroShares() {
        let shares = SplitCalculator.equal(totalMinor: 0, participants: [alice, bob], paidByUserId: alice)
        XCTAssertEqual(shares.map(\.amountMinor), [0, 0])
    }

    func testIncompletePercentageInputsFallBackToMyPercentage() {
        let shares = SplitCalculator.split(
            totalMinor: 1000,
            mode: .percentage,
            myUserId: alice,
            partnerUserIds: [bob],
            paidByUserId: alice,
            myPercentage: 40,
            participantPercentages: [alice: 30]
        )
        XCTAssertEqual(shares.first { $0.userId == alice }?.amountMinor, 400)
        XCTAssertEqual(shares.first { $0.userId == bob }?.amountMinor, 600)
    }

    func testExactInputsThatMissTheTotalFallBackToMyExactAmount() {
        let shares = SplitCalculator.split(
            totalMinor: 1000,
            mode: .exactAmount,
            myUserId: alice,
            partnerUserIds: [bob],
            paidByUserId: alice,
            myExactAmountMinor: 300,
            participantExactAmountMinors: [alice: 100, bob: 100]
        )
        XCTAssertEqual(shares.first { $0.userId == alice }?.amountMinor, 300)
        XCTAssertEqual(shares.first { $0.userId == bob }?.amountMinor, 700)
    }

    private func sharesSumEqualsTotal(_ shares: [SplitCalculator.Share], totalMinor: Int) -> Bool {
        shares.reduce(0) { $0 + $1.amountMinor } == totalMinor
    }
}
