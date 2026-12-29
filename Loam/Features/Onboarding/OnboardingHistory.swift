import Foundation

/// Versions before onboarding kept no flag, so this looks for traces only earlier use leaves.
/// Keep it cheap and synchronous: it runs before the first signed-out screen is chosen.
enum OnboardingHistory {
    /// Not signs of use: onboarding's own flags (including its progress keys), and flags set on the very first launch.
    /// Keys under `loam.review.` (the App Store rating prompt's bookkeeping, written on the first launch
    /// and by any error toast) are skipped as well.
    private static let launchKeys: Set<String> = [
        OnboardingView.completedKey,
        "loam.demo.fixtures.removed",
        // Set at the first launch, for analytics' hours since install.
        "loam.installedAt",
        // Search's clean-up notes, written at the first launch whether or not anything was ever listed.
        "loam.spotlightCleanupPending",
        "loam.spotlightNotesCleared",
        "loam.spotlightDefaultIndexCleared",
    ]

    static func hasUsedLoam(
        defaults: UserDefaults = .standard,
        domain: String = Bundle.main.bundleIdentifier ?? "",
        hasStoredSession: () -> Bool = { SupabaseClientProvider.shared?.auth.currentSession != nil }
    ) -> Bool {
        // A session that couldn't be restored (expired while offline, say) stays in the keychain.
        if hasStoredSession() { return true }
        // Demo data, settings, split partners and analytics consent are all written through use.
        let saved = defaults.persistentDomain(forName: domain) ?? [:]
        return saved.keys.contains { key in
            key.hasPrefix("loam.") && !key.hasPrefix("loam.onboarding.") && !key.hasPrefix("loam.review.")
                && !launchKeys.contains(key)
        }
    }
}
