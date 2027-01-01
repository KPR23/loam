import SwiftUI
import UIKit

struct AppSettingsView: View {
    @EnvironmentObject private var authSession: AuthSession

    var body: some View {
        List {
            Section {
                AppearancePicker()
                AccentColorPicker()
                AppIconRow()
            }
            .listRowCard()

            Section {
                LanguageRow()
                DefaultCurrencyRow()
                TimeZoneRow()
                if !authSession.usesDemoMode {
                    NotificationsRow()
                }
            }
            .listRowCard()

            if !authSession.usesDemoMode {
                Section {
                    AutoAcceptExpensesToggle()
                } footer: {
                    Text("Accept every expense a friend shares with you automatically, without reviewing it first.")
                }
                .listRowCard()
            }

            if let userId = authSession.userId, !authSession.usesDemoMode, SupabaseConfig.isConfigured {
                Section {
                    ReceiptAIToggle(userId: userId)
                } footer: {
                    Text("Receipt photos are sent to Loam's server and read by Google's Gemini model.")
                }
                .listRowCard()
            }

            if !authSession.usesDemoMode {
                Section {
                    SmartApplePayToggle()
                } footer: {
                    Text("Apple Pay payments pick a category from your past choices and Apple's on-device model, and tidy the shop's name. Turn off to keep the name from Wallet and a category from keywords only.")
                }
                .listRowCard()

                Section {
                    SpotlightToggle()
                } footer: {
                    Text("Find an expense from your iPhone's Search by name or shop. Search lists the months you've opened in Loam and is cleared while the app lock is on.")
                }
                .listRowCard()
            }

            Section {
                // The lock is kept for the whole device, so the demo leaves it as its owner set it.
                if !authSession.isTryingDemo { AppLockToggle() }
                if let userId = analyticsUserId(authSession) {
                    AnalyticsToggle(userId: userId)
                }
                if Telemetry.isCrashReportingAvailable {
                    CrashReportsToggle()
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if !authSession.isTryingDemo { AppLockFooter() }
                    if analyticsUserId(authSession) != nil {
                        Text("The usage analytics setting does not control subscription events sent by RevenueCat to PostHog, or the demo counts, which have no account or device ID.")
                    }
                    if Telemetry.isCrashReportingAvailable {
                        Text("Crash reports can include an installation ID.")
                    }
                }
            }
            .listRowCard()
        }
        .readableContentWidth()
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(HomeTheme.background)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AppearancePicker: View {
    @AppStorage("loam.appearance") private var appearance: AppAppearance = .system

    var body: some View {
        Picker(selection: $appearance) {
            ForEach(AppAppearance.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        } label: {
            ListRow("Appearance", symbol: appearance.symbol)
        }
        .pickerStyle(.menu)
        .tint(HomeTheme.secondary)
    }
}

private struct AccentColorPicker: View {
    @AppStorage("loam.accentColor") private var accentColor: AppAccentColor = .blue

    var body: some View {
        Picker(selection: $accentColor) {
            ForEach(AppAccentColor.allCases) { option in
                HStack(spacing: 8) {
                    Image(uiImage: option.menuDot).renderingMode(.original)
                    Text(option.title).foregroundStyle(HomeTheme.text)
                }
                .tag(option)
            }
        } label: {
            ListRow("Accent color", symbol: "paintbrush.pointed")
        }
        .pickerStyle(.menu)
        .tint(HomeTheme.secondary)
    }
}

private struct AppIconRow: View {
    private let store = AppIconStore.shared

    var body: some View {
        NavigationLink {
            AppIconPickerView()
        } label: {
            ListRow("App icon", symbol: "app.badge", value: store.current.title)
        }
    }
}

/// Loam follows the language iOS keeps for each app, so this opens Loam's page in Settings
/// instead of keeping a second choice of its own.
private struct LanguageRow: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        } label: {
            // Where the other rows show a chevron, this one shows that it leaves for the Settings app.
            ListRow("Language", symbol: "character.bubble", value: Self.currentLanguage) {
                Image(systemName: "arrow.up.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens Loam in the Settings app, where you can change its language")
    }

    private static var currentLanguage: String? {
        guard let code = Bundle.main.preferredLocalizations.first else { return nil }
        return Locale.current.localizedString(forIdentifier: code)?.capitalized(with: .current)
    }
}

private struct DefaultCurrencyRow: View {
    @AppStorage(AppPreferences.defaultCurrencyKey) private var defaultCurrency = "PLN"

    var body: some View {
        NavigationLink {
            DefaultCurrencySettingsView()
        } label: {
            ListRow("Default currency", symbol: "dollarsign.arrow.circlepath", value: AppPreferences.defaultCurrencyCode)
        }
    }
}

private struct TimeZoneRow: View {
    @AppStorage(AppPreferences.timeZoneKey) private var timeZoneIdentifier = ""

    var body: some View {
        NavigationLink {
            TimeZoneSettingsView()
        } label: {
            ListRow("Time zone", symbol: "globe", value: AppPreferences.timeZoneName(timeZoneIdentifier))
        }
    }
}

private struct NotificationsRow: View {
    @EnvironmentObject private var pushStore: PushNotificationStore

    var body: some View {
        NavigationLink {
            NotificationSettingsView()
        } label: {
            ListRow("Notifications", symbol: "bell.badge", value: detail)
        }
    }

    private var detail: String? {
        switch pushStore.permission {
        case .allowed: String(localized: "On")
        case .denied: String(localized: "Off")
        case .unknown, .notDetermined: nil
        }
    }
}

private struct AppLockToggle: View {
    @EnvironmentObject private var appLock: AppLock
    /// Redraws the accent-tinted controls when the accent changes in Settings.
    @AppStorage("loam.accentColor") private var accentColor: AppAccentColor = .blue

    /// "Face ID lock", or "Passcode lock" on its own key so a language can inflect it.
    private var lockTitle: LocalizedStringKey {
        switch appLock.method {
        case .passcode, .unavailable: "Passcode lock"
        default: "\(appLock.method.title) lock"
        }
    }

    var body: some View {
        Toggle(isOn: Binding(
            get: { appLock.isEnabled },
            set: { enabled in Task { await appLock.setEnabled(enabled) } }
        )) {
            ListRow(lockTitle, symbol: appLock.method.symbolName)
        }
        .tint(HomeTheme.accentFill)
        .disabled(appLock.isAuthenticating || (appLock.method == .unavailable && !appLock.isEnabled))
    }
}

private struct AppLockFooter: View {
    @EnvironmentObject private var appLock: AppLock

    var body: some View {
        if appLock.method == .unavailable {
            Text("Set a passcode in iOS Settings to lock Loam.")
        } else if appLock.method == .passcode {
            Text("Ask for your iPhone passcode whenever you open Loam.")
        } else {
            Text("Ask for \(appLock.method.title) whenever you open Loam.")
        }
    }
}

private struct AnalyticsToggle: View {
    let userId: UUID
    @State private var analyticsConsent = false
    /// Redraws the accent-tinted controls when the accent changes in Settings.
    @AppStorage("loam.accentColor") private var accentColor: AppAccentColor = .blue

    var body: some View {
        Toggle(isOn: $analyticsConsent) {
            ListRow("Share usage analytics", symbol: "chart.bar")
        }
        .tint(HomeTheme.accentFill)
        .task(id: userId) {
            analyticsConsent = Telemetry.hasAnalyticsConsent(for: userId)
        }
        .onChange(of: analyticsConsent) { _, granted in
            Telemetry.setAnalyticsConsent(granted, for: userId)
        }
    }
}

private struct ReceiptAIToggle: View {
    let userId: UUID
    @State private var allowed = false
    /// Redraws the accent-tinted controls when the accent changes in Settings.
    @AppStorage("loam.accentColor") private var accentColor: AppAccentColor = .blue

    var body: some View {
        Toggle(isOn: $allowed) {
            ListRow("Read receipts with AI", symbol: "doc.text.viewfinder")
        }
        .tint(HomeTheme.accentFill)
        .task(id: userId) {
            allowed = AppPreferences.receiptAIChoice(for: userId) == true
        }
        .onChange(of: allowed) { _, newValue in
            // Showing an unanswered choice as off must not count as answering it.
            if newValue || AppPreferences.receiptAIChoice(for: userId) != nil {
                AppPreferences.setReceiptAIChoice(newValue, for: userId)
            }
        }
    }
}

private struct SmartApplePayToggle: View {
    @AppStorage(AppPreferences.smartApplePayKey) private var enabled = true
    /// Redraws the accent-tinted controls when the accent changes in Settings.
    @AppStorage("loam.accentColor") private var accentColor: AppAccentColor = .blue

    var body: some View {
        Toggle(isOn: $enabled) {
            ListRow("Smart Apple Pay suggestions", symbol: "wand.and.stars")
        }
        .tint(HomeTheme.accentFill)
    }
}

private struct SpotlightToggle: View {
    @AppStorage(ExpenseSpotlight.preferenceKey) private var enabled = true
    @EnvironmentObject private var expenseStore: ExpenseStore
    /// Redraws the accent-tinted controls when the accent changes in Settings.
    @AppStorage("loam.accentColor") private var accentColor: AppAccentColor = .blue

    var body: some View {
        Toggle(isOn: $enabled) {
            ListRow("Show expenses in Search", symbol: "magnifyingglass")
        }
        .tint(HomeTheme.accentFill)
        .onChange(of: enabled) { _, newValue in
            if newValue {
                expenseStore.updateSpotlightIndex()
            } else {
                ExpenseSpotlight.removeAll()
            }
        }
    }
}

private struct CrashReportsToggle: View {
    @State private var enabled = Telemetry.crashReportsEnabled
    /// Redraws the accent-tinted controls when the accent changes in Settings.
    @AppStorage("loam.accentColor") private var accentColor: AppAccentColor = .blue

    var body: some View {
        Toggle(isOn: $enabled) {
            ListRow("Send crash reports", symbol: "ladybug")
        }
        .tint(HomeTheme.accentFill)
        .onChange(of: enabled) { _, newValue in
            Telemetry.setCrashReportsEnabled(newValue)
        }
    }
}

/// The account that can share usage analytics, or nil when the switch is hidden.
@MainActor
private func analyticsUserId(_ authSession: AuthSession) -> UUID? {
    guard let userId = authSession.userId, !authSession.usesDemoMode, Telemetry.isAnalyticsAvailable else { return nil }
    return userId
}
