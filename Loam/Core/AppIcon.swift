import Foundation

/// An app icon people can pick under Settings > App icon. The raw value is the Icon Composer document in
/// `Loam/Resources`; `Design/brand/app-icons.py` draws them. A new icon also goes in
/// `LOAM_ALTERNATE_APP_ICONS` in the xcconfig files, or iOS won't offer it.
enum AppIcon: String, CaseIterable, Identifiable {
    case cream = "AppIcon"
    case coral = "AppIcon-Coral"
    case graphite = "AppIcon-Graphite"
    case lime = "AppIcon-Lime"
    case rose = "AppIcon-Pink"
    case forest = "AppIcon-Forest"
    case sky = "AppIcon-Sky"
    case blueprint = "AppIcon-Dev"
    case coralBlueprint = "AppIcon-RC"
    case confetti = "AppIcon-Confetti"

    var id: String { rawValue }

    /// How many expenses someone without Pro must have added or taken part in. An unlocked icon stays unlocked, so
    /// after a release a number here may go down but never up.
    var requiredExpenses: Int {
        switch self {
        case .cream, .coral, .graphite: 0
        case .lime: 10
        case .rose: 25
        case .forest: 50
        case .sky: 75
        case .blueprint: 100
        case .coralBlueprint: 250
        case .confetti: 500
        }
    }

    var title: String {
        switch self {
        case .cream: String(localized: "Cream", comment: "Name of an app icon color")
        case .coral: String(localized: "Coral", comment: "Name of an app icon color")
        case .graphite: String(localized: "Charcoal", comment: "Name of an app icon color")
        case .lime: String(localized: "Lime", comment: "Name of an app icon color")
        case .rose: String(localized: "Rose", comment: "Name of an app icon color")
        case .forest: String(localized: "Forest", comment: "Name of a dark green app icon")
        case .sky: String(localized: "Sky", comment: "Name of a light blue app icon")
        case .blueprint: String(localized: "Blueprint", comment: "Name of an app icon drawn like a technical blueprint")
        case .coralBlueprint: String(localized: "Coral blueprint", comment: "Name of an app icon drawn like a technical blueprint")
        case .confetti: String(localized: "Confetti", comment: "Name of an app icon with many colors")
        }
    }

    /// The picture of the icon in the picker. iOS can't load the icon itself as an image.
    var previewName: String { "\(rawValue)-Preview" }

    /// The icon this build installs with: the blueprints on Loam Dev and Loam RC, cream in the App Store app.
    static let primary: AppIcon = {
        let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        return (primary?["CFBundleIconName"] as? String).flatMap(AppIcon.init) ?? .cream
    }()

    /// The name iOS knows the icon by; nil is the one the app installs with.
    func alternateName(primary: AppIcon = .primary) -> String? {
        self == primary ? nil : rawValue
    }

    /// The icon the app installs with is always available, so there is a way back to it.
    func isUnlocked(expenseCount: Int, primary: AppIcon = .primary) -> Bool {
        self == primary || expenseCount >= requiredExpenses
    }

    /// The next icon to earn, or nil with every one unlocked.
    static func next(expenseCount: Int, primary: AppIcon = .primary) -> AppIcon? {
        allCases.first { !$0.isUnlocked(expenseCount: expenseCount, primary: primary) }
    }

    /// The hardest icon earned by going from one count to the other, or nil if none was.
    static func newlyUnlocked(from old: Int, to new: Int, primary: AppIcon = .primary) -> AppIcon? {
        allCases.last {
            !$0.isUnlocked(expenseCount: old, primary: primary) && $0.isUnlocked(expenseCount: new, primary: primary)
        }
    }
}
