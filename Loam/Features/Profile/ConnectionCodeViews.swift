import SwiftUI
import UIKit

/// A connection code as two groups of four cells.
struct ConnectionCodeCells: View {
    let code: String
    /// The cell waiting for the next character, marked with a ring.
    var activeIndex: Int?
    var height: CGFloat = 48

    var body: some View {
        let characters = Array(code)
        HStack(spacing: 5) {
            ForEach(0..<ConnectionCode.length, id: \.self) { index in
                if index == ConnectionCode.length / 2 {
                    Capsule()
                        .fill(HomeTheme.tertiary)
                        .frame(width: 8, height: 2)
                }
                Text(verbatim: index < characters.count ? String(characters[index]) : " ")
                    .font(.system(.title2, design: .rounded, weight: .bold))
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .foregroundStyle(HomeTheme.text)
                    .frame(maxWidth: .infinity)
                    .frame(height: height)
                    .background(HomeTheme.background, in: Self.shape)
                    .overlay { Self.shape.strokeBorder(HomeTheme.accent, lineWidth: index == activeIndex ? 2 : 0) }
            }
        }
    }

    private static let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
}

/// A titled card of the add-friend sheet.
struct AddFriendCard<Accessory: View, Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let accessory: Accessory
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                accessory
            }
            // As tall as the menu that joins the title once the code is there.
            .frame(minHeight: 32)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HomeTheme.surface, in: HomeTheme.cardShape)
    }
}

/// The member's own code to pass on. It is created as soon as the card shows, unless the free plan's
/// one connection is already used.
struct OwnConnectionCodeCard: View {
    @Binding var invitation: ConnectionInvitation?

    @EnvironmentObject private var connectionStore: ConnectionStore
    @EnvironmentObject private var subscriptions: SubscriptionStore
    @State private var error: String?
    @State private var isWorking = true
    @State private var justCopied = false
    @State private var requiresPro = false
    @State private var showsPaywall = false

    var body: some View {
        Group {
            if requiresPro || (invitation == nil && isWorking && needsPro) { upgradeCard } else { codeCard }
        }
        .task {
            guard let shown = invitation else { return await loadOrCreate() }
            isWorking = false
            await refresh(shown)
        }
        .proPaywall(isPresented: $showsPaywall, source: "friend_invite")
        .onChange(of: subscriptions.isPro) { _, isPro in
            if isPro, requiresPro { requiresPro = false; Task { await create() } }
        }
        .errorToast($error)
    }

    private var codeCard: some View {
        AddFriendCard(title: "Your code") {
            if let invitation {
                Text("Expires \(invitation.expiresAt, format: .dateTime.day().month().hour().minute())")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Menu {
                    Button("Replace code", systemImage: "arrow.clockwise") { Task { await create() } }
                    Button(role: .destructive) {
                        Task { await revoke() }
                    } label: {
                        DestructiveMenuLabel(title: "Revoke code", systemImage: "xmark")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(HomeTheme.secondary)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("More options")
                .disabled(isWorking)
            }
        } content: {
            ConnectionCodeCells(code: invitation?.code ?? "")
                .opacity(isWorking ? 0.5 : 1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Your code")
                // Spaced out so VoiceOver reads the characters one by one.
                .accessibilityValue(invitation.map { $0.code.map(String.init).joined(separator: " ") } ?? "")

            // There from the start, so the sheet doesn't grow when the code arrives.
            if invitation != nil || isWorking {
                HStack(spacing: 10) {
                    ShareLink(item: shareMessage(code: invitation?.code ?? "")) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.loamPrimary)

                    Button {
                        UIPasteboard.general.string = invitation?.code
                        LoamFeedback.success()
                        justCopied = true
                    } label: {
                        Image(systemName: justCopied ? "checkmark" : "doc.on.doc")
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 24)
                    }
                    .buttonStyle(LoamCapsuleButtonStyle(isPrimary: false, fillsWidth: false))
                    .accessibilityLabel(justCopied ? "Copied" : "Copy code")
                }
                .disabled(isWorking)
            } else {
                // After revoking the code, or when it couldn't be loaded.
                Button { Task { await loadOrCreate() } } label: {
                    Text("Create code")
                }
                .buttonStyle(.loamSecondary)
            }
        }
    }

    private var upgradeCard: some View {
        AddFriendCard(title: "Invite more people") {
            ProBadge()
        } content: {
            Text("Loam Free includes one connection. Upgrade to invite more. Joining with a code someone sends you is always free.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button { showsPaywall = true } label: {
                Text("Upgrade to Loam Pro")
            }
            .buttonStyle(.loamSecondary)
        }
    }

    private func shareMessage(code: String) -> String {
        String(localized: "Let’s split expenses in Loam. My code: \(ConnectionCode.grouped(code))\n\(AppStoreLinks.app.absoluteString)")
    }

    /// The server enforces the same limit; checking first skips a request that would be refused.
    private var needsPro: Bool {
        !subscriptions.isPro && connectionStore.connections.filter { !$0.isPlaceholder }.count >= SubscriptionStore.freeConnectionLimit
    }

    private func loadOrCreate() async {
        isWorking = true
        defer { isWorking = false }
        do {
            if let active = try await connectionStore.activeInvitation() { show(active) }
            else if needsPro { requiresPro = true }
            else { await createInvitation() }
        } catch { report(error) }
    }

    /// Back from another step the code stays in sight, and is replaced if a friend has used it in the meantime.
    private func refresh(_ shown: ConnectionInvitation) async {
        let active: ConnectionInvitation?
        // Offline, the code that was there is still the best guess.
        do { active = try await connectionStore.activeInvitation() } catch { return }
        guard !Task.isCancelled, !isWorking, invitation == shown, active != shown else { return }
        if let active {
            show(active)
        } else {
            invitation = nil
            await loadOrCreate()
        }
    }

    private func create() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        await createInvitation()
    }

    private func createInvitation() async {
        do { show(try await connectionStore.createInvitation()) }
        catch ConnectionError.proRequired where subscriptions.isPro {
            // A fresh purchase can beat RevenueCat's webhook to the backend.
            await subscriptions.syncBackendEntitlement()
            do { show(try await connectionStore.createInvitation()) }
            catch ConnectionError.proRequired { requiresPro = true }
            catch { report(error) }
        }
        catch ConnectionError.proRequired { requiresPro = true }
        catch { report(error) }
    }

    private func revoke() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await connectionStore.revokeInvitation()
            invitation = nil
        } catch { report(error) }
    }

    private func show(_ new: ConnectionInvitation) {
        invitation = new
        justCopied = false
    }

    private func report(_ failure: Error) {
        // Moving to the next step stops the load; that isn't worth a toast.
        guard !Task.isCancelled else { return }
        error = UserFacingError.message(for: failure)
    }
}

/// A list row that opens into eight cells for a friend's code. The last character, typed or pasted, looks the code
/// up right away.
struct ConnectionCodeEntryCard: View {
    @Binding var code: String
    let isWorking: Bool
    let isOwnCode: Bool
    let onExpand: () -> Void
    let onComplete: () -> Void

    @State private var entry = ""
    @State private var isExpanded = false
    @State private var showsCharacterHint = false
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if showsCells {
                titleRow { accessory }
                VStack(alignment: .leading, spacing: 14) {
                    cells
                    Text(hint)
                        .font(.footnote)
                        .foregroundStyle(showsCharacterHint || isOwnCode ? Color.red : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 20)
                .transition(.opacity)
            } else {
                Button {
                    LoamFeedback.tap()
                    onExpand()
                    LoamMotion.animate { isExpanded = true }
                } label: {
                    titleRow {
                        Image(systemName: "chevron.down")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HomeTheme.surface, in: HomeTheme.cardShape)
        .clipShape(HomeTheme.cardShape)
        .disabled(isWorking)
        .onAppear { entry = code }
        .onChange(of: entry) { _, new in update(from: new) }
        .onChange(of: isOwnCode) { _, isOwn in
            if isOwn { AccessibilityNotification.Announcement(String(localized: "This is your own code. Enter the one your friend sent you.")).post() }
        }
    }

    private var hint: LocalizedStringKey {
        if isOwnCode { return "This is your own code. Enter the one your friend sent you." }
        return showsCharacterHint
            ? "Codes never use the characters 0, 1, I and O."
            : "Enter the eight-character code your friend shared with you."
    }

    /// A code that is already there stays in sight, after a failed lookup or coming back from the next step.
    private var showsCells: Bool { isExpanded || !code.isEmpty }

    private func titleRow(@ViewBuilder _ trailing: () -> some View) -> some View {
        ListRow("Friend’s code", symbol: "key", trailing: trailing)
            .padding(HomeTheme.rowInsets)
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private var accessory: some View {
        if isWorking {
            ProgressView()
        } else if code.count == ConnectionCode.length, !isOwnCode {
            Button("Continue", action: onComplete)
                .fontWeight(.semibold)
        } else {
            PasteButton(payloadType: String.self) { strings in
                if let pasted = strings.first { Task { @MainActor in entry = pasted } }
            }
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .tint(HomeTheme.accentFill)
        }
    }

    private var cells: some View {
        ConnectionCodeCells(
            code: code,
            activeIndex: isFocused && code.count < ConnectionCode.length ? code.count : nil,
            height: 56
        )
        .accessibilityHidden(true)
        .overlay {
            // Invisible on top of the cells, so tapping, long-press paste and VoiceOver work as in any text field.
            TextField("Code", text: $entry, prompt: Text(verbatim: ""))
                // The empty prompt takes the title's place, so the field would have no name.
                .accessibilityLabel("Code")
                .textInputAutocapitalization(.characters)
                .keyboardType(.asciiCapable)
                .autocorrectionDisabled()
                .submitLabel(.continue)
                .focused($isFocused)
                .onSubmit { if code.count == ConnectionCode.length { onComplete() } }
                .foregroundStyle(.clear)
                .tint(.clear)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { isFocused = true }
                // Opened to type a code; one that is already there doesn't need the keyboard.
                .onAppear { if code.isEmpty { isFocused = true } }
        }
    }

    private func update(from new: String) {
        let parsed = ConnectionCode.parse(new)
        // Our own rewrite below comes back here; there is nothing left to do then.
        guard new != parsed || parsed != code else { return }
        let isNew = parsed != code
        showsCharacterHint = parsed.count < ConnectionCode.length && ConnectionCode.hasConfusingCharacter(new)
        code = parsed
        if entry != parsed { entry = parsed }
        guard isNew, parsed.count == ConnectionCode.length else { return }
        isFocused = false
        onComplete()
    }
}
