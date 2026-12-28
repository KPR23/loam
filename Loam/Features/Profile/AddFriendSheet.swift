import SwiftUI
import UniformTypeIdentifiers

/// Every way to add a friend in one sheet: pass on your code, enter theirs, or add someone without an account.
struct AddFriendSheet: View {
    /// What the sheet hands back to the screen under it, to carry on once it has closed.
    enum FollowUp {
        case importFromSplitwise
        case splitExpense(with: SplitPartnerOption)
    }

    private enum Step: Equatable {
        case codes
        case confirm(name: String)
        case withoutAccount
        case added(SplitPartnerOption)
    }

    /// Off while an expense is being filled in, which already is what the follow-ups lead to.
    let offersFollowUps: Bool
    let onAdded: (SplitPartnerOption) -> Void
    let onFollowUp: (FollowUp) -> Void

    @EnvironmentObject private var connectionStore: ConnectionStore
    @EnvironmentObject private var subscriptions: SubscriptionStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step: Step = .codes
    @State private var code = ""
    @State private var name = ""
    @State private var error: String?
    @State private var isWorking = false
    @State private var showsPaywall = false
    @State private var contentHeight: CGFloat = 520

    var body: some View {
        NavigationStack {
            ScrollView {
                content
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 16)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .background(HomeTheme.background.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { leadingButton }
            }
        }
        .presentationDetents([.height(contentHeight + Self.barHeight)])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(isWorking)
        // It would cover the end of the Add button; tapping or scrolling the sheet hides the keyboard too.
        .hidesFloatingKeyboardButton()
        .proPaywall(isPresented: $showsPaywall, source: "placeholder_friend") {
            // Upgraded on the paywall: carry on to the name now that it's gone.
            if subscriptions.isPro { show(.withoutAccount) }
        }
        .errorToast($error)
    }

    /// The grab handle and the navigation bar above the content.
    private static let barHeight: CGFloat = 72

    private var title: LocalizedStringKey {
        step == .withoutAccount ? "Person without an account" : "Add a friend"
    }

    @ViewBuilder
    private var leadingButton: some View {
        switch step {
        case .codes, .added:
            SheetCloseButton { dismiss() }
                .disabled(isWorking)
        case .confirm, .withoutAccount:
            Button {
                LoamFeedback.tap()
                show(.codes)
            } label: {
                Label("Back", systemImage: "chevron.left")
            }
            .tint(HomeTheme.text)
            .disabled(isWorking)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .codes: codesStep.transition(.opacity)
        case .confirm(let name): confirmStep(name: name).transition(.opacity)
        case .withoutAccount: withoutAccountStep.transition(.opacity)
        case .added(let friend): addedStep(friend).transition(.opacity)
        }
    }

    // MARK: - Steps

    private var codesStep: some View {
        VStack(spacing: 12) {
            OwnConnectionCodeCard()
            ConnectionCodeEntryCard(code: $code, isWorking: isWorking) { Task { await preview() } }
            VStack(spacing: 0) {
                Button {
                    LoamFeedback.tap()
                    if subscriptions.isPro { show(.withoutAccount) } else { showsPaywall = true }
                } label: {
                    row { AddWithoutAccountRow(showsProBadge: !subscriptions.isPro) }
                }
                if offersFollowUps {
                    Divider().padding(.leading, 58)
                    Button {
                        LoamFeedback.tap()
                        onFollowUp(.importFromSplitwise)
                        dismiss()
                    } label: {
                        row { ProfileRow("Import from Splitwise", symbol: "square.and.arrow.down") }
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(isWorking)
            .background(HomeTheme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
    }

    private func row(@ViewBuilder _ label: () -> some View) -> some View {
        label()
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            .contentShape(Rectangle())
    }

    private func confirmStep(name: String) -> some View {
        VStack(spacing: 16) {
            AvatarView(userId: nil, size: 72, name: name)
            message(
                Text("Connect with \(name)?"),
                detail: "Connecting allows shared expenses. It does not expose personal expenses or approve splits automatically."
            )
            primaryButton("Connect") { Task { await connect() } }
        }
        .padding(.top, 8)
    }

    private var withoutAccountStep: some View {
        VStack(spacing: 16) {
            FloatingLabelField(title: "Friend’s name", text: $name, focusesOnAppear: true)
                .textInputAutocapitalization(.words)
                .submitLabel(.done)
                .onSubmit { Task { await addWithoutAccount() } }
            Text("They appear in your friends like anyone else, and every expense you split with them is accepted right away.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            primaryButton("Add") { Task { await addWithoutAccount() } }
                .disabled(trimmedName.isEmpty)
        }
    }

    private func addedStep(_ friend: SplitPartnerOption) -> some View {
        VStack(spacing: 16) {
            AvatarView(userId: friend.userId, size: 72, name: friend.displayName)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .green)
                        .background(HomeTheme.background, in: Circle().inset(by: -2))
                        .accessibilityHidden(true)
                }
            message(
                friend.isPlaceholder ? Text("Added: \(friend.displayName)") : Text("Connected with \(friend.displayName)"),
                detail: "You can split expenses now."
            )
            VStack(spacing: 10) {
                primaryButton("Done") { dismiss() }
                if offersFollowUps {
                    Button {
                        LoamFeedback.tap()
                        onFollowUp(.splitExpense(with: friend))
                        dismiss()
                    } label: {
                        Text("Split expense")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(HomeTheme.text)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                }
            }
        }
        .padding(.top, 8)
    }

    private func message(_ title: Text, detail: LocalizedStringKey) -> some View {
        VStack(spacing: 6) {
            title
                .font(.system(.title2, design: .rounded, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
    }

    private func primaryButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SavingActionLabel(title: title, isSaving: isWorking)
                .fontWeight(.semibold)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .tint(HomeTheme.accentFill)
        .disabled(isWorking)
    }

    // MARK: - Actions

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func show(_ next: Step) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { step = next }
    }

    private func preview() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do { show(.confirm(name: try await connectionStore.preview(code: code))) }
        catch { self.error = UserFacingError.message(for: error) }
    }

    private func connect() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do { finish(with: try await connectionStore.redeem(code: code)) }
        catch { self.error = UserFacingError.message(for: error) }
    }

    private func addWithoutAccount() async {
        let chosen = trimmedName
        guard !chosen.isEmpty, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do { finish(with: try await connectionStore.createPlaceholder(name: chosen)) }
        catch ConnectionError.placeholderProRequired where subscriptions.isPro {
            // A fresh purchase can beat RevenueCat's webhook to the backend.
            await subscriptions.syncBackendEntitlement()
            do { finish(with: try await connectionStore.createPlaceholder(name: chosen)) }
            catch { self.error = UserFacingError.message(for: error) }
        }
        catch ConnectionError.placeholderProRequired { self.error = String(localized: "Adding people without an account needs Loam Pro.") }
        catch { self.error = UserFacingError.message(for: error) }
    }

    private func finish(with friend: SplitPartnerOption) {
        LoamFeedback.success()
        onAdded(friend)
        show(.added(friend))
    }
}

/// Presents the add-friend sheet and whatever it leads to. It goes on the screen itself, not a list row:
/// a sheet attached to a row is torn down whenever the row reloads.
private struct AddFriendSheetModifier: ViewModifier {
    @Binding var isPresented: Bool
    let offersFollowUps: Bool
    let onAdded: (SplitPartnerOption) -> Void

    @State private var followUp: AddFriendSheet.FollowUp?
    @State private var asksForNotifications = false
    @State private var splitPartner: SplitPartnerOption?
    @State private var showsSplitwisePicker = false
    @State private var splitwiseExport: SplitwiseImport.Export?
    @State private var error: String?

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented, onDismiss: carryOn) {
                AddFriendSheet(
                    offersFollowUps: offersFollowUps,
                    onAdded: { friend in
                        if !friend.isPlaceholder { asksForNotifications = true }
                        onAdded(friend)
                    },
                    onFollowUp: { followUp = $0 }
                )
            }
            .sheet(item: $splitPartner) { AddExpenseView(partner: $0) }
            .fileImporter(isPresented: $showsSplitwisePicker, allowedContentTypes: [.commaSeparatedText, .plainText]) { picked in
                do { splitwiseExport = try SplitwiseImportView.readExport(from: picked) }
                catch CocoaError.userCancelled {}
                catch { self.error = UserFacingError.message(for: error) }
            }
            .sheet(isPresented: Binding(get: { splitwiseExport != nil }, set: { if !$0 { splitwiseExport = nil } })) {
                if let splitwiseExport { SplitwiseImportSheet(export: splitwiseExport) }
            }
            .errorToast($error)
    }

    private func carryOn() {
        switch followUp {
        case .importFromSplitwise:
            if let sample = SplitwiseImportView.sampleExport { splitwiseExport = sample } else { showsSplitwisePicker = true }
        case .splitExpense(let friend):
            splitPartner = friend
        case nil:
            break
        }
        followUp = nil
        guard asksForNotifications else { return }
        asksForNotifications = false
        Task { await PushNotificationStore.shared.requestPermissionInContext(trigger: "friend_connected") }
    }
}

extension View {
    /// `offersFollowUps` adds what only makes sense outside an expense: importing from Splitwise and
    /// splitting an expense with the new friend.
    func addFriendSheet(
        isPresented: Binding<Bool>,
        offersFollowUps: Bool = true,
        onAdded: @escaping (SplitPartnerOption) -> Void = { _ in }
    ) -> some View {
        modifier(AddFriendSheetModifier(isPresented: isPresented, offersFollowUps: offersFollowUps, onAdded: onAdded))
    }
}
