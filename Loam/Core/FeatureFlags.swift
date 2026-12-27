/// Features that are built but switched off for every account, Pro included.
///
/// Ask Loam and the iMessage app aren't here: App Store builds leave their code out, which
/// `Loam/Config/Production.xcconfig` decides.
enum FeatureFlags {
    /// Apple Maps place search on the expense form and places shown on expenses. Separate from
    /// the merchant, which is plain text.
    static let places = false
}
