import Foundation

/// Loam's own legal pages on the support site. App Review expects both a tap away
/// in the app, including next to every subscription purchase.
enum LegalPages {
    private static let base = Bundle.main.preferredLocalizations.first == "pl"
        ? "https://loamspend.com/pl/"
        : "https://loamspend.com/"

    static let privacyPolicy = URL(string: base + "privacy/")!
    static let termsOfUse = URL(string: base + "terms/")!
}
