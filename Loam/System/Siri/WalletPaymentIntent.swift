import AppIntents
import Foundation

/// How a Wallet payment reaches Loam.
enum WalletPaymentMode: String, AppEnum {
    /// Saves it straight away and posts a notification with Undo.
    case addNow
    /// Posts a notification with Add; nothing is saved until it's tapped. With notifications
    /// turned off it adds right away instead.
    case askFirst

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Mode"
    static var caseDisplayRepresentations: [WalletPaymentMode: DisplayRepresentation] = [
        .addNow: "Add right away",
        .askFirst: "Ask me first",
    ]
}

/// Meant for a Shortcuts "Transaction" automation: pass the Wallet transaction's Amount, its
/// Currency Code and the Merchant into this action, and turn on Run Immediately.
struct LogWalletPaymentIntent: AppIntent {
    static var title: LocalizedStringResource = "Log Wallet Payment"
    static var description = IntentDescription(
        "Adds a card payment to Loam as a personal expense. Use it in a Transaction automation and pass in the transaction's amount, currency code and merchant."
    )
    // Apple Pay often runs while the iPhone is still locked. This only adds an expense and
    // reads nothing back, so it doesn't need the device or App Lock unlocked.
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: "Amount")
    var amount: Double?

    @Parameter(title: "Currency Code")
    var currencyCode: String?

    @Parameter(title: "Merchant")
    var merchant: String?

    @Parameter(title: "Category", description: "Leave empty to pick one from the merchant.")
    var category: ExpenseCategory?

    @Parameter(title: "Mode", default: .addNow)
    var mode: WalletPaymentMode

    static var parameterSummary: some ParameterSummary {
        Summary("Log \(\.$amount) \(\.$currencyCode) at \(\.$merchant)") {
            \.$mode
            \.$category
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let services = AppServices.shared
        let userId = try await services.signedInUserId()
        let notifier = WalletPaymentNotifier.shared

        // A refund arrives as a negative amount; it isn't an expense.
        if let amount, amount < 0 {
            Telemetry.capture(.applePayPaymentReceived(mode: mode, result: .refundSkipped))
            return .result(dialog: "\(WalletPaymentText.refundSkipped)")
        }
        var payment: WalletPayment
        do {
            payment = try WalletPayment.make(
                amount: amount,
                currencyCode: currencyCode,
                merchant: merchant,
                category: category,
                paidAt: Date()
            )
        } catch let LoamIntentError.unsupportedCurrency(code) {
            let text = WalletPaymentText.unsupportedCurrency(code)
            Telemetry.capture(.applePayPaymentReceived(mode: mode, result: .unsupportedCurrency))
            await notifier.postProblem(title: merchant ?? String(localized: "Apple Pay payment"), body: text, userId: userId)
            return .result(dialog: "\(text)")
        } catch LoamIntentError.invalidAmount {
            // Wallet sometimes sends an empty amount; don't lose the payment, ask for it.
            Telemetry.capture(.applePayPaymentReceived(
                mode: mode, result: .missingAmount, diagnostics: .init(amount: amount, currencyCode: currencyCode, merchant: merchant)
            ))
            await notifier.postMissingAmount(merchant: merchant, userId: userId)
            return .result(dialog: "\(WalletPaymentText.missingAmount)")
        } catch {
            Telemetry.capture(.applePayPaymentReceived(
                mode: mode, result: .failed, diagnostics: .init(amount: amount, currencyCode: currencyCode, merchant: merchant)
            ))
            throw error
        }
        // No category in the automation: remembered, then keywords, then the on-device model.
        // With smart suggestions off, only the keyword guess `make` already made applies.
        if category == nil, AppPreferences.smartApplePaySuggestions, let merchant = payment.merchant {
            let picked = WalletCategoryChain.current.quickPick(merchant: merchant, userId: userId)
            payment = payment.filed(under: picked.category, modelPending: picked.needsModel)
        }
        // Without notifications there's nobody to ask: a Run Immediately automation can't
        // show a prompt, so the payment is added rather than lost.
        if mode == .askFirst, await notifier.canNotify() {
            let asked = await notifier.postAsk(payment, userId: userId)
            Telemetry.capture(.applePayPaymentReceived(
                mode: mode, result: asked ? .asked : .failed,
                diagnostics: asked ? nil : .init(amount: amount, currencyCode: currencyCode, merchant: merchant)
            ))
            return .result(dialog: "\(WalletPaymentText.askToAdd(payment))")
        }
        let id: UUID
        do {
            id = try await Self.save(payment, userId: userId)
        } catch {
            Telemetry.capture(.applePayPaymentReceived(
                mode: mode, result: .failed, diagnostics: .init(amount: amount, currencyCode: currencyCode, merchant: merchant)
            ))
            throw error
        }
        Telemetry.capture(.applePayPaymentReceived(mode: mode, result: .added))
        await notifier.postAdded(payment, expenseId: id, userId: userId)
        return .result(dialog: "\(WalletPaymentText.dialogAdded(payment))")
    }

    @MainActor
    static func save(_ payment: WalletPayment, userId: UUID) async throws -> UUID {
        let id = try await AppServices.shared.expenseStore.addPersonal(
            amountMinor: payment.money.amountMinor,
            currency: payment.money.currencyCode,
            category: payment.category,
            customCategory: payment.customCategory,
            merchant: payment.merchant,
            note: nil,
            spentAt: payment.paidAt,
            userId: userId,
            reloads: false,
            source: .applePay
        )
        if payment.merchant != nil, !LaunchEnvironment.isAutomatedTest, AppPreferences.smartApplePaySuggestions {
            // Remember first so a lock-screen run that is suspended mid-flight can finish when Loam opens.
            if payment.modelPending == true {
                PendingWalletCategoryCorrection.remember(payment, expenseId: id, userId: userId)
            }
            PendingWalletMerchantCorrection.remember(payment, expenseId: id, userId: userId)
            // Merchant and category each get their own background task. Sharing one meant the
            // category model often started after iOS had already cancelled the work.
            BackgroundTime.start("Correct Wallet merchant") {
                await correctMerchant(for: payment, expenseId: id, userId: userId)
                guard payment.modelPending == true else { return }
                BackgroundTime.start("Correct Wallet category") {
                    await correctCategory(for: payment, expenseId: id, userId: userId)
                }
            }
        }
        return id
    }

    /// Lets the on-device model file a payment the quick pick couldn't place. The expense is already
    /// saved, so this only updates it, once, while nobody has edited it.
    @MainActor
    static func correctCategory(
        for payment: WalletPayment,
        expenseId: UUID,
        userId: UUID,
        using pick: ((WalletPayment) async -> SpendCategory?)? = nil
    ) async {
        // Also drops a pick left pending from before the member turned smart suggestions off.
        guard payment.modelPending == true, let merchant = payment.merchant,
              AppPreferences.smartApplePaySuggestions,
              AppServices.shared.authSession.userId == userId else {
            PendingWalletCategoryCorrection.forget(expenseId: expenseId, userId: userId)
            return
        }
        // Already out of background time: keep the pending entry for when Loam is open again.
        guard !Task.isCancelled else { return }
        let answer: SpendCategory?
        if let pick {
            answer = await pick(payment)
        } else {
            answer = await WalletCategoryChain.current.modelPick(merchant: merchant, money: payment.money, userId: userId)
        }
        // A finished answer is applied even if cancellation races in afterwards; only a missing
        // answer while cancelled is left pending for a later resume.
        if answer == nil, Task.isCancelled { return }
        PendingWalletCategoryCorrection.forget(expenseId: expenseId, userId: userId)
        guard let picked = answer, picked != payment.spendCategory,
              AppServices.shared.authSession.userId == userId else { return }
        let correction = WalletCategoryCorrection(previous: payment.spendCategory, corrected: picked)
        await AppServices.shared.expenseStore.correctWalletCategory(id: expenseId, userId: userId, correction: correction, to: picked)
    }

    /// Tidies the merchant name of a saved payment, once, while nobody has changed it. A try in the
    /// background that finds nothing to change may only have run out of time, so the payment stays
    /// pending until `isLastTry`, which runs with Loam open.
    @MainActor
    static func correctMerchant(
        for payment: WalletPayment,
        expenseId: UUID,
        userId: UUID,
        isLastTry: Bool = false,
        using normalize: ((WalletPayment) async -> WalletTitleCorrection?)? = nil
    ) async {
        guard AppServices.shared.authSession.userId == userId else { return }
        // Also drops a name left pending from before the member turned smart suggestions off.
        guard AppPreferences.smartApplePaySuggestions else {
            PendingWalletMerchantCorrection.forget(expenseId: expenseId, userId: userId)
            return
        }
        let correction: WalletTitleCorrection?
        if let normalize {
            correction = await normalize(payment)
        } else {
            correction = await payment.merchantTitleCorrection(
                within: isLastTry ? OnDeviceCategoryModel.timeout : WalletPayment.backgroundNameTimeout
            )
        }
        guard AppServices.shared.authSession.userId == userId else { return }
        // The model can take a while; the member may have turned suggestions off meanwhile.
        guard AppPreferences.smartApplePaySuggestions else {
            PendingWalletMerchantCorrection.forget(expenseId: expenseId, userId: userId)
            return
        }
        guard !Task.isCancelled else { return }
        guard let correction else {
            if isLastTry { PendingWalletMerchantCorrection.giveUp(expenseId: expenseId, userId: userId) }
            return
        }
        // Offline, the name stays pending and is sent the next time Loam opens.
        PendingWalletMerchantCorrection.remember(payment, expenseId: expenseId, userId: userId, found: correction)
        if await AppServices.shared.expenseStore.correctWalletMerchant(id: expenseId, userId: userId, correction: correction) {
            PendingWalletMerchantCorrection.forget(expenseId: expenseId, userId: userId)
        }
    }
}
