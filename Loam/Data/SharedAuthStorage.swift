import Foundation
import Security
import Supabase

/// Keeps the sign-in in a keychain group the app shares with its extensions.
enum SharedAuthStorage {
    /// The app's storage. A session saved by a version without the shared group moves there the
    /// first time it's read, so updating never signs anyone out.
    static func forApp() -> any AuthLocalStorage {
        // Builds signed without the group keep the session where it always was.
        guard let shared = group("LOAM_SHARED_KEYCHAIN_GROUP"), isEntitled(to: shared),
              let own = group("LOAM_APP_KEYCHAIN_GROUP") else {
            return KeychainLocalStorage()
        }
        return MigratingAuthStorage(
            shared: KeychainLocalStorage(accessGroup: shared),
            legacy: KeychainLocalStorage(accessGroup: own)
        )
    }

    /// An extension's storage, for reading only: it can't see the app's own group, and the session
    /// is the app's to refresh and remove.
    static func forExtension() -> any AuthLocalStorage {
        KeychainLocalStorage(accessGroup: group("LOAM_SHARED_KEYCHAIN_GROUP"))
    }

    private static func group(_ infoKey: String) -> String? {
        let value = Bundle.main.object(forInfoDictionaryKey: infoKey) as? String
        return value.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Adds and removes a throwaway item, since only a write reliably reports a missing entitlement.
    private static func isEntitled(to group: String) -> Bool {
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.loam.keychain-probe",
            kSecAttrAccount as String: Bundle.main.bundleIdentifier ?? "loam",
            kSecAttrAccessGroup as String: group,
        ]
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecSuccess { SecItemDelete(item as CFDictionary) }
        // Any other failure, such as a phone not unlocked since it restarted, says nothing about the group.
        return status != errSecMissingEntitlement
    }
}

/// Reads and writes `shared`, taking over whatever `legacy` still holds. The two must be limited to
/// different access groups: a keychain query without one matches every group.
struct MigratingAuthStorage: AuthLocalStorage {
    let shared: any AuthLocalStorage
    let legacy: any AuthLocalStorage
    /// Launch reads the session from several tasks at once. Without this, one could miss it in both
    /// places while another is moving it, and take the account for signed out.
    private let lock = NSLock()

    func store(key: String, value: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        try shared.store(key: key, value: value)
        // An older copy left behind would come back after the next sign-out.
        try? legacy.remove(key: key)
    }

    func retrieve(key: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        // The keychain throws, rather than returning nil, for a missing item.
        let current = Result { try shared.retrieve(key: key) }
        if case .success(let value?) = current { return value }
        guard let old = try? legacy.retrieve(key: key) else { return try current.get() }
        // If the copy fails, the old item stays for the next read.
        if (try? shared.store(key: key, value: old)) != nil {
            try? legacy.remove(key: key)
        }
        return old
    }

    func remove(key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try? legacy.remove(key: key)
        try shared.remove(key: key)
    }
}

/// The Messages extension has its own defaults. Publish the three settings it needs
/// alongside the session, scoped to the current account and build variant.
struct MessagePreferences: Codable, Equatable {
    let owner: UUID?
    let currency: String
    let timeZone: String
    let requiresUnlock: Bool

    private static let key = "loam.messagePreferences"

    static func read(for owner: UUID) -> Self? {
        guard let data = try? SharedAuthStorage.forExtension().retrieve(key: key),
              let settings = try? JSONDecoder().decode(Self.self, from: data), settings.owner == owner else { return nil }
        return settings
    }

    #if !LOAM_MESSAGES
    func publish() {
        let storage = SharedAuthStorage.forExtension()
        guard owner != nil, let data = try? JSONEncoder().encode(self) else {
            try? storage.remove(key: Self.key)
            return
        }
        do {
            try storage.store(key: Self.key, value: data)
        } catch {
            // Missing settings require authentication, even on an upgrade.
            try? storage.remove(key: Self.key)
        }
    }
    #endif
}
