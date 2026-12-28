import SwiftUI

/// Everything about friends in one place: connect with new people, see who you're connected
/// to, and remove someone. Connections enable shared expenses only.
struct FriendsView: View {
    @EnvironmentObject private var connectionStore: ConnectionStore
    @EnvironmentObject private var authSession: AuthSession
    @State private var showsAddFriend = false
    @State private var searchText = ""
    @State private var friendPendingRemoval: SplitPartnerOption?
    @State private var friendBeingRenamed: SplitPartnerOption?
    @State private var error: String?
    @State private var pendingShareCount: Int?

    private var visibleFriends: [SplitPartnerOption] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return connectionStore.connections }
        return connectionStore.connections.filter { $0.displayName.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        List {
            Section {
                if connectionStore.connections.isEmpty {
                    if connectionStore.hasLoadedConnections {
                        Text("No friends yet.")
                            .foregroundStyle(.secondary)
                    } else if connectionStore.lastError != nil, !connectionStore.isLoading {
                        // A failed load would otherwise read as loading forever.
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Couldn’t load your friends.")
                                .foregroundStyle(.secondary)
                            Button("Try again") {
                                Task { await connectionStore.refresh(userId: authSession.userId) }
                            }
                        }
                    } else {
                        Text("Loading…")
                            .foregroundStyle(.secondary)
                    }
                } else if visibleFriends.isEmpty {
                    Text("No friends match “\(searchText)”.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(visibleFriends) { friend in
                        Group {
                            // People without an account are yours to edit; tapping opens the rename sheet.
                            if friend.isPlaceholder {
                                Button { friendBeingRenamed = friend } label: { FriendRow(friend: friend) }
                                    .accessibilityHint("Rename")
                            } else {
                                FriendRow(friend: friend)
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            // Avoid `role: .destructive` — it removes the row before the confirmation;
                            // the explicit tint keeps the destructive color the app tint would replace.
                            Button("Remove", systemImage: "person.badge.minus") { confirmRemoval(of: friend) }
                                .tint(.red)
                            if friend.isPlaceholder {
                                Button("Rename", systemImage: "pencil") { friendBeingRenamed = friend }
                            }
                        }
                        .contextMenu {
                            if friend.isPlaceholder {
                                Button("Rename", systemImage: "pencil") { friendBeingRenamed = friend }
                            }
                            Button("Remove friend", systemImage: "person.badge.minus", role: .destructive) {
                                confirmRemoval(of: friend)
                            }
                        }
                        // On the row, so on iOS 26 the confirmation points at the friend being removed
                        // rather than floating over the top of the list.
                        .confirmationDialog(
                            "Remove \(friend.displayName)?",
                            isPresented: Binding(
                                get: { friendPendingRemoval?.id == friend.id },
                                set: { if !$0, friendPendingRemoval?.id == friend.id { friendPendingRemoval = nil } }
                            ),
                            titleVisibility: .visible
                        ) {
                            Button("Remove friend", role: .destructive) { remove(friend) }
                        } message: {
                            Text(removalMessage)
                        }
                    }
                }
            } header: {
                Text(connectionStore.connections.isEmpty ? "Friends" : "Friends (\(connectionStore.connections.count))")
            } footer: {
                if connectionStore.connections.isEmpty {
                    Text("Friends only see expenses you share with them. People without an account are tracked by you alone.")
                } else {
                    Text(connectionStore.connections.contains(where: \.isPlaceholder)
                         ? "Tap someone without an account to rename them. Swipe a friend to remove them. Past shared expenses stay in your history."
                         : "Swipe a friend to remove them. Past shared expenses stay in your history.")
                }
            }
            .listRowBackground(HomeTheme.surface)
        }
        .readableContentWidth()
        .scrollContentBackground(.hidden)
        .background(HomeTheme.background.ignoresSafeArea())
        .navigationTitle("Friends")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search friends")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    LoamFeedback.tap()
                    showsAddFriend = true
                } label: {
                    Label("Add a friend", systemImage: "plus")
                }
                .tint(HomeTheme.text)
            }
        }
        .addFriendSheet(isPresented: $showsAddFriend)
        .renamePlaceholderPrompt(friend: $friendBeingRenamed)
        .task { await connectionStore.refresh(userId: authSession.userId) }
        .refreshable { await connectionStore.refresh(userId: authSession.userId) }
        .errorToast($error)
    }

    private func remove(_ friend: SplitPartnerOption) {
        friendPendingRemoval = nil
        Task {
            do {
                try await connectionStore.remove(friend)
            } catch { self.error = UserFacingError.message(for: error) }
        }
    }

    /// Asks first how many expenses removal would decline, so the dialog can say so before anything happens.
    private func confirmRemoval(of friend: SplitPartnerOption) {
        Task {
            pendingShareCount = await connectionStore.pendingShareCount(with: friend)
            friendPendingRemoval = friend
        }
    }

    private var removalMessage: String {
        if friendPendingRemoval?.isPlaceholder == true {
            return String(localized: "Anything they owe or are owed is settled, and expenses you already shared stay in your history.")
        }
        let waiting = switch pendingShareCount {
        case 0: String(localized: "Expenses you already shared stay in your history.")
        case let count?: String(localized: "\(count) expenses between you are still waiting for an answer and will be declined. The rest stay in your history.")
        case nil: String(localized: "Expenses between you that are still waiting for an answer are declined, and the rest stay in your history.")
        }
        return String(localized: "You won’t be able to share new expenses until you connect again.") + " " + waiting
    }
}

private struct FriendRow: View {
    let friend: SplitPartnerOption
    var body: some View {
        HStack(spacing: 12) {
            AvatarView(userId: friend.userId, size: 36, name: friend.displayName)
            Text(friend.displayName)
                .foregroundStyle(HomeTheme.text)
            Spacer(minLength: 0)
            if friend.isPlaceholder {
                Text("No account")
                    .font(.caption)
                    .foregroundStyle(HomeTheme.secondary)
            }
        }
        .contentShape(Rectangle())
    }
}

/// "Add without an account", marked PRO for accounts on the free plan.
struct AddWithoutAccountRow: View {
    let showsProBadge: Bool
    var body: some View {
        HStack {
            ProfileRow("Add without an account", symbol: "person.crop.circle.badge.plus")
            if showsProBadge {
                Spacer(minLength: 8)
                ProBadge()
            }
        }
    }
}

/// A small bottom sheet with one text field and one action, used instead of a system alert
/// so the keyboard's hide button stays above it.
private struct CompactEntrySheet<Field: View>: View {
    let title: String
    let message: String
    let actionTitle: String
    let actionDisabled: Bool
    let onCancel: () -> Void
    let onAction: () -> Void
    @ViewBuilder let field: Field

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                Text(title).font(.headline)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            field
                .font(.system(.title3, design: .rounded, weight: .semibold))
                .multilineTextAlignment(.center)
                .padding(.vertical, 14)
                .padding(.horizontal, 16)
                .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            HStack(spacing: 12) {
                Button("Cancel", role: .cancel, action: onCancel)
                    .buttonStyle(.bordered)
                Button(actionTitle, action: onAction)
                    .buttonStyle(.borderedProminent)
                    .tint(HomeTheme.accentFill)
                    .disabled(actionDisabled)
            }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .padding(.bottom, 12)
        .presentationDetents([.height(300)])
        .presentationDragIndicator(.visible)
    }
}

/// Renames someone without an account. Like adding them, this is Loam Pro: a free account
/// sees the paywall first and, once it upgrades, the rename sheet.
private struct RenamePlaceholderPrompt: ViewModifier {
    @EnvironmentObject private var connectionStore: ConnectionStore
    @EnvironmentObject private var subscriptions: SubscriptionStore
    @Binding var friend: SplitPartnerOption?
    @State private var name = ""
    @State private var error: String?
    @State private var isWorking = false
    @State private var showsPaywall = false
    /// Who to rename once the paywall closes with Pro.
    @State private var pendingFriend: SplitPartnerOption?
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            // Never shown without Pro, so a free account doesn't see the sheet flash before the paywall.
            .sheet(item: Binding(get: { subscriptions.isPro ? friend : nil }, set: { friend = $0 })) { friend in
                CompactEntrySheet(
                    title: String(localized: "Rename \(friend.displayName)"),
                    message: String(localized: "Only you see this name. It updates everywhere you split with them."),
                    actionTitle: String(localized: "Save"),
                    actionDisabled: trimmedName.isEmpty || trimmedName == friend.displayName || isWorking,
                    onCancel: { self.friend = nil },
                    onAction: { Task { await save(friend) } }
                ) {
                    TextField("Name", text: $name)
                        .textInputAutocapitalization(.words)
                        .submitLabel(.done)
                        .onSubmit { Task { await save(friend) } }
                        .focused($isFocused)
                        .onAppear { isFocused = true }
                }
            }
            .proPaywall(isPresented: $showsPaywall, source: "friend_rename") {
                // Upgraded on the paywall: carry on to the rename sheet now that it's gone.
                if subscriptions.isPro { friend = pendingFriend }
                pendingFriend = nil
            }
            .errorToast($error)
            .onChange(of: friend?.id) { _, id in
                guard id != nil else { return }
                name = friend?.displayName ?? ""; error = nil
                if !subscriptions.isPro {
                    pendingFriend = friend
                    friend = nil
                    showsPaywall = true
                }
            }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save(_ target: SplitPartnerOption) async {
        let chosen = trimmedName
        guard !chosen.isEmpty, chosen != target.displayName, !isWorking else { return }
        isWorking = true; defer { isWorking = false }
        do {
            try await connectionStore.renamePlaceholder(target, to: chosen)
            friend = nil
        }
        catch ConnectionError.placeholderProRequired where subscriptions.isPro {
            // A fresh purchase can beat RevenueCat's webhook to the backend.
            await subscriptions.syncBackendEntitlement()
            do {
                try await connectionStore.renamePlaceholder(target, to: chosen)
                friend = nil
            } catch { self.error = UserFacingError.message(for: error) }
        }
        catch ConnectionError.placeholderProRequired { self.error = String(localized: "Renaming people without an account needs Loam Pro.") }
        catch { self.error = UserFacingError.message(for: error) }
    }
}

extension View {
    func renamePlaceholderPrompt(friend: Binding<SplitPartnerOption?>) -> some View {
        modifier(RenamePlaceholderPrompt(friend: friend))
    }
}
