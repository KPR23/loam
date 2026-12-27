import XCTest
@testable import Loam

final class SplitCalculatorTests: XCTestCase {
    let alice = TestUser.alice
    let bob = TestUser.bob
    let carol = TestUser.carol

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

    func testZeroWeightPayerNeverReceivesRemainder() {
        let shares = SplitCalculator.weightedSplit(
            totalMinor: 1001,
            participants: [.init(userId: alice, weight: 0), .init(userId: bob), .init(userId: carol)],
            remainderTo: alice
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

    private func sharesSumEqualsTotal(_ shares: [SplitCalculator.Share], totalMinor: Int) -> Bool {
        shares.reduce(0) { $0 + $1.amountMinor } == totalMinor
    }
}
