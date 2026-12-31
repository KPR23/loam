import Foundation
import Security

struct AccountDeletionRequest: Encodable {
    let operationId: String
    let receiptSecret: String
    let authorizationCode: String
    let identityToken: String
}

struct DeletionStatusResponse: Decodable {
    let status: String
}

enum DeletionReceipt {
    struct Value: Codable {
        let accountId: UUID
        let operationId: UUID
        let secret: String
        var status: AuthSession.DeletionStatus
        /// `var` so the default still lets a saved value be decoded.
        var createdAt = Date()
    }
    private static var service: String {
        let host = URL(string: SupabaseConfig.url)?.host ?? "unconfigured"
        return "app.loam.account-deletion.\(SupabaseConfig.environment.rawValue).\(host)"
    }
    static func create(for accountId: UUID) throws -> (operationId: UUID, secret: String) {
        if let value = load(for: accountId) { return (value.operationId, value.secret) }
        let value = Value(accountId: accountId, operationId: UUID(), secret: UUID().uuidString + UUID().uuidString, status: .submissionUncertain)
        guard save(value) else {
            LoamErrorCapture.capture("account_deletion.receipt_secure_storage_failed")
            throw NSError(domain: "LoamAccountDeletion", code: 1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Could not securely save the deletion receipt. No deletion request was sent.")])
        }
        return (value.operationId, value.secret)
    }
    static func setStatus(_ status: AuthSession.DeletionStatus, for accountId: UUID) {
        guard var value = load(for: accountId) else { return }
        value.status = status
        save(value)
    }
    static func savedStatus(for accountId: UUID) -> AuthSession.DeletionStatus? {
        load(for: accountId)?.status
    }
    static func exists(for accountId: UUID) -> Bool { load(for: accountId) != nil }
    static func pendingReceipt() -> Value? { loadAny() }
    static func pendingReceipt(for accountId: UUID) -> Value? { load(for: accountId) }
    static func remove() {
        if let value = pendingReceipt() { remove(for: value.accountId) }
    }

    private static func load(for accountId: UUID) -> Value? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: accountId.uuidString, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }
    private static func loadAny() -> Value? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitAll]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let rows = result as? [Data] else { return nil }
        return rows.compactMap { try? JSONDecoder().decode(Value.self, from: $0) }.max(by: { $0.createdAt < $1.createdAt })
    }
    @discardableResult
    private static func save(_ value: Value) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        let identity: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: value.accountId.uuidString]
        let update = SecItemUpdate(identity as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        guard update == errSecItemNotFound else { return false }
        var query = identity
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }
    static func remove(for accountId: UUID) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: accountId.uuidString]
        SecItemDelete(query as CFDictionary)
    }
}
