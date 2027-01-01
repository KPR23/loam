import Foundation
import Supabase
import SwiftUI

@MainActor
final class ConnectionStore: ObservableObject {
    @Published private(set) var connections: [SplitPartnerOption] = []
    /// Everyone on the viewer's expenses, friends or not. Only names them; new splits offer `connections`.
    @Published private(set) var sharedPeople: [SplitPartnerOption] = []
    @Published private(set) var isLoading = false
    @Published private(set) var hasLoadedConnections = false
    @Published var lastError: String? {
        // Every failure reaches the person as a toast, wherever they are in the app.
        didSet { if let lastError { ToastCenter.shared.showError(lastError) } }
    }
    private var accountId: UUID?
    private var requestID = UUID()
    /// Nil in the demo, whose friends the backend doesn't know.
    private var client: SupabaseClient? { isDemo ? nil : SupabaseClientProvider.shared }
    private var isDemo: Bool { accountId == DemoAccount.userId }
    /// The demo's two friends and whoever is added to it.
    private var demoFriends = DemoAccount.friends

    func refresh(userId: UUID?) async {
        if accountId != userId {
            clear()
            lastError = nil
        }
        accountId = userId
        let token = UUID()
        requestID = token
        if isDemo { return show(demoFriends, sharedPeople: []) }
        guard let userId, let client else { return clear() }
        isLoading = true
        defer { if requestID == token { isLoading = false } }
        do {
            let repository = SupabaseConnectionRepository(client: client)
            // Optional extra: friends still load when it fails.
            async let shared = try? repository.listSharedPeople()
            let fetched = try await repository.listConnections()
            let people = await shared
            guard requestID == token, accountId == userId else { return }
            show(fetched, sharedPeople: people ?? (sharedPeople.isEmpty ? savedSharedPeople(userId: userId) : sharedPeople))
            if let people { OfflineCache.save(people, key: "shared-people", userId: userId) }
            OfflineCache.save(fetched, key: "connections", userId: userId)
        } catch {
            guard requestID == token, accountId == userId else { return }
            // Offline, friends as last loaded, so expenses can still be split with them.
            if Connectivity.isOfflineError(error),
               let saved = OfflineCache.load([SplitPartnerOption].self, key: "connections", userId: userId) {
                show(saved, sharedPeople: savedSharedPeople(userId: userId))
            } else {
                lastError = UserFacingError.message(for: error)
            }
        }
    }

    private func clear() {
        connections = []
        sharedPeople = []
        ConnectionDirectory.shared.replace([])
        hasLoadedConnections = false
        demoFriends = DemoAccount.friends
    }

    private func show(_ people: [SplitPartnerOption], sharedPeople shared: [SplitPartnerOption]) {
        connections = people
        sharedPeople = shared
        ConnectionDirectory.shared.replace(people, sharedPeople: shared)
        hasLoadedConnections = true
        lastError = nil
    }

    /// Loads names again when an expense has someone without one yet, such as an expense shared since the last refresh.
    func loadMissingNames(for userIds: [UUID]) async {
        let token = requestID
        guard let userId = accountId, let client,
              userIds.contains(where: { $0 != userId && ConnectionDirectory.shared.name(for: $0) == nil }),
              let people = try? await SupabaseConnectionRepository(client: client).listSharedPeople(),
              // A refresh started meanwhile brings newer names.
              accountId == userId, requestID == token else { return }
        setSharedPeople(people, userId: userId)
    }
    private func savedSharedPeople(userId: UUID) -> [SplitPartnerOption] {
        OfflineCache.load([SplitPartnerOption].self, key: "shared-people", userId: userId) ?? []
    }
    /// Friends who can be suggested for someone else's expense. Empty when it can't be told.
    func expenseCandidates(expenseId: UUID) async -> Set<UUID> {
        guard let client else { return [] }
        return (try? await SupabaseConnectionRepository(client: client).listExpenseCandidates(expenseId: expenseId)) ?? []
    }
    private func setSharedPeople(_ people: [SplitPartnerOption], userId: UUID) {
        sharedPeople = people
        ConnectionDirectory.shared.replace(connections, sharedPeople: people)
        OfflineCache.save(people, key: "shared-people", userId: userId)
    }
    func createInvitation() async throws -> ConnectionInvitation {
        guard let client else { throw ConnectionError.unavailable }
        let invitation = try await LoamErrorCapture.withCapture("connections.invitation_create_failed") { try await SupabaseConnectionRepository(client: client).createInvitation() }
        Telemetry.capture(.inviteCreated)
        return invitation
    }
    func activeInvitation() async throws -> ConnectionInvitation? { guard let client else { throw ConnectionError.unavailable }; return try await SupabaseConnectionRepository(client: client).activeInvitation() }
    func revokeInvitation() async throws { guard let client else { throw ConnectionError.unavailable }; try await LoamErrorCapture.withCapture("connections.invitation_revoke_failed") { try await SupabaseConnectionRepository(client: client).revokeInvitation() } }
    func preview(code: String) async throws -> String { guard let client else { throw ConnectionError.unavailable }; return try await SupabaseConnectionRepository(client: client).preview(code: code) }
    func createPlaceholder(name: String) async throws -> SplitPartnerOption {
        if isDemo {
            let friend = SplitPartnerOption(userId: UUID(), displayName: name, isPlaceholder: true)
            await DemoAccount.acceptEverything(as: friend)
            demoFriends.append(friend)
            await refresh(userId: accountId)
            return friend
        }
        guard let client else { throw ConnectionError.unavailable }
        let friend = try await LoamErrorCapture.withCapture("connections.placeholder_create_failed") { try await SupabaseConnectionRepository(client: client).createPlaceholderFriend(name: name) }
        await refresh(userId: accountId)
        return friend
    }
    func renamePlaceholder(_ friend: SplitPartnerOption, to name: String) async throws {
        if isDemo {
            demoFriends = demoFriends.map { $0.id == friend.id ? SplitPartnerOption(userId: $0.userId, displayName: name, isPlaceholder: true) : $0 }
            return await refresh(userId: accountId)
        }
        guard let client else { throw ConnectionError.unavailable }
        try await LoamErrorCapture.withCapture("connections.placeholder_rename_failed") { try await SupabaseConnectionRepository(client: client).renamePlaceholderFriend(userId: friend.userId, name: name) }
        await refresh(userId: accountId)
    }
    func remove(_ friend: SplitPartnerOption) async throws {
        guard let client else { throw ConnectionError.unavailable }
        // Being asked to settle up first is the server answering as designed, not a failure to report.
        try await LoamErrorCapture.withCapture("connections.remove_failed", ignoring: { ($0 as? ConnectionError)?.asksToSettleUp == true }) {
            try await SupabaseConnectionRepository(client: client).removeConnection(userId: friend.userId)
        }
        await refresh(userId: accountId)
    }
    /// How many waiting expenses removing this friend would decline, or nil when it can't be told.
    func pendingShareCount(with friend: SplitPartnerOption) async -> Int? {
        guard !friend.isPlaceholder, let client else { return nil }
        return try? await SupabaseConnectionRepository(client: client).pendingShareCount(with: friend.userId)
    }
    func redeem(code: String) async throws -> SplitPartnerOption { guard let client else { throw ConnectionError.unavailable }; let friend = try await SupabaseConnectionRepository(client: client).redeem(code: code); Telemetry.capture(.friendConnected); await refresh(userId: accountId); return friend }
}

final class ConnectionDirectory: @unchecked Sendable {
    static let shared = ConnectionDirectory()
    private var names: [UUID: String] = [:]
    private let lock = NSLock()
    /// Friends' names win over the same person's entry in `sharedPeople`.
    func replace(_ friends: [SplitPartnerOption], sharedPeople: [SplitPartnerOption] = []) {
        lock.lock(); defer { lock.unlock() }
        names = Dictionary((friends + sharedPeople).map { ($0.userId, ServerName.localized($0.displayName)) }, uniquingKeysWith: { friend, _ in friend })
    }
    func name(for id: UUID) -> String? { lock.lock(); defer { lock.unlock() }; return names[id] }
}
