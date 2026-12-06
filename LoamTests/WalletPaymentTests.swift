import XCTest
@testable import Loam

/// The Apple Pay "Transaction" automation action and how it reads what Wallet sends.
@MainActor
final class WalletPaymentTests: LocalStorageTestCase {
    private var services: AppServices { AppServices.shared }

    private func signIn() -> UUID {
        services.navigator.pendingScreen = nil
        services.authSession.signInDemo()
        return services.authSession.userId!
    }

    // MARK: Reading Wallet's values

    func testAmountKeepsItsCents() throws {
        let payment = try WalletPayment.make(amount: 12.3, currencyCode: "PLN", merchant: "Żabka", category: nil, paidAt: Date())
        XCTAssertEqual(payment.money, Money(amountMinor: 1230, currencyCode: "PLN"))
        XCTAssertEqual(payment.merchant, "Żabka")
    }

    func testZeroOrMissingAmountIsRejected() {
        XCTAssertThrowsError(try WalletPayment.make(amount: 0, currencyCode: "PLN", merchant: "Lidl", category: nil, paidAt: Date()))
        XCTAssertThrowsError(try WalletPayment.make(amount: nil, currencyCode: "PLN", merchant: "Lidl", category: nil, paidAt: Date()))
    }

    func testCurrencySymbolsAndEmptyCodes() {
        XCTAssertEqual(WalletPayment.currency(from: "pln"), "PLN")
        XCTAssertEqual(WalletPayment.currency(from: "zł"), "PLN")
        XCTAssertEqual(WalletPayment.currency(from: "€"), "EUR")
        XCTAssertEqual(WalletPayment.currency(from: " "), AppPreferences.defaultCurrencyCode)
        XCTAssertEqual(WalletPayment.currency(from: nil), AppPreferences.defaultCurrencyCode)
    }

    func testUnsupportedCurrencyIsRejected() {
        XCTAssertThrowsError(try WalletPayment.make(amount: 5, currencyCode: "GBP", merchant: nil, category: nil, paidAt: Date()))
    }

    func testBlankMerchantIsDropped() throws {
        let payment = try WalletPayment.make(amount: 5, currencyCode: "EUR", merchant: "  ", category: nil, paidAt: Date())
        XCTAssertNil(payment.merchant)
        XCTAssertEqual(payment.category, .other)
    }

    func testFallbackNormalizesTerminalCodesAcrossMerchants() async throws {
        for (raw, expected) in [("zabka Nkd0342", "Żabka"), ("Orlen xyz234", "Orlen"), ("Corner Books POS8132", "Corner Books")] {
            let rawPayment = try WalletPayment.make(amount: 5, currencyCode: "PLN", merchant: raw, category: nil, paidAt: Date())
            let correction = await rawPayment.merchantTitleCorrection { _ in nil }
            XCTAssertEqual(correction?.correctedTitle, expected, raw)
            XCTAssertEqual(correction?.usedAppleIntelligence, false, raw)
        }
    }

    func testFallbackPreservesAmbiguousNames() async throws {
        for raw in ["Galeria Żabka", "Apteka Gemini", "Studio 54", "Café A24", "123 ABC123"] {
            let rawPayment = try WalletPayment.make(amount: 5, currencyCode: "PLN", merchant: raw, category: nil, paidAt: Date())
            let correction = await rawPayment.merchantTitleCorrection { _ in nil }
            XCTAssertNil(correction, raw)
        }
    }

    func testNormalizationUsesTheModelSuggestionForAnUnknownMerchant() async throws {
        let rawPayment = try WalletPayment.make(amount: 5, currencyCode: "PLN", merchant: "KAWIARNIA LIS UL. DLUGA 5", category: .shopping, paidAt: Date())
        let correction = await rawPayment.merchantTitleCorrection { descriptor in
            XCTAssertEqual(descriptor, "KAWIARNIA LIS UL. DLUGA 5")
            return "Kawiarnia Lis"
        }
        XCTAssertEqual(correction?.correctedTitle, "Kawiarnia Lis")
        XCTAssertEqual(correction?.usedAppleIntelligence, true)
    }

    func testNormalizationRejectsAnInventedMerchant() async throws {
        let rawPayment = try WalletPayment.make(amount: 5, currencyCode: "PLN", merchant: "Orlen xyz234", category: nil, paidAt: Date())
        let correction = await rawPayment.merchantTitleCorrection { _ in "Shell" }
        XCTAssertEqual(correction?.correctedTitle, "Orlen")
        XCTAssertEqual(correction?.usedAppleIntelligence, false)
    }

    // MARK: Guessing the category

    func testCategoryIsGuessedFromTheMerchant() {
        XCTAssertEqual(MerchantCategory.guess(for: "ŻABKA Z1234 WARSZAWA"), .groceries)
        XCTAssertEqual(MerchantCategory.guess(for: "Bolt.eu"), .transport)
        XCTAssertEqual(MerchantCategory.guess(for: "Apteka Gemini"), .health)
        XCTAssertEqual(MerchantCategory.guess(for: "Orlen Stacja 123"), .transport)
        XCTAssertEqual(MerchantCategory.guess(for: "Some Unknown Shop Ltd"), .other)
        XCTAssertEqual(MerchantCategory.guess(for: nil), .other)
        XCTAssertEqual(MerchantCategory.guess(for: "Restauracja Pod Lipą"), .dining)
        XCTAssertEqual(MerchantCategory.guess(for: "McDonald's 0412"), .dining)
    }

    func testSimilarNamesDontMatchByAccident() {
        XCTAssertEqual(MerchantCategory.guess(for: "UBER *EATS"), .dining)
        XCTAssertEqual(MerchantCategory.guess(for: "Uber *Trip"), .transport)
        XCTAssertEqual(MerchantCategory.guess(for: "Benetton"), .other)
        XCTAssertEqual(MerchantCategory.guess(for: "Sparkasse"), .other)
        XCTAssertEqual(MerchantCategory.guess(for: "Facebook Marketplace"), .other)
        XCTAssertEqual(MerchantCategory.guess(for: "Republic Records"), .other)
        XCTAssertEqual(MerchantCategory.guess(for: "Kinokuniya"), .other)
        XCTAssertEqual(MerchantCategory.guess(for: "Google Play"), .other)
    }

    func testAChosenCategoryWinsOverTheGuess() throws {
        let payment = try WalletPayment.make(amount: 5, currencyCode: "PLN", merchant: "Żabka", category: .dining, paidAt: Date())
        XCTAssertEqual(payment.category, .dining)
    }

    // MARK: The action

    func testAddRightAwaySavesAPersonalExpense() async throws {
        let me = signIn()
        let intent = LogWalletPaymentIntent()
        intent.amount = 23.99
        intent.currencyCode = "PLN"
        intent.merchant = "Orlen xyz234"
        intent.mode = .addNow
        _ = try await intent.perform()

        let saved = try await LocalExpenseRepository().fetchExpenses(for: me, in: .currentMonth)
        let expense = try XCTUnwrap(saved.first)
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(expense.amountMinor, 2399)
        XCTAssertEqual(expense.currency, "PLN")
        XCTAssertNil(expense.title)
        XCTAssertEqual(expense.merchant, "Orlen xyz234")
        XCTAssertEqual(expense.displayTitle, "Orlen xyz234")
        XCTAssertEqual(expense.category, .transport)
        XCTAssertEqual(expense.shareRecord(for: me)?.amountMinor, 2399)
    }

    func testBackgroundCorrectionWritesTheOldAndNewMerchantsToHistory() async throws {
        let me = signIn()
        let payment = try WalletPayment.make(amount: 8, currencyCode: "PLN", merchant: "Corner Books STORE #12", category: nil, paidAt: Date())
        let id = try await LogWalletPaymentIntent.save(payment, userId: me)
        let repository = LocalExpenseRepository()
        let initial = try await repository.fetchExpenses(ids: [id]).first
        XCTAssertEqual(initial?.merchant, payment.merchant)

        for _ in 0..<2 {
            await LogWalletPaymentIntent.correctMerchant(for: payment, expenseId: id, userId: me) {
                await $0.merchantTitleCorrection { _ in "Corner Books" }
            }
        }

        let saved = try await repository.fetchExpenses(ids: [id]).first
        XCTAssertNil(saved?.title)
        XCTAssertEqual(saved?.merchant, "Corner Books")
        XCTAssertEqual(saved?.merchantCorrectedByAI, true)
        XCTAssertEqual(saved?.displayTitleCorrectedByAI, true)
        XCTAssertEqual(saved?.shares, initial?.shares)
        let history = try await ActivityStore().history(forExpense: id, userId: me)
        XCTAssertEqual(history.map(\.kind), [.walletMerchantCorrected])
        XCTAssertEqual(history.first?.previousExpenseTitle, "Corner Books STORE #12")
        XCTAssertEqual(history.first?.expenseTitle, "Corner Books")
        XCTAssertEqual(history.first?.usedAppleIntelligence, true)
        let inbox = try await LocalActivityRepository().fetchUnreadEvents(for: me, before: nil)
        XCTAssertTrue(inbox.events.isEmpty)

        var manualEdit = try XCTUnwrap(saved)
        manualEdit.note = "Bought a gift"
        manualEdit = try await repository.update(manualEdit)
        XCTAssertEqual(manualEdit.merchantCorrectedByAI, true)
        manualEdit.title = "Gift"
        let titled = try await repository.update(manualEdit)
        XCTAssertEqual(titled.merchantCorrectedByAI, true)
        XCTAssertFalse(titled.displayTitleCorrectedByAI)
        XCTAssertEqual(titled.merchantSubtitle, "Corner Books")
        manualEdit = titled
        manualEdit.merchant = "Corner Bookshop"
        let renamed = try await repository.update(manualEdit)
        XCTAssertNotEqual(renamed.merchantCorrectedByAI, true)
        let historyAfterEditing = try await ActivityStore().history(forExpense: id, userId: me)
        XCTAssertEqual(historyAfterEditing.first?.usedAppleIntelligence, true)
    }

    func testBackgroundCorrectionSkipsManuallyEditedExpenses() async throws {
        let me = signIn()
        let payment = try WalletPayment.make(amount: 8, currencyCode: "PLN", merchant: "Orlen xyz234", category: nil, paidAt: Date())
        let id = try await LogWalletPaymentIntent.save(payment, userId: me)
        let repository = LocalExpenseRepository()
        let fetched = try await repository.fetchExpenses(ids: [id])
        var expense = try XCTUnwrap(fetched.first)
        expense.note = "Manually edited"
        _ = try await repository.update(expense)

        await LogWalletPaymentIntent.correctMerchant(for: payment, expenseId: id, userId: me)

        let saved = try await repository.fetchExpenses(ids: [id]).first
        XCTAssertEqual(saved?.merchant, payment.merchant)
        XCTAssertEqual(saved?.note, "Manually edited")
        let history = try await ActivityStore().history(forExpense: id, userId: me)
        XCTAssertTrue(history.isEmpty)
    }

    func testAMissingAmountSavesNothing() async throws {
        let me = signIn()
        let intent = LogWalletPaymentIntent()
        intent.amount = 0
        intent.merchant = "Lidl"
        intent.mode = .addNow
        _ = try await intent.perform()

        let saved = try await LocalExpenseRepository().fetchExpenses(for: me, in: .currentMonth)
        XCTAssertTrue(saved.isEmpty)
    }

    func testAnUnsupportedCurrencySavesNothing() async throws {
        let me = signIn()
        let intent = LogWalletPaymentIntent()
        intent.amount = 15
        intent.currencyCode = "GBP"
        intent.merchant = "Pret"
        intent.mode = .addNow
        _ = try await intent.perform()

        let saved = try await LocalExpenseRepository().fetchExpenses(for: me, in: .currentMonth)
        XCTAssertTrue(saved.isEmpty)
    }

    func testARefundSavesNothing() async throws {
        let me = signIn()
        let intent = LogWalletPaymentIntent()
        intent.amount = -20
        intent.currencyCode = "PLN"
        intent.merchant = "Zara"
        intent.mode = .addNow
        _ = try await intent.perform()

        let saved = try await LocalExpenseRepository().fetchExpenses(for: me, in: .currentMonth)
        XCTAssertTrue(saved.isEmpty)
    }

    func testAskFirstWithoutNotificationsAddsRightAway() async throws {
        let me = signIn()
        let intent = LogWalletPaymentIntent()
        intent.amount = 7
        intent.currencyCode = "PLN"
        intent.merchant = "Żabka"
        intent.mode = .askFirst
        _ = try await intent.perform()

        let saved = try await LocalExpenseRepository().fetchExpenses(for: me, in: .currentMonth)
        XCTAssertEqual(saved.first?.amountMinor, 700)
    }

    func testUndoFromTheNotificationDeletesTheExpense() async throws {
        let me = signIn()
        let payment = try WalletPayment.make(amount: 9.5, currencyCode: "PLN", merchant: "Lidl", category: nil, paidAt: Date())
        let id = try await LogWalletPaymentIntent.save(payment, userId: me)

        let handled = await WalletPaymentNotifier.shared.handle(
            category: WalletPaymentNotifier.Category.added,
            action: WalletPaymentNotifier.Action.undo,
            userInfo: ["wallet_expense_id": id.uuidString, "user_id": me.uuidString]
        )
        XCTAssertTrue(handled)
        let saved = try await LocalExpenseRepository().fetchExpenses(for: me, in: .currentMonth)
        XCTAssertTrue(saved.isEmpty)
    }

    func testAddFromTheAskNotificationSavesIt() async throws {
        let me = signIn()
        let payment = try WalletPayment.make(amount: 4, currencyCode: "EUR", merchant: "Starbucks", category: nil, paidAt: Date())
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(payment), encoding: .utf8))

        _ = await WalletPaymentNotifier.shared.handle(
            category: WalletPaymentNotifier.Category.ask,
            action: WalletPaymentNotifier.Action.add,
            userInfo: ["wallet_payment": json, "user_id": me.uuidString]
        )
        let saved = try await LocalExpenseRepository().fetchExpenses(for: me, in: .currentMonth)
        XCTAssertEqual(saved.first?.amountMinor, 400)
        XCTAssertEqual(saved.first?.category, .dining)
    }

    func testOtherNotificationsAreLeftAlone() async {
        let handled = await WalletPaymentNotifier.shared.handle(category: "", action: "", userInfo: [:])
        XCTAssertFalse(handled)
    }
}
