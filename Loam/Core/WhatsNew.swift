import Foundation

struct WhatsNewItem: Identifiable {
    let symbol: String
    let title: LocalizedStringResource
    let detail: LocalizedStringResource

    var id: String { symbol }
}

struct WhatsNewRelease: Identifiable {
    let version: String
    let items: [WhatsNewItem]
    /// Adds a line about fixes and polish under the list.
    var mentionsFixes = true

    var id: String { version }
}

/// The releases one What's New screen announces, newest first.
struct WhatsNewUpdate: Identifiable {
    let releases: [WhatsNewRelease]

    init?(releases: [WhatsNewRelease]) {
        guard !releases.isEmpty else { return nil }
        self.releases = releases
    }

    var id: String { releases.map(\.version).joined(separator: "+") }
}

/// What the app shows once, after an update. To announce a release, add a `WhatsNewRelease` for its
/// version to `releases` (newest last) with each line's English text; Polish goes in
/// `Localizable.xcstrings` like any other string. A version with no entry shows nothing.
enum WhatsNew {
    static let lastSeenKey = "loam.whatsNew.lastSeenVersion"

    static let releases: [WhatsNewRelease] = [
        WhatsNewRelease(version: "1.2.2", items: [
            WhatsNewItem(
                symbol: "arrow.uturn.backward.circle",
                title: "Refunded expenses",
                detail: "Mark an expense as refunded. The other person gets a notification."
            ),
            WhatsNewItem(
                symbol: "square.grid.2x2",
                title: "Your own category for your share",
                detail: "Each person can file their share of a split expense under their own category."
            ),
            WhatsNewItem(
                symbol: "wave.3.right.circle",
                title: "Smarter Apple Pay",
                detail: "Categories learn from your past choices, and merchant names are tidier."
            ),
            WhatsNewItem(
                symbol: "storefront",
                title: "A field for the merchant",
                detail: "The merchant now has its own field next to the title."
            ),
            WhatsNewItem(
                symbol: "face.smiling",
                title: "Emoji profile picture",
                detail: "Pick an emoji or Memoji as your profile picture."
            ),
            WhatsNewItem(
                symbol: "calendar",
                title: "Home follows your expense",
                detail: "After you save an expense, Home jumps to the month it belongs to."
            ),
            WhatsNewItem(
                symbol: "map",
                title: "A quick start for new users",
                detail: "A short guide on first launch and a “First steps” card on Home."
            )
        ]),
        WhatsNewRelease(version: "1.2.3", items: [
            WhatsNewItem(
                symbol: "tag",
                title: "Categories that learn",
                detail: "Loam suggests the category you usually pick for a merchant, and one odd choice doesn’t change it."
            ),
            WhatsNewItem(
                symbol: "person.2",
                title: "Shared categories",
                detail: "Category history and AI corrections on shared expenses now carry over to the other person."
            ),
            WhatsNewItem(
                symbol: "percent",
                title: "Easier splits",
                detail: "“All on” shows the other person’s name, and with two people the second percentage fills in for you."
            ),
            WhatsNewItem(
                symbol: "character.cursor.ibeam",
                title: "Fields that select on tap",
                detail: "Tap a share or amount field and the whole value is selected, ready to type over."
            ),
            WhatsNewItem(
                symbol: "text.alignright",
                title: "Tidier expense details",
                detail: "Titles, merchants and notes now line up on the right edge."
            )
        ]),
        WhatsNewRelease(version: "1.2.4", items: [
            WhatsNewItem(
                symbol: "magnifyingglass",
                title: "Expenses in iPhone Search",
                detail: "Search for an expense from your Home Screen and tap it to open it in Loam."
            ),
            WhatsNewItem(
                symbol: "bolt",
                title: "A faster Home",
                detail: "Home shows a month you’ve already opened right away, then updates it."
            ),
            WhatsNewItem(
                symbol: "person.2",
                title: "Better shared expenses",
                detail: "Everyone on an expense has a name, and you can edit one even after removing a friend."
            ),
            WhatsNewItem(
                symbol: "bell",
                title: "Notifications in your language",
                detail: "Push notifications now use the same language as the app."
            ),
            WhatsNewItem(
                symbol: "hand.tap",
                title: "Handier messages",
                detail: "Short messages show at the bottom of the screen, and scrolling through days gives a light tap."
            )
        ])
    ]

    /// The version in Info.plist, such as "1.2.2".
    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    /// Every release this person hasn't seen, newest first: later than `lastSeen` and no later than the
    /// running version, so someone who skipped a release still hears about all of them. Empty when nothing is new.
    static func unseenReleases(
        lastSeen: String?,
        current: String,
        in releases: [WhatsNewRelease] = WhatsNew.releases
    ) -> [WhatsNewRelease] {
        releases
            .filter { isOrdered($0.version, before: current, orEqual: true) }
            .filter { release in lastSeen.map { isOrdered($0, before: release.version, orEqual: false) } ?? true }
            .sorted { isOrdered($1.version, before: $0.version, orEqual: false) }
    }

    /// The releases to show now, if any.
    static func pendingUpdate(defaults: UserDefaults = .standard) -> WhatsNewUpdate? {
        WhatsNewUpdate(releases: unseenReleases(lastSeen: defaults.string(forKey: lastSeenKey), current: currentVersion))
    }

    /// Records the running version so nothing older is announced again. A fresh install calls this when
    /// onboarding ends, since a new user has nothing to compare with; an update calls it as it shows the screen.
    static func markSeen(version: String = currentVersion, defaults: UserDefaults = .standard) {
        defaults.set(version, forKey: lastSeenKey)
    }

    private static func isOrdered(_ lhs: String, before rhs: String, orEqual: Bool) -> Bool {
        let order = lhs.compare(rhs, options: .numeric)
        return order == .orderedAscending || (orEqual && order == .orderedSame)
    }
}
