import Foundation
import Observation
import Supabase
import UIKit

/// Which app icon is on, and how many expenses count toward unlocking the others. The server keeps the
/// highest count the account has reached, so deleting expenses or reinstalling never locks an icon again.
/// Loam Pro unlocks every icon right away.
@MainActor
@Observable
final class AppIconStore {
    static let shared = AppIconStore()

    private(set) var current: AppIcon
    /// The last count known for this account; 0 until one is known.
    private(set) var expenseCount = 0
    /// Follows the plan. Expenses keep counting underneath, for when Pro ends.
    var hasPro = false
    /// The next icon to earn, or nil with every one unlocked.
    var next: AppIcon? { hasPro ? nil : AppIcon.next(expenseCount: expenseCount) }
    #if DEBUG
    /// Set from Profile > Developer to try every icon. Real progress keeps counting underneath.
    var unlocksAllIcons: Bool {
        didSet { defaults.set(unlocksAllIcons, forKey: Self.unlocksAllKey) }
    }
    private static let unlocksAllKey = "loam.debug.unlockAllAppIcons"
    #endif
    private var userId: UUID?
    @ObservationIgnored private let defaults: UserDefaults

    /// `current` is only for tests, where picking an icon would show the system's alert.
    init(defaults: UserDefaults = .standard, current: AppIcon? = nil) {
        self.defaults = defaults
        #if DEBUG
        unlocksAllIcons = defaults.bool(forKey: Self.unlocksAllKey)
        #endif
        self.current = current ?? UIApplication.shared.alternateIconName.flatMap(AppIcon.init) ?? .primary
    }

    func isUnlocked(_ icon: AppIcon) -> Bool {
        #if DEBUG
        if unlocksAllIcons { return true }
        #endif
        // An icon picked with Pro stays on after Pro ends, so it doesn't show as locked.
        return hasPro || icon == current || icon.isUnlocked(expenseCount: expenseCount)
    }

    /// Loads the count and says so if it unlocked an icon. `userId` is nil when signed out or in demo mode.
    func refresh(userId: UUID?) async {
        use(userId)
        guard let userId, let client = SupabaseClientProvider.shared else { return }
        // Offline, or on a server without the function yet, the saved count stays.
        guard let count: Int = try? await client.rpc("app_icon_progress").execute().value,
              self.userId == userId, let unlocked = record(count, for: userId) else { return }
        // Not part of the caller's task: the count is saved now, so a closed screen must not drop the toast.
        Task { await announce(unlocked, to: userId) }
    }

    /// Checks again for the account already in use, after something other than the add form added to its
    /// count. Doesn't hold up the caller.
    func refreshSoon() {
        guard let userId else { return }
        Task { await refresh(userId: userId) }
    }

    /// Switches to `icon`. iOS shows its own message once it has.
    func select(_ icon: AppIcon) async {
        guard icon != current, isUnlocked(icon) else { return }
        do {
            try await UIApplication.shared.setAlternateIconName(icon.alternateName())
            current = icon
        } catch {
            LoamErrorCapture.capture("app_icon.change_failed")
            ToastCenter.shared.showError(String(localized: "Couldn’t change the app icon. Try again."))
        }
    }

    /// Switches to the account's saved count.
    func use(_ userId: UUID?) {
        guard userId != self.userId else { return }
        self.userId = userId
        expenseCount = userId.map { defaults.integer(forKey: Self.countKey($0)) } ?? 0
    }

    /// Saves the server's count and returns an icon it unlocked. The first count on a device unlocks
    /// quietly: those expenses are from before.
    func record(_ count: Int, for userId: UUID) -> AppIcon? {
        let known = defaults.object(forKey: Self.countKey(userId)) as? Int
        let most = max(count, known ?? 0)
        defaults.set(most, forKey: Self.countKey(userId))
        expenseCount = most
        return known.flatMap { AppIcon.newlyUnlocked(from: $0, to: most) }
    }

    /// Waits for the toast on screen to leave, since replacing it would take away its Undo.
    private func announce(_ icon: AppIcon, to userId: UUID) async {
        while ToastCenter.shared.current != nil {
            try? await Task.sleep(for: .seconds(1))
        }
        // With Pro the icon isn't new.
        guard self.userId == userId, !hasPro else { return }
        LoamFeedback.success()
        ToastCenter.shared.show(.info(String(localized: "New app icon in Settings: \(icon.title)")))
    }

    private static func countKey(_ userId: UUID) -> String { "loam.appIcon.expenseCount.\(userId.uuidString)" }
}
