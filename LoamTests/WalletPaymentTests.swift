// swiftlint:disable file_length - Older than the limit.
import XCTest
@testable import Loam

/// The Apple Pay "Transaction" automation action and how it reads what Wallet sends.
@MainActor
final class WalletPaymentTests: LocalStorageTestCase { // swiftlint:disable:this type_body_length - Older than the limit.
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

    func testCurrencySymbolsAndEmptyCodes() {
        XCTAssertEqual(WalletPayment.currency(from: "pln"), "PLN")
        XCTAssertEqual(WalletPayment.currency(from: "zł"), "PLN")
        XCTAssertEqual(WalletPayment.currency(from: "€"), "EUR")
        XCTAssertEqual(WalletPayment.currency(from: " "), AppPreferences.defaultCurrencyCode)
        XCTAssertEqual(WalletPayment.currency(from: nil), AppPreferences.defaultCurrencyCode)
    }

    func testBlankMerchantIsDropped() throws {
        let payment = try WalletPayment.make(amount: 5, currencyCode: "EUR", merchant: "  ", category: nil, paidAt: Date())
        XCTAssertNil(payment.merchant)
        XCTAssertEqual(payment.category, .other)
    }

    func testFallbackNormalizesTerminalCodesAcrossMerchants() async throws {
        for (raw, expected) in [("zabka Nkd0342", "Żabka"), ("Orlen xyz234", "Orlen"), ("Corner Books POS8132", "Corner Books"),
                                ("Lidl 1099 Kasa 7 Sco", "Lidl"), ("BIEDRONKA KASA 12", "BIEDRONKA"), ("Lidl 1099 SCO", "Lidl")] {
            let rawPayment = try WalletPayment.make(amount: 5, currencyCode: "PLN", merchant: raw, category: nil, paidAt: Date())
            let correction = await rawPayment.merchantTitleCorrection { _ in nil }
            XCTAssertEqual(correction?.correctedTitle, expected, raw)
            XCTAssertEqual(correction?.usedAppleIntelligence, false, raw)
        }
    }

    func testFallbackPreservesAmbiguousNames() async throws {
        for raw in ["Galeria Żabka", "Apteka Gemini", "Studio 54", "Café A24", "123 ABC123", "Kasa Teatru", "Kasa 7", "Lidl 1099"] {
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

    func testATillNumberIsRemovedWhenTheModelCopiesTheInput() async throws {
        let payment = try WalletPayment.make(amount: 5, currencyCode: "PLN", merchant: "Lidl 1099 Kasa 7 Sco", category: nil, paidAt: Date())
        let correction = await payment.merchantTitleCorrection { $0 }
        XCTAssertEqual(correction?.correctedTitle, "Lidl")
        XCTAssertEqual(correction?.usedAppleIntelligence, false)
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
        XCTAssertEqual(MerchantCategory.guess(for: "LEGO Store Arkadia"), .shopping)
        XCTAssertEqual(MerchantCategory.guess(for: "UNIQLO Zlote Tarasy"), .shopping)
        XCTAssertEqual(MerchantCategory.guess(for: "H&M 0234"), .shopping)
        XCTAssertEqual(MerchantCategory.guess(for: "Pizza House"), .dining)
        XCTAssertEqual(MerchantCategory.guess(for: "Steak House"), .other, "A generic name is left to the model")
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
        manualEdit = try await repository.updating(manualEdit)
        XCTAssertEqual(manualEdit.merchantCorrectedByAI, true)
        manualEdit.title = "Gift"
        let titled = try await repository.updating(manualEdit)
        XCTAssertEqual(titled.merchantCorrectedByAI, true)
        XCTAssertFalse(titled.displayTitleCorrectedByAI)
        XCTAssertEqual(titled.merchantSubtitle, "Corner Books")
        manualEdit = titled
        manualEdit.merchant = "Corner Bookshop"
        let renamed = try await repository.updating(manualEdit)
        XCTAssertNotEqual(renamed.merchantCorrectedByAI, true)
        let historyAfterEditing = try await ActivityStore().history(forExpense: id, userId: me)
        XCTAssertEqual(historyAfterEditing.first?.usedAppleIntelligence, true)
    }

    func testANameTheModelHadNoTimeForIsCorrectedOnceLoamIsOpen() async throws {
        let me = signIn()
        let payment = try WalletPayment.make(amount: 8, currencyCode: "PLN", merchant: "Corner Books Warsaw", category: nil, paidAt: Date())
        let id = try await LogWalletPaymentIntent.save(payment, userId: me)
        let pendingKey = "loam.pendingWalletMerchant.\(me.uuidString.lowercased())"
        PendingWalletMerchantCorrection.remember(payment, expenseId: id, userId: me)

        await LogWalletPaymentIntent.correctMerchant(for: payment, expenseId: id, userId: me) { _ in nil }
        XCTAssertNotNil(UserDefaults.standard.data(forKey: pendingKey), "A background try without an answer gave up")

        await PendingWalletMerchantCorrection.resumePending(userId: me) {
            await $0.merchantTitleCorrection { _ in "Corner Books" }
        }

        let saved = try await LocalExpenseRepository().fetchExpenses(ids: [id]).first
        XCTAssertEqual(saved?.merchant, "Corner Books")
        XCTAssertEqual(saved?.merchantCorrectedByAI, true)
        XCTAssertNil(UserDefaults.standard.data(forKey: pendingKey), "The applied name is still pending")
    }

    func testANameThatCouldNotBeSentIsSentWithoutAskingTheModelAgain() async throws {
        let me = signIn()
        let payment = try WalletPayment.make(amount: 8, currencyCode: "PLN", merchant: "Corner Books Warsaw", category: nil, paidAt: Date())
        let id = try await LogWalletPaymentIntent.save(payment, userId: me)
        let found = await payment.merchantTitleCorrection { _ in "Corner Books" }
        PendingWalletMerchantCorrection.remember(payment, expenseId: id, userId: me, found: found)

        await PendingWalletMerchantCorrection.resumePending(userId: me) { _ in
            XCTFail("The model was asked again")
            return nil
        }

        let saved = try await LocalExpenseRepository().fetchExpenses(ids: [id]).first
        XCTAssertEqual(saved?.merchant, "Corner Books")
        XCTAssertNil(UserDefaults.standard.data(forKey: "loam.pendingWalletMerchant.\(me.uuidString.lowercased())"))
    }

    func testTurningSmartSuggestionsOffWhileTheModelThinksKeepsTheName() async throws {
        let me = signIn()
        let wasOn = AppPreferences.smartApplePaySuggestions
        defer { AppPreferences.smartApplePaySuggestions = wasOn }
        AppPreferences.smartApplePaySuggestions = true
        let payment = try WalletPayment.make(amount: 8, currencyCode: "PLN", merchant: "Corner Books Warsaw", category: nil, paidAt: Date())
        let id = try await LogWalletPaymentIntent.save(payment, userId: me)
        PendingWalletMerchantCorrection.remember(payment, expenseId: id, userId: me)

        await PendingWalletMerchantCorrection.resumePending(userId: me) {
            AppPreferences.smartApplePaySuggestions = false
            return await $0.merchantTitleCorrection { _ in "Corner Books" }
        }

        let saved = try await LocalExpenseRepository().fetchExpenses(ids: [id]).first
        XCTAssertEqual(saved?.merchant, "Corner Books Warsaw")
        XCTAssertNil(UserDefaults.standard.data(forKey: "loam.pendingWalletMerchant.\(me.uuidString.lowercased())"))
    }

    func testANameWithNothingToCorrectIsNotRetriedForever() async throws {
        let me = signIn()
        let payment = try WalletPayment.make(amount: 8, currencyCode: "PLN", merchant: "Corner Books", category: nil, paidAt: Date())
        let id = try await LogWalletPaymentIntent.save(payment, userId: me)
        PendingWalletMerchantCorrection.remember(payment, expenseId: id, userId: me)

        await PendingWalletMerchantCorrection.resumePending(userId: me) { _ in nil }

        XCTAssertNil(UserDefaults.standard.data(forKey: "loam.pendingWalletMerchant.\(me.uuidString.lowercased())"))
        let saved = try await LocalExpenseRepository().fetchExpenses(ids: [id]).first
        XCTAssertEqual(saved?.merchant, "Corner Books")
    }

    func testBackgroundCorrectionKeepsManualEditsToOtherFields() async throws {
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
        XCTAssertEqual(saved?.merchant, "Orlen")
        XCTAssertEqual(saved?.note, "Manually edited")
    }

    func testBackgroundCorrectionSkipsManuallyRenamedExpenses() async throws {
        let me = signIn()
        let payment = try WalletPayment.make(amount: 8, currencyCode: "PLN", merchant: "Orlen xyz234", category: nil, paidAt: Date())
        let id = try await LogWalletPaymentIntent.save(payment, userId: me)
        let repository = LocalExpenseRepository()
        let fetched = try await repository.fetchExpenses(ids: [id])
        var expense = try XCTUnwrap(fetched.first)
        expense.merchant = "Fuel"
        _ = try await repository.update(expense)

        await LogWalletPaymentIntent.correctMerchant(for: payment, expenseId: id, userId: me)

        let saved = try await repository.fetchExpenses(ids: [id]).first
        XCTAssertEqual(saved?.merchant, "Fuel")
        let history = try await ActivityStore().history(forExpense: id, userId: me)
        XCTAssertFalse(history.contains { $0.kind == .walletMerchantCorrected })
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

    // MARK: Picking a category without one

    private let someone = UUID()

    private final class Counter: @unchecked Sendable { var count = 0 }
    private let coffee = CustomCategory(id: UUID(), ownerId: UUID(), name: "Coffee", symbol: "cup.and.saucer", colorHex: "8B5A2B")

    private func chain(
        options: [SpendCategory]? = nil,
        remembered: String? = nil,
        model: SpendCategory? = nil,
        modelCalls: Counter? = nil
    ) -> WalletCategoryChain {
        let offered = options ?? ExpenseCategory.allCases.map(SpendCategory.builtIn)
        return WalletCategoryChain(
            options: { _ in offered },
            remembered: { _, _ in remembered },
            model: { _, _, _ in
                modelCalls?.count += 1
                return model
            }
        )
    }

    private let fivePLN = Money(amountMinor: 500, currencyCode: "PLN")

    func testARememberedCategoryWinsOverKeywords() {
        let picked = chain(remembered: ExpenseCategory.shopping.rawValue).quickPick(merchant: "Żabka", userId: someone)
        XCTAssertEqual(picked.category, .builtIn(.shopping))
        XCTAssertFalse(picked.needsModel)
    }

    func testARememberedCustomCategoryIsUsed() {
        let options = ExpenseCategory.allCases.map(SpendCategory.builtIn) + [.custom(coffee)]
        let picked = chain(options: options, remembered: coffee.id.uuidString).quickPick(merchant: "Żabka", userId: someone)
        XCTAssertEqual(picked.category, .custom(coffee))
    }

    func testARememberedCategoryThatIsGoneFallsThrough() {
        // A deleted custom category, or one the picker no longer offers.
        let picked = chain(remembered: UUID().uuidString).quickPick(merchant: "Żabka", userId: someone)
        XCTAssertEqual(picked.category, .builtIn(.groceries))
        XCTAssertFalse(picked.needsModel)
    }

    func testKeywordsPlaceAMerchantWithoutTheModel() {
        let picked = chain(model: .builtIn(.shopping)).quickPick(merchant: "Biedronka", userId: someone)
        XCTAssertEqual(picked.category, .builtIn(.groceries))
        XCTAssertFalse(picked.needsModel)
    }

    func testAnUnknownMerchantIsOtherAtFirstAndLeftToTheModel() {
        let picked = chain().quickPick(merchant: "Teatr Roma", userId: someone)
        XCTAssertEqual(picked.category, .builtIn(.other))
        XCTAssertTrue(picked.needsModel)
    }

    func testAHiddenKeywordCategoryIsLeftToTheModel() async {
        let options = ExpenseCategory.allCases.filter { $0 != .groceries }.map(SpendCategory.builtIn) + [.custom(coffee)]
        let chain = chain(options: options, model: .custom(coffee))
        XCTAssertTrue(chain.quickPick(merchant: "Biedronka", userId: someone).needsModel)
        let picked = await chain.modelPick(merchant: "Biedronka", money: fivePLN, userId: someone)
        XCTAssertEqual(picked, .custom(coffee))
    }

    func testTheModelFilesAnUnknownMerchant() async {
        let picked = await chain(model: .builtIn(.entertainment)).modelPick(merchant: "Teatr Roma", money: fivePLN, userId: someone)
        XCTAssertEqual(picked, .builtIn(.entertainment))
    }

    func testWithoutTheModelThereIsNoAnswer() async {
        let picked = await chain(model: nil).modelPick(merchant: "Teatr Roma", money: fivePLN, userId: someone)
        XCTAssertNil(picked)
    }

    func testAModelAnswerThePickerDoesntOfferOrOtherIsNoAnswer() async {
        let notOffered = await chain(model: .custom(coffee)).modelPick(merchant: "Teatr Roma", money: fivePLN, userId: someone)
        XCTAssertNil(notOffered)
        let other = await chain(model: .builtIn(.other)).modelPick(merchant: "Teatr Roma", money: fivePLN, userId: someone)
        XCTAssertNil(other)
    }

    func testASlowAnswerIsDropped() async {
        let answer = await OnDeviceCategoryModel.firstAnswer(within: .milliseconds(50)) { () async -> String? in
            try? await Task.sleep(for: .seconds(5))
            return "late"
        }
        XCTAssertNil(answer)
        let quick = await OnDeviceCategoryModel.firstAnswer(within: .seconds(5)) { () async -> String? in "now" }
        XCTAssertEqual(quick, "now")
    }

    // MARK: Remembering categories

    private func memory() -> MerchantCategoryMemory {
        let name = "WalletPaymentTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return MerchantCategoryMemory(defaults: defaults)
    }

    func testTheLastChoiceForAMerchantIsRemembered() {
        let memory = memory()
        memory.remember(.builtIn(.groceries), for: "Żabka", userId: someone)
        memory.remember(.custom(coffee), for: "ZABKA", userId: someone)
        XCTAssertEqual(memory.categoryId(for: "żabka", userId: someone), coffee.id.uuidString)
        XCTAssertNil(memory.categoryId(for: "Żabka", userId: UUID()))
        XCTAssertNil(memory.categoryId(for: "Lidl", userId: someone))
    }

    func testOneOddPurchaseDoesNotMoveAMerchant() {
        let memory = memory()
        for _ in 0..<3 { memory.remember(.builtIn(.health), for: "Rossmann", userId: someone) }
        memory.remember(.builtIn(.shopping), for: "Rossmann", userId: someone)
        XCTAssertEqual(memory.categoryId(for: "Rossmann", userId: someone), ExpenseCategory.health.rawValue)
        // Two more, and the odd one is now the majority of the last five.
        memory.remember(.builtIn(.shopping), for: "Rossmann", userId: someone)
        memory.remember(.builtIn(.shopping), for: "Rossmann", userId: someone)
        XCTAssertEqual(memory.categoryId(for: "Rossmann", userId: someone), ExpenseCategory.shopping.rawValue)
    }

    func testOnlyTheLatestFiveChoicesCount() {
        let memory = memory()
        for _ in 0..<4 { memory.remember(.builtIn(.dining), for: "Cafe", userId: someone) }
        for _ in 0..<3 { memory.remember(.builtIn(.groceries), for: "Cafe", userId: someone) }
        // Dining, dining, groceries x3 is what remains of the last five.
        XCTAssertEqual(memory.categoryId(for: "Cafe", userId: someone), ExpenseCategory.groceries.rawValue)
    }

    func testACorrectionAppliesRightAway() {
        let memory = memory()
        for _ in 0..<4 { memory.remember(.builtIn(.health), for: "Rossmann", userId: someone) }
        memory.remember(.builtIn(.shopping), for: "Rossmann", userId: someone, correction: true)
        XCTAssertEqual(memory.categoryId(for: "Rossmann", userId: someone), ExpenseCategory.shopping.rawValue)
        // Later votes count from the correction on.
        memory.remember(.builtIn(.shopping), for: "Rossmann", userId: someone)
        memory.remember(.builtIn(.health), for: "Rossmann", userId: someone)
        XCTAssertEqual(memory.categoryId(for: "Rossmann", userId: someone), ExpenseCategory.shopping.rawValue)
    }

    func testEntriesSavedBeforeVotesStillWork() {
        let name = "WalletPaymentTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        let key = "loam.merchantCategories.\(someone.uuidString.lowercased())"
        defaults.set(Data(#"{"rossmann":{"categoryId":"health","chosenAt":0}}"#.utf8), forKey: key)
        let memory = MerchantCategoryMemory(defaults: defaults)
        XCTAssertEqual(memory.categoryId(for: "Rossmann", userId: someone), "health")
        memory.remember(.builtIn(.shopping), for: "Rossmann", userId: someone)
        XCTAssertEqual(memory.categoryId(for: "Rossmann", userId: someone), ExpenseCategory.shopping.rawValue)
    }

    func testStoreNumbersDontSplitAMerchant() {
        let memory = memory()
        memory.remember(.builtIn(.transport), for: "ORLEN STACJA 123", userId: someone)
        XCTAssertEqual(memory.categoryId(for: "Orlen Stacja 456", userId: someone), ExpenseCategory.transport.rawValue)
        XCTAssertEqual(MerchantCategoryMemory.key(for: "7-11"), "7 11")
        XCTAssertNil(MerchantCategoryMemory.key(for: " - "))
    }

    func testNoTitleRemembersNothing() {
        let memory = memory()
        memory.remember(.builtIn(.dining), for: nil, userId: someone)
        memory.remember(.builtIn(.dining), for: "  ", userId: someone)
        XCTAssertNil(memory.categoryId(for: "", userId: someone))
    }

    func testTheOldestChoicesGoPastTheLimit() {
        let memory = memory()
        let start = Date(timeIntervalSince1970: 0)
        // Letters only, since numbers are left out of the name.
        func name(_ index: Int) -> String {
            let letters = Array("abcdefghijklmnopqrstuvwxyz")
            return "Place \(letters[index / 26 % 26])\(letters[index % 26])"
        }
        for index in 0...MerchantCategoryMemory.limit {
            memory.remember(.builtIn(.dining), for: name(index), userId: someone, at: start.addingTimeInterval(Double(index)))
        }
        XCTAssertNil(memory.categoryId(for: name(0), userId: someone))
        XCTAssertNotNil(memory.categoryId(for: name(1), userId: someone))
        XCTAssertNotNil(memory.categoryId(for: name(MerchantCategoryMemory.limit), userId: someone))
    }

    // MARK: The action with the chain

    func testTheActionSavesWithTheQuickPickBeforeTheModelAnswers() async throws {
        let me = signIn()
        let saved = WalletCategoryChain.current
        defer { WalletCategoryChain.current = saved }
        let calls = Counter()
        WalletCategoryChain.current = chain(model: .builtIn(.entertainment), modelCalls: calls)

        let intent = LogWalletPaymentIntent()
        intent.amount = 30
        intent.currencyCode = "PLN"
        intent.merchant = "Teatr Roma"
        intent.mode = .addNow
        _ = try await intent.perform()

        let expenses = try await LocalExpenseRepository().fetchExpenses(for: me, in: .currentMonth)
        XCTAssertEqual(expenses.first?.category, .other)
        XCTAssertNotEqual(expenses.first?.categoryCorrectedByAI, true)
        XCTAssertEqual(calls.count, 0)
    }

    func testTheModelCategoryUpdatesTheExpenseAndRecordsItInHistory() async throws {
        let me = signIn()
        let saved = WalletCategoryChain.current
        defer { WalletCategoryChain.current = saved }
        WalletCategoryChain.current = chain(model: .builtIn(.entertainment))
        let payment = try WalletPayment.make(amount: 30, currencyCode: "PLN", merchant: "Teatr Roma", category: nil, paidAt: Date())
            .filed(under: .builtIn(.other), modelPending: true)
        let id = try await LogWalletPaymentIntent.save(payment, userId: me)

        for _ in 0..<2 {
            await LogWalletPaymentIntent.correctCategory(for: payment, expenseId: id, userId: me)
        }

        let expenseRows = try await LocalExpenseRepository().fetchExpenses(ids: [id])
        let expense = try XCTUnwrap(expenseRows.first)
        XCTAssertEqual(expense.category, .entertainment)
        XCTAssertEqual(expense.categoryCorrectedByAI, true)
        let history = try await ActivityStore().history(forExpense: id, userId: me)
        XCTAssertEqual(history.map(\.kind), [.walletCategoryCorrected])
        XCTAssertEqual(history.first?.previousCategoryLabel, "other")
        XCTAssertEqual(history.first?.categoryLabel, "entertainment")
    }

    func testRevertingTheCategoryPutsItBackAndKeepsTheModelOut() async throws {
        let me = signIn()
        let saved = WalletCategoryChain.current
        defer { WalletCategoryChain.current = saved }
        WalletCategoryChain.current = chain(model: .builtIn(.entertainment))
        let payment = try WalletPayment.make(amount: 30, currencyCode: "PLN", merchant: "Teatr Roma", category: nil, paidAt: Date())
            .filed(under: .builtIn(.other), modelPending: true)
        let id = try await LogWalletPaymentIntent.save(payment, userId: me)
        await LogWalletPaymentIntent.correctCategory(for: payment, expenseId: id, userId: me)

        let reverted = await services.expenseStore.revertWalletCorrection(id: id, userId: me, field: .category)
        XCTAssertTrue(reverted)
        await LogWalletPaymentIntent.correctCategory(for: payment, expenseId: id, userId: me)

        let expenseRows = try await LocalExpenseRepository().fetchExpenses(ids: [id])
        let expense = try XCTUnwrap(expenseRows.first)
        XCTAssertEqual(expense.category, .other)
        XCTAssertNotEqual(expense.categoryCorrectedByAI, true)
        let again = await services.expenseStore.revertWalletCorrection(id: id, userId: me, field: .category)
        XCTAssertFalse(again)
    }

    func testAnEditBeforeTheModelAnswersKeepsTheMembersCategory() async throws {
        let me = signIn()
        let saved = WalletCategoryChain.current
        defer { WalletCategoryChain.current = saved }
        WalletCategoryChain.current = chain(model: .builtIn(.entertainment))
        let payment = try WalletPayment.make(amount: 30, currencyCode: "PLN", merchant: "Teatr Roma", category: nil, paidAt: Date())
            .filed(under: .builtIn(.other), modelPending: true)
        let id = try await LogWalletPaymentIntent.save(payment, userId: me)
        let repository = LocalExpenseRepository()
        let rows = try await repository.fetchExpenses(ids: [id])
        var edited = try XCTUnwrap(rows.first)
        edited.category = .health
        _ = try await repository.update(edited)

        await LogWalletPaymentIntent.correctCategory(for: payment, expenseId: id, userId: me)

        let expenseRows = try await repository.fetchExpenses(ids: [id])
        let expense = try XCTUnwrap(expenseRows.first)
        XCTAssertEqual(expense.category, .health)
    }

    func testTurningSmartSuggestionsOffKeepsKeywordCategoryAndSkipsTheModel() async throws {
        let me = signIn()
        let saved = WalletCategoryChain.current
        let wasOn = AppPreferences.smartApplePaySuggestions
        defer {
            WalletCategoryChain.current = saved
            AppPreferences.smartApplePaySuggestions = wasOn
        }
        AppPreferences.smartApplePaySuggestions = false
        WalletCategoryChain.current = chain(remembered: ExpenseCategory.shopping.rawValue)

        let intent = LogWalletPaymentIntent()
        intent.amount = 30
        intent.currencyCode = "PLN"
        intent.merchant = "Żabka"
        intent.mode = .addNow
        _ = try await intent.perform()

        let expenses = try await LocalExpenseRepository().fetchExpenses(for: me, in: .currentMonth)
        XCTAssertEqual(expenses.first?.category, .groceries)
    }

    func testAPendingModelPickIsDroppedWhenSmartSuggestionsAreOff() async throws {
        let me = signIn()
        let saved = WalletCategoryChain.current
        let wasOn = AppPreferences.smartApplePaySuggestions
        defer {
            WalletCategoryChain.current = saved
            AppPreferences.smartApplePaySuggestions = wasOn
        }
        WalletCategoryChain.current = chain(model: .builtIn(.entertainment))
        let payment = try WalletPayment.make(amount: 30, currencyCode: "PLN", merchant: "Teatr Roma", category: nil, paidAt: Date())
            .filed(under: .builtIn(.other), modelPending: true)
        let id = try await LogWalletPaymentIntent.save(payment, userId: me)
        PendingWalletCategoryCorrection.remember(payment, expenseId: id, userId: me)
        AppPreferences.smartApplePaySuggestions = false

        await PendingWalletCategoryCorrection.resumePending(userId: me)
        // Turned back on, the dropped entry must not come back to life.
        AppPreferences.smartApplePaySuggestions = true
        await PendingWalletCategoryCorrection.resumePending(userId: me)

        let rows = try await LocalExpenseRepository().fetchExpenses(ids: [id])
        XCTAssertEqual(rows.first?.category, .other)
    }

    func testTheActionsCategoryWinsOverTheChain() async throws {
        let me = signIn()
        let saved = WalletCategoryChain.current
        defer { WalletCategoryChain.current = saved }
        WalletCategoryChain.current = chain(remembered: ExpenseCategory.shopping.rawValue)

        let intent = LogWalletPaymentIntent()
        intent.amount = 30
        intent.currencyCode = "PLN"
        intent.merchant = "Żabka"
        intent.category = .health
        intent.mode = .addNow
        _ = try await intent.perform()

        let expenses = try await LocalExpenseRepository().fetchExpenses(for: me, in: .currentMonth)
        XCTAssertEqual(expenses.first?.category, .health)
    }

    func testFilingUnderACustomCategoryKeepsOtherAsTheBuiltIn() throws {
        let payment = try WalletPayment.make(amount: 5, currencyCode: "PLN", merchant: "Żabka", category: nil, paidAt: Date())
            .filed(under: .custom(coffee))
        XCTAssertEqual(payment.category, .other)
        XCTAssertEqual(payment.spendCategory, .custom(coffee))
    }

    func testAnAskNotificationFromBeforeCustomCategoriesStillDecodes() throws {
        let json = #"{"money":{"amountMinor":400,"currencyCode":"EUR"},"merchant":"Starbucks","category":"dining","paidAt":0}"#
        let payment = try JSONDecoder().decode(WalletPayment.self, from: Data(json.utf8))
        XCTAssertNil(payment.customCategory)
        XCTAssertEqual(payment.spendCategory, .builtIn(.dining))
    }

    func testSavingAnExpenseTeachesItsMerchantButAWalletGuessDoesNot() async throws {
        let me = signIn()
        let store = services.expenseStore
        _ = try await store.addPersonal(
            amountMinor: 500, category: .health, merchant: "Teatr Roma \(me.uuidString)", note: nil,
            spentAt: Date(), userId: me, reloads: false, source: .applePay
        )
        XCTAssertNil(MerchantCategoryMemory.standard.categoryId(for: "Teatr Roma \(me.uuidString)", userId: me))
        _ = try await store.addPersonal(
            amountMinor: 500, category: .entertainment, merchant: "Teatr Roma \(me.uuidString)", note: nil,
            spentAt: Date(), userId: me, reloads: false
        )
        XCTAssertEqual(
            MerchantCategoryMemory.standard.categoryId(for: "TEATR ROMA \(me.uuidString) 12", userId: me),
            ExpenseCategory.entertainment.rawValue
        )
    }

    func testAPendingModelPickResumesAndThenClears() async throws {
        let me = signIn()
        let saved = WalletCategoryChain.current
        defer { WalletCategoryChain.current = saved }
        WalletCategoryChain.current = chain(model: .builtIn(.entertainment))
        let payment = try WalletPayment.make(amount: 30, currencyCode: "PLN", merchant: "Teatr Roma", category: nil, paidAt: Date())
            .filed(under: .builtIn(.other), modelPending: true)
        let id = try await LogWalletPaymentIntent.save(payment, userId: me)
        PendingWalletCategoryCorrection.remember(payment, expenseId: id, userId: me)
        let pendingKey = "loam.pendingWalletCategory.\(me.uuidString.lowercased())"
        XCTAssertNotNil(UserDefaults.standard.data(forKey: pendingKey))

        await PendingWalletCategoryCorrection.resumePending(userId: me)

        XCTAssertNil(UserDefaults.standard.data(forKey: pendingKey), "The applied pick is still pending")

        let expenseRows = try await LocalExpenseRepository().fetchExpenses(ids: [id])
        XCTAssertEqual(expenseRows.first?.category, .entertainment)
        // A second resume must be a no-op once the pick has been applied.
        await PendingWalletCategoryCorrection.resumePending(userId: me)
        let again = try await LocalExpenseRepository().fetchExpenses(ids: [id])
        XCTAssertEqual(again.first?.category, .entertainment)
        XCTAssertEqual(again.first?.version, 2)
    }

    func testAmountProblemDescribesShapeOnly() {
        XCTAssertEqual(WalletPayment.amountProblem(nil), "nil")
        XCTAssertEqual(WalletPayment.amountProblem(0), "zero")
        XCTAssertEqual(WalletPayment.amountProblem(.nan), "nan")
        XCTAssertEqual(WalletPayment.amountProblem(-3), "negative")
        XCTAssertEqual(WalletPayment.amountProblem(0.004), "rounds_to_zero")
        XCTAssertEqual(WalletPayment.amountProblem(12.5), "usable")
    }
}
