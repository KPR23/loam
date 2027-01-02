import XCTest
@testable import Loam

final class RecentSplitPartnersTests: LocalStorageTestCase {
    let me = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    let otherAccount = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
    let julia = UUID(uuidString: "00000000-0000-0000-0000-000000000010")!
    let philip = UUID(uuidString: "00000000-0000-0000-0000-000000000011")!

    func testRecordOrdersMostRecentFirstAndDedupes() {
        RecentSplitPartners.record([julia], for: me)
        RecentSplitPartners.record([philip, julia], for: me)
        XCTAssertEqual(RecentSplitPartners.loadIDs(for: me), [philip, julia])
    }

    func testRecentExcludesCurrentUserAndMapsAvailable() {
        RecentSplitPartners.record([me, julia, philip], for: me)
        let available = [
            SplitPartnerOption(userId: julia, displayName: "Julia"),
            SplitPartnerOption(userId: philip, displayName: "Philip"),
            SplitPartnerOption(userId: me, displayName: "Me"),
        ]
        let recent = SplitPartnerOption.recent(available: available, myUserId: me, limit: 5)
        XCTAssertEqual(recent.map(\.userId), [julia, philip])
    }

    func testRecentIsScopedPerAccount() {
        RecentSplitPartners.record([julia], for: me)
        RecentSplitPartners.record([philip], for: otherAccount)
        XCTAssertEqual(RecentSplitPartners.loadIDs(for: me), [julia])
        XCTAssertEqual(RecentSplitPartners.loadIDs(for: otherAccount), [philip])
    }

    func testRecentSeedsFromSharedExpenseHistory() {
        let older = ExpenseRecord(
            amountMinor: 1000,
            category: .groceries,
            spentAt: Date(timeIntervalSince1970: 1_000),
            paidBy: me,
            createdBy: me,
            shares: [
                ExpenseShareRecord(userId: me, amountMinor: 500),
                ExpenseShareRecord(userId: philip, amountMinor: 500),
            ],
            createdAt: Date(timeIntervalSince1970: 1_000)
        )
        let newer = ExpenseRecord(
            amountMinor: 2000,
            category: .dining,
            spentAt: Date(timeIntervalSince1970: 2_000),
            paidBy: me,
            createdBy: me,
            shares: [
                ExpenseShareRecord(userId: me, amountMinor: 1000),
                ExpenseShareRecord(userId: julia, amountMinor: 1000),
            ],
            createdAt: Date(timeIntervalSince1970: 2_000)
        )
        let available = [
            SplitPartnerOption(userId: julia, displayName: "Julia"),
            SplitPartnerOption(userId: philip, displayName: "Philip"),
        ]
        let recent = SplitPartnerOption.recent(
            available: available,
            myUserId: me,
            seedingFrom: [older, newer],
            limit: 5
        )
        XCTAssertEqual(recent.map(\.userId), [julia, philip])
    }

    func testRecordKeepsOnlyTheEightMostRecent() {
        let partners = (0..<10).map { _ in UUID() }
        partners.forEach { RecentSplitPartners.record([$0], for: me) }
        XCTAssertEqual(RecentSplitPartners.loadIDs(for: me), Array(partners.reversed().prefix(8)))
    }
}

final class SplitPartnerDisplayNameTests: XCTestCase {
    override func tearDown() {
        ConnectionDirectory.shared.replace([])
        super.tearDown()
    }

    func testNamesComeFromConnectionsWithAFallback() {
        ConnectionDirectory.shared.replace([
            SplitPartnerOption(userId: TestUser.alice, displayName: "Alice"),
            SplitPartnerOption(userId: TestUser.bob, displayName: "Bob"),
            SplitPartnerOption(userId: TestUser.carol, displayName: "Carol"),
        ])

        XCTAssertEqual(SplitPartnerOption.displayName(for: UUID(), fallback: "Someone"), "Someone")
        XCTAssertEqual(SplitPartnerOption.displayNames(for: [UUID]()), "Someone")
        XCTAssertEqual(SplitPartnerOption.displayNames(for: [TestUser.alice]), "Alice")
        XCTAssertEqual(SplitPartnerOption.displayNames(for: [TestUser.alice, TestUser.bob]), "Alice and Bob")
        XCTAssertEqual(SplitPartnerOption.displayNames(for: [TestUser.alice, TestUser.bob, TestUser.carol]), "Alice, Bob, and Carol")
    }

    func testSomeoneWhoIsNotAFriendIsNamedFromSharedExpenses() {
        ConnectionDirectory.shared.replace(
            [SplitPartnerOption(userId: TestUser.alice, displayName: "Alice")],
            sharedPeople: [
                SplitPartnerOption(userId: TestUser.alice, displayName: "Old name"),
                SplitPartnerOption(userId: TestUser.bob, displayName: "Bob"),
            ]
        )

        XCTAssertEqual(SplitPartnerOption.displayName(for: TestUser.bob), "Bob")
        XCTAssertEqual(SplitPartnerOption.displayName(for: TestUser.alice), "Alice")
    }

    func testOnlyTheDeletedAccountPlaceholderIsTranslated() {
        XCTAssertEqual(ServerName.localized("Deleted user"), String(localized: "Deleted user"))
        XCTAssertEqual(ServerName.localized("Anna"), "Anna")
    }

    func testSavedBalancesKeepTheServersName() throws {
        let balance = PersonBalance(personId: TestUser.bob, displayName: "Deleted user", amountMinor: 100, currencyCode: "PLN")
        let saved = try JSONEncoder().encode(balance)

        XCTAssertEqual(String(bytes: saved, encoding: .utf8)?.contains(#""displayName":"Deleted user""#), true)
        XCTAssertEqual(try JSONDecoder().decode(PersonBalance.self, from: saved), balance)
        XCTAssertEqual(balance.displayName, String(localized: "Deleted user"))
    }

    func testPartnersExcludeMe() {
        let expense = sharedExpense(900, shares: [
            ExpenseShareRecord(userId: TestUser.alice, amountMinor: 300),
            ExpenseShareRecord(userId: TestUser.bob, amountMinor: 300),
            ExpenseShareRecord(userId: TestUser.carol, amountMinor: 300),
        ])
        XCTAssertEqual(SplitPartnerOption.partnerUserIds(in: expense, myUserId: TestUser.alice), [TestUser.bob, TestUser.carol])
    }
}

final class FreePlanTests: XCTestCase {
    func testImportMayUseTheFreePlaceOnce() {
        XCTAssertTrue(FreePlan.allowsImport(newPeople: 1, placeholders: [], hasFriends: false))
        XCTAssertFalse(FreePlan.allowsImport(newPeople: 2, placeholders: [], hasFriends: false))
        XCTAssertFalse(FreePlan.allowsImport(newPeople: 1, placeholders: [], hasFriends: true))
    }

    func testImportMayOnlyUseTheFirstPersonWithoutAnAccount() {
        let first = SplitPartnerOption(userId: UUID(), displayName: "Ola", isPlaceholder: true, isFreePlaceholder: true)
        let second = SplitPartnerOption(userId: UUID(), displayName: "Kuba", isPlaceholder: true, isFreePlaceholder: false)
        XCTAssertTrue(FreePlan.allowsImport(newPeople: 0, placeholders: [first], hasFriends: true))
        XCTAssertFalse(FreePlan.allowsImport(newPeople: 0, placeholders: [second], hasFriends: true))
    }

    func testFriendsSavedByAnOlderVersionStillLoad() throws {
        let saved = Data(#"{"userId":"11111111-1111-1111-1111-111111111111","displayName":"Ola","isPlaceholder":true}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(SplitPartnerOption.self, from: saved).isFreePlaceholder)
    }
}

final class SplitPeopleChoicesTests: XCTestCase {
    private let me = SplitPartnerOption(userId: TestUser.alice, displayName: "Alice")
    private let bob = SplitPartnerOption(userId: TestUser.bob, displayName: "Bob")
    private let carol = SplitPartnerOption(userId: TestUser.carol, displayName: "Carol", isPlaceholder: true)

    func testTicksDontReorderOrDuplicatePeopleAndRecentDoesntGrantAccess() {
        let stranger = SplitPartnerOption(userId: UUID(), displayName: "Dan")
        let selections: [Set<UUID>] = [[], [bob.id], [bob.id, carol.id]]
        for selected in selections {
            let choices = SplitPeopleChoices(
                myUserId: me.id, available: [me, bob, carol], recent: [stranger, carol, me], retained: selected
            )
            XCTAssertEqual(choices.partners, [carol, bob])
            XCTAssertFalse(choices.showsSearch)
        }
    }

    func testRetainedPeopleAreSelectableBeforeConnectionsLoadAndNamedAfterwards() {
        let retained: Set<UUID> = [me.id, bob.id]
        let loading = SplitPeopleChoices(myUserId: me.id, available: [], recent: [], retained: retained)
        XCTAssertEqual(loading.partners.map(\.id), [bob.id])
        let loaded = SplitPeopleChoices(myUserId: me.id, available: [bob], recent: [], retained: retained)
        XCTAssertEqual(loaded.partners, [bob])
    }

    func testOnlyAddingAnotherPersonWithoutAnAccountNeedsPro() {
        var first = carol
        first.isFreePlaceholder = true
        let another = SplitPartnerOption(userId: UUID(), displayName: "Dan", isPlaceholder: true, isFreePlaceholder: false)
        XCTAssertFalse(SplitPeopleChoices.needsPro(bob, selected: [], isPro: false))
        XCTAssertFalse(SplitPeopleChoices.needsPro(first, selected: [], isPro: false))
        XCTAssertTrue(SplitPeopleChoices.needsPro(another, selected: [], isPro: false))
        XCTAssertFalse(SplitPeopleChoices.needsPro(another, selected: [another.id], isPro: false))
        XCTAssertFalse(SplitPeopleChoices.needsPro(another, selected: [], isPro: true))
    }

    func testFrequentChoicesStayWithinTheDirectoryAndBreakTiesByRecency() {
        let choices = SplitPeopleChoices(myUserId: me.id, available: [bob, carol], recent: [carol], retained: [])
        let expense = sharedExpense(900, shares: [
            ExpenseShareRecord(userId: me.id, amountMinor: 300),
            ExpenseShareRecord(userId: bob.id, amountMinor: 300),
            ExpenseShareRecord(userId: UUID(), amountMinor: 300),
        ])
        XCTAssertEqual(choices.frequent(in: []), [carol, bob])
        XCTAssertEqual(choices.frequent(in: [expense]), [bob, carol])
    }

    func testLongListSearchIgnoresCaseAndSurroundingSpaces() {
        let friends = ["Ola", "Julia", "Anna Kowalska", "Anna Nowak", "Philip", "Paweł"].map {
            SplitPartnerOption(userId: UUID(), displayName: $0)
        }
        let choices = SplitPeopleChoices(myUserId: me.id, available: friends, recent: [friends[3]], retained: [])
        XCTAssertTrue(choices.showsSearch)
        XCTAssertEqual(choices.matching("  ANNa "), [friends[3], friends[2]])
        XCTAssertTrue(choices.matching("Nobody").isEmpty)
        XCTAssertEqual(choices.matching("  "), choices.partners)
    }
}
