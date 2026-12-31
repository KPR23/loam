import SwiftUI
import CoreMotion
// Experimental covers buying a subscription for several people.
@_spi(Experimental) import RevenueCat

extension View {
    /// Presents the Loam Pro paywall. Its packages (yearly, monthly) and prices
    /// come from the current RevenueCat offering; the layout and copy live here.
    /// `onDismiss` runs once the sheet is fully gone, so it can present another one. `source` names the
    /// screen that opened it, for the paywall analytics events.
    func proPaywall(isPresented: Binding<Bool>, source: String, onDismiss: (() -> Void)? = nil) -> some View {
        modifier(ProPaywallModifier(isPresented: isPresented, source: source, onDismiss: onDismiss))
    }
}

private struct ProPaywallModifier: ViewModifier {
    @EnvironmentObject private var subscriptions: SubscriptionStore
    @Binding var isPresented: Bool
    let source: String
    let onDismiss: (() -> Void)?

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented, onDismiss: onDismiss) {
            Group {
                if subscriptions.isAvailable {
                    ProPaywallView(source: source)
                } else {
                    PurchasesUnavailableView()
                }
            }
            .environmentObject(subscriptions)
            .adaptiveSheetSizing(.form)
        }
    }
}

private struct ProPaywallView: View {
    let source: String
    @EnvironmentObject private var subscriptions: SubscriptionStore
    @Environment(\.dismiss) private var dismiss
    @State private var didUnlockPro = false

    @State private var packages: [Package] = []
    @State private var selectedId: String?
    /// How many people the subscription is for, the buyer included.
    @State private var chosenSeats = 1
    /// Packages whose introductory offer (free trial or pay up front) this Apple Account hasn't used yet.
    @State private var introEligibleIds: Set<String> = []
    @State private var isLoading = true
    @State private var isPurchasing = false
    @State private var isRestoring = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var selected: Package? {
        packages.first { $0.identifier == selectedId }
    }

    /// Seats sell only where the App Store allows it, which needs iOS 27.3 and "multiseat purchases" on in
    /// App Store Connect. Volume prices would need their own copy, so a plan that has them sells singly.
    private var sellsSeats: Bool {
        guard #available(iOS 27.3, *), let product = selected?.storeProduct else { return false }
        return product.supportsMultiSeatPurchase && product.multiSeatTieredPricing == nil && product.priceFormatter != nil
    }

    private var seats: Int { sellsSeats ? chosenSeats : 1 }

    private var isBusy: Bool { isPurchasing || isRestoring }

    private var selectedIntro: StoreProductDiscount? {
        guard let selected, introEligibleIds.contains(selected.identifier) else { return nil }
        return selected.storeProduct.introductoryDiscount
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 28) {
                    header

                    if packages.count > 1 {
                        VStack(spacing: 12) {
                            planPicker
                            if let yearlyHint {
                                yearlyHintPill(yearlyHint)
                            }
                        }
                    }

                    ProComparisonCard()

                    // Last, since few people buy for a group.
                    if sellsSeats {
                        seatPicker
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 16)
                .adaptiveColumn()
            }
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaInset(edge: .top, spacing: 0) { topFade }
            .safeAreaInset(edge: .bottom) { purchaseBar }
            .background(HomeTheme.background)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    SheetCloseButton { dismiss() }
                        .disabled(isBusy)
                }
            }
        }
        .interactiveDismissDisabled(isBusy)
        .task { await loadPackages() }
        .onAppear { Telemetry.capture(.paywallViewed(source: source)) }
        .onDisappear {
            // A purchase or restore is already in RevenueCat's events; this is only people who left.
            if !didUnlockPro { Telemetry.capture(.paywallDismissed(source: source)) }
        }
    }

    // MARK: Sections

    /// Fades the content out under the close button, as `purchaseBar` does at the bottom. The bar has no title or
    /// background of its own, so the heading was cut off at the sheet's edge.
    private var topFade: some View {
        Color.clear
            .frame(height: 1)
            .background {
                LinearGradient(
                    stops: [
                        .init(color: HomeTheme.background, location: 0),
                        .init(color: HomeTheme.background, location: 0.4),
                        .init(color: HomeTheme.background.opacity(0), location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea(edges: .top)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var header: some View {
        VStack(spacing: 10) {
            ProEmblem()
                .padding(.bottom, 14)

            Text("Get Loam Pro")
                .font(.system(size: 36, weight: .bold))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)

            Text("Share every bill, with everyone")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private var annualPackage: Package? {
        packages.first { $0.packageType == .annual }
    }

    private var isAnnualSelected: Bool {
        annualPackage != nil && selectedId == annualPackage?.identifier
    }

    /// Yearly's discount over Monthly. The introductory offer stays out of it: App Review rejects
    /// paywalls that show a trial more prominently than the price billed after it.
    private var yearlyHint: String? {
        guard let annualSavings else { return nil }
        return isAnnualSelected
            ? String(localized: "You save \(annualSavings)% with Yearly")
            : String(localized: "Save \(annualSavings)% with Yearly")
    }

    /// The segmented control can't color part of a label, so Yearly's discount sits below it.
    /// On Monthly it doubles as a shortcut to Yearly.
    private func yearlyHintPill(_ text: String) -> some View {
        Button {
            guard let annualPackage, !isAnnualSelected else { return }
            withAnimation(reduceMotion ? nil : .snappy) { selectedId = annualPackage.identifier }
        } label: {
            Text(text)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(HomeTheme.accent)
                .contentTransition(.opacity)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(HomeTheme.accent.opacity(0.12), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(LoamPressStyle())
        .allowsHitTesting(!isAnnualSelected && !isBusy)
        .accessibilityAddTraits(isAnnualSelected ? .isStaticText : [])
    }

    private var planPicker: some View {
        Picker("Plan", selection: $selectedId.animation(reduceMotion ? nil : .snappy)) {
            ForEach(packages, id: \.identifier) { package in
                Text(package.paywallTitle).tag(Optional(package.identifier))
            }
        }
        .pickerStyle(.segmented)
        .controlSize(.large)
        .disabled(isBusy)
        .onChange(of: selectedId) { oldValue, _ in
            if oldValue != nil { LoamFeedback.selection() }
        }
    }

    private var seatPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Apple's limit for one group is 100 people.
            Stepper(value: $chosenSeats, in: 1...100) {
                Text("\(chosenSeats) people")
                    .font(.body.weight(.semibold))
                    .contentTransition(.numericText())
            }
            .disabled(isBusy)
            Text("You pay for everyone and invite them after buying. Their App Store must be in the same country as yours.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var purchaseBar: some View {
        VStack(spacing: 12) {
            priceSummary

            Button {
                Task {
                    if let selected { await purchase(selected) } else { await loadPackages() }
                }
            } label: {
                ZStack {
                    Text(ctaTitle)
                        .contentTransition(.numericText())
                        .opacity(isPurchasing || isLoading ? 0 : 1)
                    if isPurchasing || isLoading {
                        ProgressView()
                            .tint(HomeTheme.background)
                            .accessibilityHidden(true)
                    }
                }
                .font(.system(.headline, design: .rounded))
                .foregroundStyle(HomeTheme.background)
                .frame(maxWidth: .infinity, minHeight: 58)
                .background(Color.primary, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(LoamPressStyle())
            .disabled(isLoading || isBusy)
            .accessibilityLabel(isPurchasing ? String(localized: "Purchasing") : ctaTitle)

            HStack(spacing: 20) {
                Button {
                    Task { await restore() }
                } label: {
                    if isRestoring {
                        ProgressView().controlSize(.mini)
                    } else {
                        Text("Restore Purchases")
                    }
                }
                .disabled(isBusy)

                // Short labels keep all three on one line on the smallest iPhones.
                Link("Terms", destination: LegalPages.termsOfUse)
                Link("Privacy", destination: LegalPages.privacyPolicy)
            }
            .padding(.top, 6)
            .font(.footnote.weight(.medium))
            .tint(.secondary)
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 4)
        // The bar's background stays full width; its controls line up with the column above.
        .adaptiveColumn()
        .background {
            // Content scrolls under the purchase bar and fades out rather than being cut off.
            HomeTheme.background
                .overlay(alignment: .top) {
                    LinearGradient(
                        colors: [HomeTheme.background.opacity(0), HomeTheme.background],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 32)
                    .offset(y: -32)
                    .allowsHitTesting(false)
                }
                .ignoresSafeArea(edges: .bottom)
        }
    }

    /// The price billed today leads, larger than anything else: the full price, or the
    /// introductory price for a pay-up-front offer. What renews after it sits right below.
    /// App Review requires that order of prominence.
    @ViewBuilder
    private var priceSummary: some View {
        if let selected {
            VStack(spacing: 4) {
                Text(headlinePrice(selected))
                    .font(.system(.title2, design: .rounded).weight(.bold))
                    .contentTransition(.numericText())
                Text(billingTerms(selected))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
            }
            .multilineTextAlignment(.center)
            .accessibilityElement(children: .combine)
        } else {
            Text(isLoading ? " " : "Couldn’t load plans. Check your connection and try again.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    // MARK: Copy

    private var ctaTitle: String {
        guard selected != nil else { return isLoading ? "" : String(localized: "Try Again") }
        return selectedIntro?.paymentMode == .freeTrial ? String(localized: "Start Free Trial") : String(localized: "Subscribe")
    }

    /// The price for everyone the plan is bought for.
    private func totalPrice(_ product: StoreProduct) -> String {
        groupPrice(product.price, of: product) ?? product.localizedPriceString
    }

    /// `nil` for one person, whose price the App Store already formats.
    private func groupPrice(_ price: Decimal, of product: StoreProduct) -> String? {
        guard seats > 1 else { return nil }
        return product.priceFormatter?.string(from: NSDecimalNumber(decimal: price * Decimal(seats)))
    }

    /// "99,99 zł/year": what each renewal charges.
    private func billedPrice(_ package: Package) -> String {
        let price = totalPrice(package.storeProduct)
        guard let period = package.billingPeriod else { return price }
        return String(localized: "\(price)/\(period)", comment: "A price and how often it's billed, e.g. 99,99 zł/year")
    }

    /// What the first charge is: the introductory price for a pay-up-front offer, else a renewal.
    private func headlinePrice(_ package: Package) -> String {
        if let intro = selectedIntro, intro.paymentMode == .payUpFront {
            let duration = intro.durationText
            let price = groupPrice(intro.price, of: package.storeProduct) ?? intro.localizedPriceString
            return String(localized: "\(price) for \(duration)", comment: "An introductory price and how long it lasts, e.g. 59,99 zł for 1 year")
        }
        return billedPrice(package)
    }

    private func billingTerms(_ package: Package) -> String {
        let product = package.storeProduct
        if let intro = selectedIntro {
            let price = totalPrice(product)
            let then = package.billingPeriod.map { String(localized: "\(price)/\($0)", comment: "A price and how often it's billed, e.g. 99,99 zł/year") } ?? price
            if intro.paymentMode == .payUpFront {
                return String(localized: "Then \(then). Renews until cancelled.", comment: "Under an introductory price: what each renewal charges")
            }
            let duration = intro.durationText
            return String(localized: "Free for \(duration), then \(then). Renews until cancelled.")
        }
        switch package.packageType {
        case .monthly:
            return String(localized: "Renews monthly until cancelled.")
        case .annual:
            if seats == 1, let perMonth = product.localizedPricePerMonth {
                return String(localized: "Billed yearly, about \(perMonth)/month. Renews until cancelled.")
            }
            return String(localized: "Renews yearly until cancelled.")
        default:
            if let period = package.billingPeriod { return String(localized: "Renews every \(period) until cancelled.") }
            return String(localized: "Renews until cancelled.")
        }
    }

    /// Whole-percent discount of the yearly plan over twelve monthly payments.
    private var annualSavings: Int? {
        guard let monthly = packages.first(where: { $0.packageType == .monthly })?.storeProduct.price,
              let annual = packages.first(where: { $0.packageType == .annual })?.storeProduct.price,
              monthly > 0
        else { return nil }
        let ratio = NSDecimalNumber(decimal: annual / (monthly * 12)).doubleValue
        let percent = Int(((1 - ratio) * 100).rounded(.down))
        return percent >= 5 ? percent : nil
    }

    // MARK: Purchasing

    private func loadPackages() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let offerings = try await Purchases.shared.offerings()
            // Pro is sold only as a subscription: a one-time package left in the offering never shows.
            packages = (offerings.current?.availablePackages ?? [])
                .filter { $0.storeProduct.productType == .autoRenewableSubscription }
                .sorted { $0.packageType.paywallOrder < $1.packageType.paywallOrder }
            await loadIntroEligibility()
            // Selected only once eligibility is known, so the price shown never flips from
            // the full price to an introductory one. Yearly is the best value, so it leads.
            selectedId = (packages.first { $0.packageType == .annual } ?? packages.first)?.identifier
        } catch {
            LoamErrorCapture.capture("subscriptions.offerings_failed")
        }
    }

    /// Free trials and pay-up-front offers are shown; pay-as-you-go needs its own copy.
    private func loadIntroEligibility() async {
        var eligible: Set<String> = []
        for package in packages where [.freeTrial, .payUpFront].contains(package.storeProduct.introductoryDiscount?.paymentMode) {
            let status = await Purchases.shared.checkTrialOrIntroDiscountEligibility(product: package.storeProduct)
            if status == .eligible { eligible.insert(package.identifier) }
        }
        introEligibleIds = eligible
    }

    private func purchase(_ package: Package) async {
        LoamFeedback.tap()
        isPurchasing = true
        defer { isPurchasing = false }
        do {
            // With more than one seat, the App Store then offers to invite the others.
            let result = seats > 1
                ? try await Purchases.shared.purchase(PurchaseParams.Builder(package: package).with(seats: seats).build())
                : try await Purchases.shared.purchase(package: package)
            guard !result.userCancelled else { return }
            LoamFeedback.success()
            didUnlockPro = true
            dismiss()
            await subscriptions.didUpdate(result.customerInfo)
        } catch {
            if (error as? ErrorCode) == .purchaseCancelledError { return }
            LoamErrorCapture.capture("subscriptions.purchase_failed")
            ToastCenter.shared.showError(Self.message(for: error, failure: String(localized: "Purchase didn't go through.")))
        }
    }

    private func restore() async {
        LoamFeedback.tap()
        isRestoring = true
        defer { isRestoring = false }
        do {
            let info = try await Purchases.shared.restorePurchases()
            if info.entitlements.active[SubscriptionStore.entitlementId] != nil {
                LoamFeedback.success()
                didUnlockPro = true
                dismiss()
                await subscriptions.didUpdate(info)
            } else {
                await subscriptions.didUpdate(info)
                ToastCenter.shared.show(.warning(String(localized: "This Apple Account has no Loam Pro purchase.")))
            }
        } catch {
            LoamErrorCapture.capture("subscriptions.restore_failed")
            ToastCenter.shared.showError(Self.message(for: error, failure: String(localized: "Couldn't restore purchases.")))
        }
    }

    /// RevenueCat's own wording is long and technical; these say what to do next.
    private static func message(for error: Error, failure: String) -> String {
        switch error as? ErrorCode {
        case .networkError?, .offlineConnectionError?: return UserFacingError.offline
        case .paymentPendingError?: return String(localized: "Your purchase is waiting for approval.")
        case .productAlreadyPurchasedError?: return String(localized: "You already have Loam Pro. Try Restore.")
        case .purchaseNotAllowedError?: return String(localized: "Purchases aren't allowed on this device.")
        case .purchaseInvalidError?, .invalidReceiptError?: return String(localized: "\(failure) Check your payment method.")
        case .storeProblemError?: return String(localized: "\(failure) The App Store had a problem. Try again.")
        case .productNotAvailableForPurchaseError?: return String(localized: "Loam Pro isn't available right now.")
        default: return String(localized: "\(failure) Try again.")
        }
    }
}

/// The paywall's hero: the PRO mark, floating gently and tilting with the phone.
/// Holds still with Reduce Motion.
private struct ProEmblem: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            let lift = sin(t * 1.1) * 2.5

            TiltingProMark(height: ProMark.baseSize.height)
                .shadow(color: .black.opacity(0.12), radius: 12 - lift, y: 10 - lift)
                .offset(y: -lift)
        }
        .frame(width: ProMark.baseSize.width + 24, height: ProMark.baseSize.height + 24)
        .accessibilityHidden(true)
    }
}

/// The app's PRO mark as a soft clay tile: a pale accent pill with puffy accent lettering.
/// `height` scales the whole mark; the paywall hero uses the full 40 pt.
struct ProMark: View {
    static let baseSize = CGSize(width: 90, height: 40)

    var height: CGFloat = baseSize.height

    var body: some View {
        let accent = HomeTheme.solidAccent
        let clay = Self.pastel(of: accent)
        let scale = height / Self.baseSize.height

        ZStack {
            // Thickness: a slightly darker copy just below the face.
            Capsule()
                .fill(Self.pastel(of: accent, whiteness: 0.72))
                .offset(y: 3 * scale)

            // Face: lit from the top left, shaded toward the bottom right, like soft plastic.
            Capsule()
                .fill(
                    clay
                        .shadow(.inner(color: .white.opacity(0.9), radius: 4 * scale, x: 2 * scale, y: 3 * scale))
                        .shadow(.inner(color: accent.opacity(0.28), radius: 6 * scale, x: -3 * scale, y: -4 * scale))
                )

            Text("PRO")
                .font(.system(size: 22 * scale, weight: .heavy, design: .rounded))
                .tracking(1.5 * scale)
                .foregroundStyle(
                    accent
                        .shadow(.inner(color: .white.opacity(0.55), radius: 1.5 * scale, x: scale, y: 1.5 * scale))
                        .shadow(.drop(color: accent.opacity(0.35), radius: 2 * scale, y: 2 * scale))
                )
        }
        .frame(width: Self.baseSize.width * scale, height: height)
    }

    /// The accent mixed toward white, for the clay body.
    static func pastel(of color: Color, whiteness: CGFloat = 0.84) -> Color {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        let mix = { (channel: CGFloat) in channel + (1 - channel) * whiteness }
        return Color(red: mix(red), green: mix(green), blue: mix(blue))
    }
}

/// The PRO mark, turning in 3D as the phone tilts, like a physical badge.
/// Holds still when Reduce Motion is on.
struct TiltingProMark: View {
    var height: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var tilt = DeviceTilt()

    var body: some View {
        ProMark(height: height)
            .rotation3DEffect(.degrees(tilt.pitch * 16), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
            .rotation3DEffect(.degrees(tilt.roll * 22), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
            .onAppear { if !reduceMotion { tilt.start() } }
            .onDisappear { tilt.stop() }
            .onChange(of: reduceMotion) { _, reduced in
                if reduced { tilt.stop() } else { tilt.start() }
            }
    }
}

/// How far the phone has tilted since it started being watched, from -1 to 1 on each axis.
/// The first reading is the rest position, so the badge starts flat however the phone is held.
@MainActor
final class DeviceTilt: ObservableObject {
    @Published private(set) var roll: Double = 0
    @Published private(set) var pitch: Double = 0

    private let manager = CMMotionManager()
    private var reference: CMAttitude?
    /// Radians of tilt that count as a full -1...1 swing.
    private static let range = 0.6

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        reference = nil
        manager.deviceMotionUpdateInterval = 1 / 60
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, let attitude = motion?.attitude else { return }
            MainActor.assumeIsolated { self.update(with: attitude) }
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        reference = nil
        roll = 0
        pitch = 0
    }

    private func update(with attitude: CMAttitude) {
        guard let reference else {
            reference = attitude.copy() as? CMAttitude
            return
        }
        attitude.multiply(byInverseOf: reference)
        let clamp = { (value: Double) in min(max(value / Self.range, -1), 1) }
        // Eases toward the reading, so sensor jitter doesn't shake the badge.
        roll += (clamp(attitude.roll) - roll) * 0.2
        pitch += (clamp(attitude.pitch) - pitch) * 0.2
    }
}

/// Free vs. Pro, one row per gated feature.
private struct ProComparisonCard: View {
    private static let columnWidth: CGFloat = 52

    var body: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 26) {
            GridRow {
                Text("Features")
                    .frame(maxWidth: .infinity, alignment: .leading)
                // The word sets the column's width: "Darmowy" is wider than the marks under it.
                Text("Free")
                    .fixedSize()
                    .frame(minWidth: Self.columnWidth)
                Text("Pro")
                    .foregroundStyle(HomeTheme.accent)
                    .fixedSize()
                    .frame(minWidth: Self.columnWidth)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)

            ForEach(ProFeature.all) { feature in
                GridRow {
                    Text(feature.title)
                        .font(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    mark(feature.free, tint: .secondary)
                        .frame(width: Self.columnWidth)
                    mark(feature.pro, tint: HomeTheme.accent)
                        .frame(width: Self.columnWidth)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(feature.accessibilityLabel)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 24)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(HomeTheme.background)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color(.separator).opacity(0.5), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func mark(_ availability: ProFeature.Availability, tint: Color) -> some View {
        switch availability {
        case .included:
            Image(systemName: "checkmark")
                .font(.body.weight(.semibold))
                .foregroundStyle(tint)
        case .missing:
            Image(systemName: "minus")
                .font(.body.weight(.semibold))
                .foregroundStyle(.tertiary)
        case .limit(let value):
            Text(value)
                .font(.system(.body, design: .rounded).weight(.semibold))
                .foregroundStyle(tint)
        }
    }
}

private struct ProFeature: Identifiable {
    enum Availability {
        case included, missing
        case limit(String)
    }

    let title: String
    let free: Availability
    let pro: Availability
    let accessibilityLabel: String

    var id: String { title }

    static let all = [
        ProFeature(
            title: String(localized: "Personal & shared expenses"),
            free: .included,
            pro: .included,
            accessibilityLabel: String(localized: "Personal and shared expenses: included on Free and Pro")
        ),
        ProFeature(
            title: String(localized: "Connections"),
            free: .limit("\(SubscriptionStore.freeConnectionLimit)"),
            pro: .limit("∞"),
            accessibilityLabel: String(localized: "Connections: \(SubscriptionStore.freeConnectionLimit) on Free, unlimited on Pro")
        ),
        ProFeature(
            title: String(localized: "Recurring expenses"),
            free: .missing,
            pro: .included,
            accessibilityLabel: String(localized: "Recurring expenses: Pro only")
        ),
        ProFeature(
            title: String(localized: "Notes on expenses"),
            free: .missing,
            pro: .included,
            accessibilityLabel: String(localized: "Notes on expenses: Pro only")
        ),
        ProFeature(
            title: String(localized: "Custom categories"),
            free: .missing,
            pro: .included,
            accessibilityLabel: String(localized: "Custom categories: Pro only")
        ),
    ]
}

private extension Package {
    var paywallTitle: String {
        switch packageType {
        case .monthly: String(localized: "plan-monthly", defaultValue: "Monthly", comment: "A plan's name on the paywall's plan switch")
        case .annual: String(localized: "plan-yearly", defaultValue: "Yearly", comment: "A plan's name on the paywall's plan switch")
        default: storeProduct.localizedTitle
        }
    }

    /// The length each renewal is billed for, as in "99,99 zł/year" or "29,99 zł/3 months".
    /// Read from the product, since the offering can gain packages without an app update.
    var billingPeriod: String? {
        guard let period = storeProduct.subscriptionPeriod else { return nil }
        let count = period.value
        switch period.unit {
        case .day: return String(localized: "billing-period-day \(count)", comment: "How often a plan is billed, after a price and a slash: day, 3 days")
        case .week: return String(localized: "billing-period-week \(count)", comment: "How often a plan is billed, after a price and a slash: week, 3 weeks")
        case .month: return String(localized: "billing-period-month \(count)", comment: "How often a plan is billed, after a price and a slash: month, 3 months")
        case .year: return String(localized: "billing-period-year \(count)", comment: "How often a plan is billed, after a price and a slash: year, 2 years")
        @unknown default: return nil
        }
    }
}

private extension StoreProductDiscount {
    /// "2 weeks", "1 year": the offer's whole length, to go inside a sentence.
    var durationText: String {
        var count = subscriptionPeriod.value * numberOfPeriods
        var unit = subscriptionPeriod.unit
        if unit == .day, count % 7 == 0 {
            count /= 7
            unit = .week
        }
        switch unit {
        case .week: return String(localized: "trial-length-week \(count)", comment: "A free trial's length inside a sentence: 1 week, 2 weeks")
        case .month: return String(localized: "trial-length-month \(count)", comment: "A free trial's length inside a sentence: 1 month, 3 months")
        case .year: return String(localized: "trial-length-year \(count)", comment: "A free trial's length inside a sentence: 1 year, 2 years")
        default: return String(localized: "trial-length-day \(count)", comment: "A free trial's length inside a sentence: 1 day, 3 days")
        }
    }
}

private extension PackageType {
    /// Cheapest commitment first, like the plan order on the App Store.
    var paywallOrder: Int {
        switch self {
        case .monthly: 0
        case .annual: 1
        default: 2
        }
    }
}

/// Opens Apple's invitation sheet for a group subscription this Apple Account bought.
@available(iOS 27.3, *)
struct GroupInviteButton: View {
    let product: StoreProduct
    @State private var invitationProduct: StoreProduct?

    var body: some View {
        Button { invitationProduct = product } label: {
            ProfileRow("Invite to your group", symbol: "person.badge.plus")
        }
        .multiSeatInvitationSheet(storeProduct: $invitationProduct) { result in
            guard case .failure = result else { return }
            LoamErrorCapture.capture("subscriptions.group_invite_failed")
            ToastCenter.shared.showError(String(localized: "Couldn't open invitations. Try again."))
        }
    }
}

private struct PurchasesUnavailableView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ContentUnavailableView(
                "Loam Pro isn’t available yet",
                systemImage: "sparkles",
                description: Text("Purchases aren’t set up in this build.")
            )
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// Marks a control that opens the paywall for accounts without Pro.
struct ProBadge: View {
    var body: some View {
        Text("PRO")
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(Color.accentColor)
            .background(Color.accentColor.opacity(0.15), in: Capsule())
            .accessibilityLabel("Requires Loam Pro")
    }
}
