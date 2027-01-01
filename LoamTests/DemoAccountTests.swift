import Supabase
import XCTest
@testable import Loam

/// The demo people can try without an account: its sample data, and that nothing of it stays behind.
@MainActor
final class DemoAccountTests: LocalStorageTestCase {
    private let me = DemoAccount.userId

    /// A session on the sign-in screen, without reaching the backend.
    private func signedOutSession() async -> AuthSession {
        let session = AuthSession()
        session.signInDemo()
        await session.signOut()
        return session
    }

    private func localKeys() -> [String] {
        UserDefaults.standard.dictionaryRepresentation().keys.filter {
            $0.hasPrefix("loam.local.") || $0.hasPrefix("loam.demo.sample") || $0.localizedCaseInsensitiveContains(me.uuidString)
        }
    }

    func testTheSampleMonthLooksCurrentOnAnyDay() {
        for now in [day(2027, 1, 1), day(2027, 2, 28), day(2027, 3, 31), day(2027, 6, 14)] {
            let expenses = DemoExpenses.all(now: now)
            let month = expenses.filter { DatePeriod(from: now).contains($0.spentAt) }
            let previous = expenses.filter { !DatePeriod(from: now).contains($0.spentAt) }

            XCTAssertEqual(month.count, 11, "\(now)")
            XCTAssertTrue(month.allSatisfy { $0.spentAt <= now }, "An expense is in the future on \(now)")
            XCTAssertEqual(previous.count, 10, "\(now)")
            XCTAssertEqual(expenses.filter { $0.isPendingAcceptance(for: me) }.count, 1)
            XCTAssertNoThrow(try expenses.forEach { try $0.validate() })

            let window = DatePeriod(from: now).comparisonWindow(now: now)
            let compared = previous.filter { window?.previous.contains($0.spentAt) == true }
            XCTAssertEqual(compared.count, previous.count, "Last month isn't compared in full on \(now)")
        }
    }

    func testBothFriendsHaveABalance() async throws {
        await DemoAccount.install()

        let balances = try await LocalBalanceRepository().fetchBalances(for: me).balances
        XCTAssertEqual(balances.first { $0.personId == DemoAccount.juliaId }?.amountMinor, 120_00)
        XCTAssertEqual(balances.first { $0.personId == DemoAccount.philipId }?.amountMinor, -48_00)
        let unseen = try await LocalActivityRepository().unseenCount(for: me)
        XCTAssertEqual(unseen, 2)
    }

    func testFriendsAcceptANewSplitAtOnce() async throws {
        await DemoAccount.install()
        let store = ExpenseStore()
        try await store.addSplit(
            amountMinor: 50_00, category: .dining, note: nil, spentAt: Date(),
            userId: me, paidBy: me, partnerUserIds: [DemoAccount.juliaId]
        )

        let balances = try await LocalBalanceRepository().fetchBalances(for: me).balances
        XCTAssertEqual(balances.first { $0.personId == DemoAccount.juliaId }?.amountMinor, 145_00)
    }

    func testTheDemoOffersItsFriendsForASplit() async {
        let session = await signedOutSession()
        await session.startDemo()
        let connections = ConnectionStore()
        await connections.refresh(userId: session.userId)

        XCTAssertTrue(connections.hasLoadedConnections)
        let partners = SplitPartnerOption.selectable(for: me, connections: connections.connections, authSession: session)
        XCTAssertEqual(partners.map(\.userId), [DemoAccount.juliaId, DemoAccount.philipId])
        await session.leaveDemo()
    }

    func testLeavingTheDemoRemovesEverything() async {
        let session = await signedOutSession()
        await session.startDemo()
        XCTAssertTrue(session.isTryingDemo)
        XCTAssertEqual(session.state, .signedIn)
        RecentSplitPartners.record([DemoAccount.juliaId], for: me)
        XCTAssertFalse(localKeys().isEmpty)

        await session.leaveDemo()

        XCTAssertEqual(session.state, .signedOut)
        XCTAssertFalse(session.usesDemoMode)
        XCTAssertEqual(localKeys(), [])
    }

    func testSigningInFromTheDemoRemovesItAndKeepsTheAppLock() async {
        // Turned on by whoever was signed in here before, and only theirs to turn off.
        UserDefaults.standard.set(true, forKey: AppLock.enabledKey)
        let session = await signedOutSession()
        await session.startDemo()
        RecentSplitPartners.record([DemoAccount.juliaId], for: me)

        session.apply(user: User(
            id: TestUser.alice, appMetadata: [:], userMetadata: ["full_name": .string("Alice")],
            aud: "authenticated", createdAt: Date(), updatedAt: Date()
        ))

        XCTAssertEqual(session.userId, TestUser.alice)
        XCTAssertFalse(SubscriptionStore.shared.isPro, "A new account keeps the demo's Pro")
        XCTAssertEqual(session.state, .signedIn)
        XCTAssertFalse(session.usesDemoMode)
        XCTAssertEqual(ExpenseRepositoryFactory.usesLocalStorage, SupabaseClientProvider.shared == nil)
        XCTAssertEqual(localKeys(), [])
        XCTAssertTrue(UserDefaults.standard.bool(forKey: AppLock.enabledKey))
    }

    func testTheDemoUnlocksProOnlyWhileItLasts() async {
        let customizer = CategoryCustomizer.shared
        customizer.save(CategoryStyleOverride(name: "Food"), for: .groceries)
        let session = await signedOutSession()
        XCTAssertFalse(SubscriptionStore.shared.isPro)

        await session.startDemo()
        XCTAssertTrue(SubscriptionStore.shared.isPro)
        XCTAssertNil(customizer.appliedStyle(for: .groceries), "Another account's styles show in the demo")
        customizer.save(CategoryStyleOverride(name: "Demo"), for: .dining)
        XCTAssertEqual(customizer.appliedStyle(for: .dining)?.name, "Demo")

        await session.leaveDemo()
        XCTAssertFalse(SubscriptionStore.shared.isPro)
        XCTAssertEqual(customizer.savedStyle(for: .groceries)?.name, "Food")
        XCTAssertNil(customizer.savedStyle(for: .dining), "A style from the demo stays on the device")
        customizer.reset(.groceries)
    }

    func testSomeoneAddedToTheDemoCanBeSplitWithAndLeavesWithIt() async throws {
        let session = await signedOutSession()
        await session.startDemo()
        let connections = ConnectionStore()
        await connections.refresh(userId: me)

        let anna = try await connections.createPlaceholder(name: "Anna")
        try await ExpenseStore().addSplit(
            amountMinor: 50_00, category: .dining, note: nil, spentAt: Date(),
            userId: me, paidBy: me, partnerUserIds: [anna.userId]
        )
        let balances = try await LocalBalanceRepository().fetchBalances(for: me).balances
        XCTAssertEqual(balances.first { $0.personId == anna.userId }?.amountMinor, 25_00)

        try await connections.renamePlaceholder(anna, to: "Ania")
        XCTAssertEqual(connections.connections.map(\.userId), [DemoAccount.juliaId, DemoAccount.philipId, anna.userId])
        XCTAssertEqual(connections.connections.last?.displayName, "Ania")

        await session.leaveDemo()
        await connections.refresh(userId: nil)
        await session.startDemo()
        await connections.refresh(userId: me)
        XCTAssertEqual(connections.connections.count, 2)
        await session.leaveDemo()
    }

    func testNothingCanBeDeletedFromTheDemo() async throws {
        let session = await signedOutSession()
        await session.startDemo()
        let store = ExpenseStore()
        await store.refresh(userId: me)
        let before = Set(store.expenses.map(\.id))
        let expense = try XCTUnwrap(store.expenses.first { $0.createdBy == me })

        await store.delete(id: expense.id, userId: me)
        await store.deleteWithUndo(id: expense.id, userId: me)
        await store.refresh(userId: me)
        XCTAssertEqual(Set(store.expenses.map(\.id)), before)

        let connections = ConnectionStore()
        await connections.refresh(userId: me)
        for friend in connections.connections { try? await connections.remove(friend) }
        await connections.refresh(userId: me)
        XCTAssertEqual(connections.connections.map(\.userId), [DemoAccount.juliaId, DemoAccount.philipId])

        let categories = CustomCategoryStore.shared
        await categories.load(userId: me)
        let pets = CustomCategory(id: UUID(), ownerId: me, name: "Pets", symbol: "pawprint.fill", colorHex: CategoryStyleOptions.colors[0].hex)
        try await categories.save(pets)
        try await categories.delete(pets)
        try await categories.setHidden(.groceries, true)
        await categories.load(userId: me)
        XCTAssertEqual(categories.categories.map(\.id), [pets.id])
        XCTAssertTrue(categories.hidden.isEmpty)
        await session.leaveDemo()
        await categories.load(userId: nil)
    }

    func testTheDemoStartsAndEndsOnThisMonth() async {
        let store = AppServices.shared.expenseStore
        let session = await signedOutSession()
        store.applyPeriod(.month(year: 2020, month: 5))
        await session.startDemo()
        XCTAssertEqual(store.period, .currentMonth)

        store.applyPeriod(.month(year: 2020, month: 5))
        await session.leaveDemo()
        XCTAssertEqual(store.period, .currentMonth)
    }

    func testADemoCutShortIsClearedAtTheNextLaunch() async {
        await DemoAccount.install()
        DemoAccount.removeLeftovers()
        XCTAssertEqual(localKeys(), [])
    }

    func testExpensesOfARealOnDeviceAccountAreNotLeftovers() async throws {
        try await LocalExpenseRepository().create(personalExpense(10_00))
        DemoAccount.removeLeftovers()
        XCTAssertEqual(localKeys(), ["loam.local.expenses"])
    }
}
