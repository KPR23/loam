import SwiftUI
import UIKit

/// Explains the Apple Pay automation and takes the user to Shortcuts to set it up. iOS doesn't let
/// an app create a personal automation itself, so this is the shortest path there.
struct ApplePayAutomationView: View {
    @EnvironmentObject private var pushStore: PushNotificationStore
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var shortcutsMissing = false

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

    private static var steps: [LocalizedStringKey] {
        if presetURL != nil {
            return [
                "Tap Add Shortcut above, then Add Shortcut in Shortcuts.",
                "Open the new shortcut and turn on Automation. Shortcuts turns it off for every added shortcut.",
                "Pay with Apple Pay. The expense shows up in Loam right away.",
            ]
        }
        if usesShortcutTriggers {
            return [
                "In Shortcuts, tap + and start with Wallet's \u{201C}When card is tapped\u{201D} trigger. Keep Automation on.",
                "Below it, add Loam's Log Wallet Payment action.",
                "Set Amount and Merchant to the Transaction's values. Leave Currency Code empty.",
                "Pay with Apple Pay. The expense shows up in Loam right away.",
            ]
        }
        return [
            "In Shortcuts, open the Automation tab and tap +.",
            "Choose Transaction, pick your cards, and select Run Immediately.",
            "Tap Create New Shortcut and add Loam's Log Wallet Payment action.",
            "Set Amount and Merchant to the Transaction's values. Leave Currency Code empty.",
            "Pay with Apple Pay. The expense shows up in Loam right away.",
        ]
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    Image(systemName: "wave.3.right.circle.fill")
                        .font(.system(size: 52, weight: .regular))
                        .foregroundStyle(HomeTheme.accentFill)
                        .accessibilityHidden(true)
                    Text("Log Apple Pay payments")
                        .font(.system(.title2, design: .rounded).weight(.semibold))
                    Text("Pay with Apple Pay and the expense lands in Loam on its own, with the category already guessed. Wrong one? Tap Undo on the notification.")
                        .font(.subheadline)
                        .foregroundStyle(HomeTheme.secondary)
                    // In the list rather than pinned, so it never covers the steps or the tab bar.
                    Button {
                        openURL(Self.presetURL ?? Self.shortcutsURL) { accepted in
                            if !accepted { shortcutsMissing = true }
                        }
                    } label: {
                        // Drawn by hand: in a list row, a bordered prominent button hides its icon.
                        HStack(spacing: 8) {
                            Image(systemName: Self.presetURL != nil ? "plus.app.fill" : "arrow.up.forward.app.fill")
                            Text(Self.presetURL != nil ? "Add Shortcut" : "Open Shortcuts")
                        }
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(HomeTheme.accentFill, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 8)
                    .accessibilityHint(Self.presetURL != nil
                        ? "Adds Loam's ready-made Apple Pay shortcut in the Shortcuts app"
                        : "Opens the Shortcuts app to create the automation")
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }

            Section {
                ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 12) {
                        Text(verbatim: "\(index + 1)")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(HomeTheme.accentFill)
                            .frame(width: 24, height: 24)
                            .background(HomeTheme.accentFill.opacity(0.14), in: Circle())
                        Text(step)
                            .font(.body)
                            .foregroundStyle(HomeTheme.text)
                            .padding(.top, 1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .accessibilityElement(children: .combine)
                    .padding(.vertical, 2)
                }
            } header: {
                Text("Set it up once")
            } footer: {
                Text("Shortcuts runs it on this iPhone only. Your card details never reach Loam, just the amount and the merchant.")
            }
            .listRowBackground(HomeTheme.surface)

            if pushStore.permission == .notDetermined || pushStore.permission == .denied {
                Section {
                    Button(pushStore.permission == .denied ? "Open iOS Settings" : "Allow notifications") {
                        if pushStore.permission == .denied {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                        } else {
                            Task { await pushStore.requestPermission() }
                        }
                    }
                } footer: {
                    Text("Turn on notifications to see each payment Loam adds, and to undo it.")
                }
                .listRowBackground(HomeTheme.surface)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(HomeTheme.background.ignoresSafeArea())
        .navigationTitle("Apple Pay")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Shortcuts isn't installed", isPresented: $shortcutsMissing) {
            Button("Get Shortcuts") { openURL(Self.shortcutsAppStoreURL) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Get Apple's Shortcuts app from the App Store to set this up.")
        }
        .task { await pushStore.refreshPermission() }
        // Coming back from Shortcuts or iOS Settings.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await pushStore.refreshPermission() } }
        }
    }
}
