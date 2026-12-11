import SwiftUI
import UIKit

/// Introduces the Apple Pay automation in two short pages, then shows how to set it up. iOS
/// doesn't let an app create a personal automation itself, so the setup screen takes the user to
/// Shortcuts with as few steps as each iOS version and build allows.
struct ApplePayAutomationView: View {
    @State private var page = 0
    @State private var showsSetup = false
    /// Coming back from the setup steps shows the intro again; count it once.
    @State private var reportedView = false

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                ApplePayIntroPage(
                    title: "Pay with Apple Pay.\nLoam adds the expense automatically.",
                    subtitle: "Each card payment becomes an expense by itself, with the category already picked."
                ) {
                    ApplePayIntroHero()
                }
                .tag(0)

                ApplePayIntroPage(
                    title: "Apple's Shortcuts app passes each payment to Loam",
                    subtitle: "You set it up once. Loam only sees the amount and the shop, never your card."
                ) {
                    ApplePayFlowIllustration()
                }
                .tag(1)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .animation(.snappy, value: page)

            ApplePayPageDots(count: 2, current: page)
                .padding(.bottom, 16)

            ApplePayPrimaryButton(page == 0 ? "Next" : "Set it up") {
                if page == 0 {
                    page = 1
                } else {
                    showsSetup = true
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
        }
        .background(HomeTheme.background.ignoresSafeArea())
        .navigationTitle("Apple Pay")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .navigationDestination(isPresented: $showsSetup) {
            ApplePaySetupView()
        }
        .onAppear {
            guard !reportedView else { return }
            reportedView = true
            Telemetry.capture(.applePayIntroViewed)
        }
    }
}

// MARK: - Setup steps

/// Numbered steps with a small drawing of each Shortcuts screen, what Loam can and can't see, and
/// the button that installs the ready-made shortcut (or opens Shortcuts) pinned at the bottom.
struct ApplePaySetupView: View {
    @EnvironmentObject private var pushStore: PushNotificationStore
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var shortcutsMissing = false
    @State private var reportedView = false

    /// Opens the Shortcuts app. It has no documented link to a new automation.
    static let shortcutsURL = URL(string: "shortcuts://")!
    static let shortcutsAppStoreURL = URL(string: "https://apps.apple.com/app/id915249334")!

    /// iOS 27 moved automations into the shortcut itself: a trigger is added from the shortcut's
    /// editor rather than from a separate Automation tab.
    private static var usesShortcutTriggers: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
    }

    /// Loam's ready-made shortcut: the Wallet "When card is tapped" trigger with Log Wallet Payment
    /// already wired to the Transaction. iOS 27 keeps a trigger inside the shortcut, so sharing it
    /// shares the whole setup. A shared action points at the build it was made with, so each
    /// environment sets its own link (`LOAM_APPLE_PAY_SHORTCUT_URL`); without one, or before iOS 27,
    /// the button opens Shortcuts and the manual steps show.
    static let presetShortcutURL: URL? = {
        let raw = (Bundle.main.object(forInfoDictionaryKey: "LOAM_APPLE_PAY_SHORTCUT_URL") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard raw.hasPrefix("https://") else { return nil }
        return URL(string: raw)
    }()

    /// The link to open, or nil when there is no preset for this build or iOS version.
    private static var presetURL: URL? { usesShortcutTriggers ? presetShortcutURL : nil }

    private struct Step {
        let text: LocalizedStringKey
        let illustration: ApplePayStepIllustration.Kind?
    }

    /// The by-hand setup for this iOS version: the main path without a ready-made shortcut, and
    /// the fallback behind "Didn't work?" with one.
    private static var manualSteps: [Step] {
        let done = Step(
            text: "That's it. Pay with Apple Pay and the expense shows up in Loam. Tap the notification to see it, change it or delete it.",
            illustration: .notification
        )
        if usesShortcutTriggers {
            return [
                Step(text: "Open **Shortcuts** and tap **+** to start a new shortcut.", illustration: nil),
                Step(text: "Add Wallet's **When card is tapped** step and switch on **Automation**. This lets it run by itself each time you pay.", illustration: .trigger),
                Step(text: "Add Loam's **Log Wallet Payment** action. Set **Amount** and **Merchant** to the payment's values and leave **Currency Code** empty.", illustration: .action),
                done,
            ]
        }
        return [
            Step(text: "Open **Shortcuts**, go to the **Automation** tab and tap **+**.", illustration: nil),
            Step(text: "Choose **Transaction**, pick your cards, and select **Run Immediately**.", illustration: .cards),
            Step(text: "Tap **Create New Shortcut** and add Loam's **Log Wallet Payment** action. Set **Amount** and **Merchant** to the payment's values and leave **Currency Code** empty.", illustration: .action),
            done,
        ]
    }

    @State private var showsManualSteps = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if Self.presetURL != nil {
                    quickSetup
                    ApplePayPrivacyCard()
                    manualFallback
                } else {
                    stepList(Self.manualSteps)
                    ApplePayPrivacyCard()
                }

                if pushStore.permission == .notDetermined || pushStore.permission == .denied {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Turn on notifications to see each payment Loam adds and open it with one tap.")
                            .font(.subheadline)
                            .foregroundStyle(HomeTheme.secondary)
                        Button(pushStore.permission == .denied ? "Open iOS Settings" : "Allow notifications") {
                            if pushStore.permission == .denied {
                                if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                            } else {
                                Task { await pushStore.requestPermission() }
                            }
                        }
                        .font(.body.weight(.semibold))
                        .foregroundStyle(HomeTheme.accentFill)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(HomeTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .readableContentWidth()
        .safeAreaInset(edge: .bottom) {
            ApplePayPrimaryButton(
                Self.presetURL != nil ? "Install shortcut" : "Open Shortcuts",
                systemImage: Self.presetURL != nil ? "plus.app.fill" : "arrow.up.forward.app.fill"
            ) {
                let readyMade = Self.presetURL != nil
                openURL(Self.presetURL ?? Self.shortcutsURL) { accepted in
                    Telemetry.capture(.applePaySetupButtonTapped(readyMadeShortcut: readyMade, linkOpened: accepted))
                    if !accepted { shortcutsMissing = true }
                }
            }
            .accessibilityHint(Self.presetURL != nil
                ? "Adds Loam's ready-made Apple Pay shortcut in the Shortcuts app"
                : "Opens the Shortcuts app to create the automation")
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .background(HomeTheme.background.ignoresSafeArea())
        }
        .background(HomeTheme.background.ignoresSafeArea())
        .navigationTitle("How to set it up")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .alert("Shortcuts isn't installed", isPresented: $shortcutsMissing) {
            Button("Get Shortcuts") { openURL(Self.shortcutsAppStoreURL) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Get Apple's Shortcuts app from the App Store to set this up.")
        }
        .task { await pushStore.refreshPermission() }
        .onAppear {
            guard !reportedView else { return }
            reportedView = true
            Telemetry.capture(.applePaySetupViewed(readyMadeShortcut: Self.presetURL != nil))
        }
        // Coming back from Shortcuts or iOS Settings.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await pushStore.refreshPermission() } }
        }
    }

    /// With the ready-made shortcut, the only thing Shortcuts leaves to the user is switching
    /// Automation on (it's off for every added shortcut).
    private static var presetSteps: [Step] {
        [
            Step(text: "Tap **Install shortcut** below.", illustration: nil),
            Step(text: "In the Shortcuts app, tap **Add Shortcut**.", illustration: nil),
            Step(text: "Open the new shortcut.", illustration: nil),
            Step(text: "Turn on the automation: type \u{201C}Turn on automation\u{201D} in the Apple Intelligence field, or tap **Edit**, tap the first step and switch on **Automation**.", illustration: .trigger),
        ]
    }

    private var quickSetup: some View {
        stepList(Self.presetSteps)
            .padding(.top, 8)
    }

    private var manualFallback: some View {
        VStack(alignment: .leading, spacing: 20) {
            Button {
                if !showsManualSteps { Telemetry.capture(.applePayManualStepsOpened) }
                withAnimation(.snappy) { showsManualSteps.toggle() }
            } label: {
                HStack {
                    Text("Didn't work? Set it up by hand")
                    Spacer()
                    Image(systemName: "chevron.down")
                        .rotationEffect(.degrees(showsManualSteps ? 180 : 0))
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(HomeTheme.accentFill)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showsManualSteps {
                stepList(Self.manualSteps)
            }
        }
    }

    private func stepList(_ steps: [Step]) -> some View {
        VStack(alignment: .leading, spacing: 28) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 12) {
                        Text(verbatim: "\(index + 1)")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(HomeTheme.accentFill)
                            .frame(width: 26, height: 26)
                            .background(HomeTheme.accentFill.opacity(0.14), in: Circle())
                        Text(step.text)
                            .font(.body)
                            .foregroundStyle(HomeTheme.text)
                            .padding(.top, 2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    if let kind = step.illustration {
                        ApplePayStepIllustration(kind: kind)
                            .frame(maxWidth: .infinity)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
    }
}

// MARK: - Building blocks

/// What Loam receives and how to stop it, in plain words.
private struct ApplePayPrivacyCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label {
                Text("Safe and private")
                    .font(.headline)
            } icon: {
                Image(systemName: "lock.shield.fill")
                    .foregroundStyle(.green)
            }
            row("creditcard", "Loam gets only the amount and the shop's name. Never your card number.")
            row("iphone", "It runs on your iPhone and goes only to your own Loam account.")
            row("key", "The shortcut has no passwords or keys in it. It works only while you're signed in to Loam.")
            row("power", "Turn it off any time in Shortcuts: switch off the automation, or delete it.")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HomeTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func row(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(HomeTheme.secondary)
                .frame(width: 22)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(HomeTheme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ApplePayIntroPage<Art: View>: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    @ViewBuilder let art: () -> Art

    var body: some View {
        // Scrolls only when the text is too large to fit, such as at accessibility sizes.
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 14) {
                    Text(title)
                        .font(.system(.title, design: .rounded).weight(.bold))
                        .foregroundStyle(HomeTheme.text)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 24)
                    Text(subtitle)
                        .font(.body)
                        .foregroundStyle(HomeTheme.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 16)
                    art()
                    Spacer(minLength: 16)
                }
                .padding(.horizontal, 24)
                .frame(minHeight: proxy.size.height)
            }
            .readableContentWidth()
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

private struct ApplePayPrimaryButton: View {
    let title: LocalizedStringKey
    var systemImage: String?
    let action: () -> Void

    init(_ title: LocalizedStringKey, systemImage: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            // Drawn by hand to match the rest of Loam's prominent buttons.
            HStack(spacing: 8) {
                if let systemImage { Image(systemName: systemImage) }
                Text(title)
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(HomeTheme.accentFill, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct ApplePayPageDots: View {
    let count: Int
    let current: Int

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<count, id: \.self) { index in
                Circle()
                    .fill(index == current ? HomeTheme.text : HomeTheme.tertiary)
                    .frame(width: 7, height: 7)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A sample payment, drawn in the user's own currency and Dining category.
private enum ApplePaySample {
    static var amount: String {
        Decimal(string: "18.50")!.formatted(.currency(code: AppPreferences.defaultCurrencyCode))
    }
    static var merchant: String { String(localized: "Corner Café") }
    static let category = ExpenseCategory.dining
}

/// Loam's notification for a logged payment.
private struct ApplePayNotificationMock: View {
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ApplePayLoamGlyph(size: 38)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(verbatim: "Loam")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("now")
                        .font(.caption)
                        .foregroundStyle(HomeTheme.secondary)
                }
                Text("Added \(ApplePaySample.merchant), \(ApplePaySample.amount)")
                    .font(.subheadline)
                Text("Tap to see or change it.")
                    .font(.subheadline)
                    .foregroundStyle(HomeTheme.secondary)
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 16, y: 6)
    }
}

/// A stand-in for Loam's icon inside the drawings.
private struct ApplePayLoamGlyph: View {
    let size: CGFloat

    var body: some View {
        Image(systemName: "wave.3.right")
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                LinearGradient(colors: [HomeTheme.solidAccent.opacity(0.8), HomeTheme.solidAccent], startPoint: .top, endPoint: .bottom),
                in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            )
    }
}

/// Page 1: Loam's notification floating over a tap-to-pay glyph.
private struct ApplePayIntroHero: View {
    var body: some View {
        ZStack(alignment: .top) {
            Circle()
                .fill(HomeTheme.accentFill.opacity(0.12))
                .frame(width: 240, height: 240)
                .overlay {
                    Image(systemName: "iphone.radiowaves.left.and.right")
                        .font(.system(size: 96, weight: .light))
                        .foregroundStyle(HomeTheme.accentFill)
                }
                .padding(.top, 70)
            ApplePayNotificationMock()
                .frame(maxWidth: 340)
        }
        .accessibilityHidden(true)
    }
}

/// Page 2: the Apple Pay payment travels through Shortcuts and lands in Loam as an expense.
private struct ApplePayFlowIllustration: View {
    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "wallet.pass.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(Color.black, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "Apple Pay")
                        .font(.subheadline.weight(.semibold))
                    Text(verbatim: "\(ApplePaySample.merchant) −\(ApplePaySample.amount)")
                        .font(.subheadline)
                        .foregroundStyle(HomeTheme.secondary)
                }
                Spacer()
            }
            .padding(14)
            .background(HomeTheme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

            HStack(spacing: 8) {
                Image(systemName: "arrow.down")
                Image(systemName: "square.2.layers.3d.fill")
                Text("Shortcuts")
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(HomeTheme.secondary)
            .padding(.vertical, 4)

            VStack(spacing: 14) {
                Text("Today")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(HomeTheme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 12) {
                    CategoryIconTile(systemImage: ApplePaySample.category.systemImage, color: ApplePaySample.category.color, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: ApplePaySample.merchant)
                            .font(.body.weight(.semibold))
                        Text(verbatim: ApplePaySample.category.displayName)
                            .font(.subheadline)
                            .foregroundStyle(HomeTheme.secondary)
                    }
                    Spacer()
                    Text(verbatim: ApplePaySample.amount)
                        .font(.body.weight(.semibold).monospacedDigit())
                }
            }
            .padding(16)
            .background(HomeTheme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(HomeTheme.accentFill.opacity(0.35), lineWidth: 1.5)
            )
        }
        .frame(maxWidth: 360)
        .accessibilityHidden(true)
    }
}

/// Simplified drawings of the Shortcuts screens each step refers to.
private struct ApplePayStepIllustration: View {
    enum Kind { case trigger, cards, action, notification }
    let kind: Kind

    var body: some View {
        Group {
            switch kind {
            case .trigger: trigger
            case .cards: cards
            case .action: action
            case .notification: ApplePayNotificationMock()
            }
        }
        .frame(maxWidth: 340)
    }

    private var trigger: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "wallet.pass.fill")
                    .foregroundStyle(.blue)
                Text("When card is tapped")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Image(systemName: "chevron.down.circle")
                    .foregroundStyle(.blue)
            }
            .padding(.vertical, 10)
            Divider()
            mockRow("Cards") { Text("Any Card").foregroundStyle(.blue) }
            Divider()
            mockRow("Automation", highlighted: true) { MockToggle(isOn: true) }
            Divider()
            mockRow("Notify") { MockToggle(isOn: false) }
        }
        .mockPanel()
    }

    private var cards: some View {
        VStack(spacing: 0) {
            Text("Cards")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            Divider()
            mockRow("Any Card") { Image(systemName: "checkmark").foregroundStyle(.blue) }
            Divider()
            mockRow("Debit card") { EmptyView() }
            Divider()
            mockRow("Credit card") { EmptyView() }
        }
        .mockPanel()
    }

    private var action: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                ApplePayLoamGlyph(size: 24)
                Text("Log Wallet Payment")
                    .font(.subheadline.weight(.semibold))
                Spacer()
            }
            .padding(.vertical, 10)
            Divider()
            mockRow("Amount") { MockVariable("Amount") }
            Divider()
            mockRow("Merchant") { MockVariable("Merchant") }
            Divider()
            mockRow("Currency Code") {
                Text("Empty").foregroundStyle(HomeTheme.tertiary)
            }
        }
        .mockPanel()
    }

    private func mockRow<Trailing: View>(
        _ title: LocalizedStringKey,
        highlighted: Bool = false,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack {
            Text(title)
            Spacer()
            trailing()
        }
        .font(.subheadline)
        .padding(.vertical, 10)
        .padding(.horizontal, 8)
        .background(highlighted ? HomeTheme.accentFill.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, -8)
    }
}

private struct MockToggle: View {
    let isOn: Bool

    var body: some View {
        Capsule()
            .fill(isOn ? Color.green : Color(.systemGray4))
            .frame(width: 44, height: 26)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle().fill(.white).padding(2.5)
            }
    }
}

private struct MockVariable: View {
    let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "wallet.pass")
            Text(title)
        }
        .font(.subheadline)
        .foregroundStyle(.blue)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private extension View {
    /// A rounded card that stands in for a Shortcuts screen.
    func mockPanel() -> some View {
        padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(HomeTheme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
    }
}
