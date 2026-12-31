import SwiftUI
import UIKit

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
                    .background(HomeTheme.surface, in: HomeTheme.cardShape)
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
        .hidesTabBar()
        .alert("Shortcuts isn't installed", isPresented: $shortcutsMissing) {
            Button("Get Shortcuts") { openURL(Self.shortcutsAppStoreURL) }
                .keyboardShortcut(.defaultAction)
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
                    .frame(width: 20)
            }
            .labelStyle(.iconAndText)
            row("creditcard", "Loam gets only the amount and the shop's name. Never your card number.")
            row("iphone", "It runs on your iPhone and goes only to your own Loam account.")
            row("key", "The shortcut has no passwords or keys in it. It works only while you're signed in to Loam.")
            row("power", "Turn it off any time in Shortcuts: switch off the automation, or delete it.")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HomeTheme.surface, in: HomeTheme.cardShape)
        .accessibilityElement(children: .combine)
    }

    private func row(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(HomeTheme.secondary)
                .frame(width: 20)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(HomeTheme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
