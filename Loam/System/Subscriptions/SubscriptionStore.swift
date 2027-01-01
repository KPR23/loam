import Foundation
import RevenueCat
import StoreKit
import Supabase

/// Loam Pro through RevenueCat. Apple processes the payment; RevenueCat validates
/// receipts and reports whether the `loam_pro` entitlement is active. RevenueCat
/// customers are keyed by the lowercase Supabase user ID so the backend can check
/// the same entitlement before it lets an account invite another connection.
@MainActor
final class SubscriptionStore: NSObject, ObservableObject, PurchasesDelegate {
    static let shared = SubscriptionStore()
    private var promotion = ProPurchaseIntent()
    private var activeAccount: UUID?
    static let entitlementId = "loam_pro"

    /// Free accounts may hold this many connections before inviting needs Pro.
    /// Joining someone else's code is always free, so this never limits invitees.
    nonisolated static let freeConnectionLimit = 1

    @Published private(set) var isPro = false {
        // Category customizations and the full set of app icons are Pro features, so they follow the plan.
        didSet {
            CategoryCustomizer.shared.isActive = isPro
            AppIconStore.shared.hasPro = isPro
        }
    }
    /// The demo shows everything Pro does, without a purchase.
    var isTryingDemo = false { didSet { updatePlan() } }
    private var hasEntitlement = false { didSet { updatePlan() } }
    @Published private(set) var customerInfo: CustomerInfo?
    /// False when no RevenueCat key is set for this build; everyone stays on the free plan.
    let isAvailable = Purchases.isConfigured

    /// `.none` until an identity is requested, and again after it fails so it is retried.
    private var requestedUserId: UUID?? = .none
    /// While another account loads, RevenueCat can still report the previous one.
    private var isSwitchingAccount = false
    /// Set while the paywall buys and celebrates. Applying Pro right away would take the "upgrade" row that
    /// presents the paywall off screen, and the paywall with it.
    private var holdsUpdates = false
    private var heldInfo: CustomerInfo?

    /// Call once at launch, before the store is created.
    static func configure() {
        guard !Purchases.isConfigured, let apiKey = Self.apiKey else { return }
        #if DEBUG
        Purchases.logLevel = .debug
        #endif
        Purchases.configure(with: .builder(withAPIKey: apiKey).build())
        // RevenueCat holds its delegate weakly. Install it before SwiftUI creates the root view.
        Purchases.shared.delegate = shared
    }

    override init() {
        super.init()
        guard isAvailable else { return }
        Task { [weak self] in
            for await info in Purchases.shared.customerInfoStream {
                guard let self else { return }
                self.receive(info)
            }
        }
    }

    /// Pass `nil` when signed out or in local demo mode, whose IDs are not real accounts.
    func identify(userId: UUID?) async {
        guard isAvailable, requestedUserId != .some(userId) else { return }
        promotion.accountChanged(to: userId)
        holdsUpdates = false
        heldInfo = nil
        requestedUserId = .some(userId)
        // Until this account's entitlement loads, it has none; a failed switch
        // must never leave it with the previous account's Pro.
        hasEntitlement = false
        customerInfo = nil
        isSwitchingAccount = true
        do {
            if let userId {
                let (info, _) = try await Purchases.shared.logIn(userId.uuidString.lowercased())
                guard requestedUserId == .some(userId) else { return }
                isSwitchingAccount = false
                apply(info)
                resumePromotion()
                // Purchases made before sign-in move to this account; let the backend see them.
                if hasEntitlement { await syncBackendEntitlement() }
            } else {
                let info = Purchases.shared.isAnonymous
                    ? try await Purchases.shared.customerInfo()
                    : try await Purchases.shared.logOut()
                guard requestedUserId == .some(nil) else { return }
                isSwitchingAccount = false
                apply(info)
            }
        } catch {
            // RevenueCat still reports the previous account, so its updates stay ignored
            // and this one stays on Free until a retry succeeds (the app retries on foreground).
            if requestedUserId == .some(userId) { requestedUserId = .none }
            LoamErrorCapture.capture("subscriptions.identify_failed")
        }
    }

    func setActiveAccount(_ id: UUID?) {
        activeAccount = id
        resumePromotion()
    }

    nonisolated func purchases(_: Purchases, readyForPromotedProduct product: StoreProduct,
                               purchase startPurchase: @escaping StartPurchaseBlock) {
        Task { @MainActor in
            promotion.receive(product.productIdentifier, start: startPurchase)
            resumePromotion()
        }
    }

    private func resumePromotion() {
        guard isAvailable, let id = activeAccount, !isSwitchingAccount, requestedUserId == .some(id),
              Purchases.shared.appUserID == id.uuidString.lowercased(),
              let start = promotion.take(for: id, alreadyPro: isPro) else { return }
        // customerInfoStream is the single source of grants, including deferred approvals.
        start { [weak self] _, _, error, cancelled in
            guard let self else { return }
            self.promotion.finish()
            guard !cancelled, let error, self.requestedUserId == .some(id) else { return }
            switch error as? RevenueCat.ErrorCode {
            case .purchaseCancelledError?: break
            case .paymentPendingError?:
                ToastCenter.shared.show(.info(String(localized: "Your purchase is waiting for approval.")))
            default:
                ToastCenter.shared.showError(String(localized: "Purchase didn't go through."))
            }
        }
    }

    func holdUpdates() {
        holdsUpdates = true
    }

    func releaseUpdates() {
        holdsUpdates = false
        guard let info = heldInfo else { return }
        heldInfo = nil
        receive(info)
    }

    private func receive(_ info: CustomerInfo) {
        guard !isSwitchingAccount else { return }
        if holdsUpdates {
            heldInfo = info
        } else {
            apply(info, syncOnGrant: true)
        }
    }

    /// Called by the paywall after a purchase or restore.
    func didUpdate(_ info: CustomerInfo) async {
        apply(info)
        await syncBackendEntitlement()
    }

    /// Asks the backend to re-read this account's entitlement from RevenueCat, so an
    /// invite works right after a purchase instead of waiting for the webhook.
    func syncBackendEntitlement() async {
        guard case .some(.some) = requestedUserId, let client = SupabaseClientProvider.shared else { return }
        do {
            try await client.functions.invoke("sync-pro-entitlement")
        } catch {
            LoamErrorCapture.capture("subscriptions.backend_sync_failed")
        }
    }

    /// The subscription this Apple Account bought for a group, if any. People invited to one
    /// have a transaction of their own that isn't `.purchased`, so they can't invite.
    func ownedGroupProduct() async -> StoreProduct? {
        guard isAvailable else { return nil }
        for await result in StoreKit.Transaction.currentEntitlements {
            guard case .verified(let transaction) = result,
                  transaction.ownershipType == .purchased,
                  transaction.purchasedQuantity > 1
            else { continue }
            return await Purchases.shared.products([transaction.productID]).first
        }
        return nil
    }

    /// Opens Apple's offer code sheet. Once the code is redeemed, RevenueCat reports the
    /// new entitlement through `customerInfoStream`, which `apply` picks up.
    func presentCodeRedemption() {
        guard isAvailable else { return }
        Purchases.shared.presentCodeRedemptionSheet()
    }

    /// `syncOnGrant` is only for stream updates: `identify` and `didUpdate` sync the backend
    /// themselves, so they must not send a second request for the same change.
    private func apply(_ info: CustomerInfo, syncOnGrant: Bool = false) {
        let wasPro = hasEntitlement
        customerInfo = info
        hasEntitlement = info.entitlements.active[Self.entitlementId] != nil
        // Pro that arrives while signed in (a redeemed code) reaches the backend right away.
        if syncOnGrant, hasEntitlement, !wasPro, case .some(.some) = requestedUserId {
            Task { await syncBackendEntitlement() }
        }
    }

    private func updatePlan() {
        let unlocked = hasEntitlement || isTryingDemo
        if isPro != unlocked { isPro = unlocked }
    }

    private static var apiKey: String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "REVENUECAT_API_KEY") as? String,
              !value.isEmpty
        else { return nil }
        return value
    }
}

/// Keep only the most recent App Store selection in memory while sign-in or unlocking finishes.
@MainActor
struct ProPurchaseIntent {
    private var pending: StartPurchaseBlock?
    /// The signed-in account. Kept apart from `requestedUserId`, which a failed RevenueCat login
    /// resets: a selection made then must still belong to that account.
    private var owner: UUID?
    private var purchasing = false

    mutating func receive(_ product: String, start: @escaping StartPurchaseBlock) {
        guard !purchasing, ["loam_pro_monthly", "loam_pro_yearly"].contains(product) else { return }
        pending = start
    }

    mutating func accountChanged(to id: UUID?) {
        if let owner, owner != id { pending = nil }
        owner = id
    }

    mutating func take(for id: UUID, alreadyPro: Bool) -> StartPurchaseBlock? {
        guard let start = pending else { return nil }
        pending = nil
        guard !alreadyPro, owner == nil || owner == id else { return nil }
        purchasing = true
        return start
    }

    mutating func finish() { purchasing = false }
}
