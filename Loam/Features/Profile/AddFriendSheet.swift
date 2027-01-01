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
    /// The demo can add people without an account; codes and imports need the server.
    let isDemo: Bool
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
    @State private var showsSignUp = false
    @State private var hasOpened = false
    @State private var measuredHeight: CGFloat?
    /// The friend's code card is as tall as it opens.
    @State private var hasExpandedCodeEntry = false
    @State private var sheet = FittedSheet()
    /// The member's own code, to tell when it is entered as a friend's.
    @State private var ownInvitation: ConnectionInvitation?
    @State private var enteredOwnCode = false

    /// Only how the sheet opens; `sheet` sizes it from then on.
    @State private var openingDetent: PresentationDetent

    /// How tall the first step was the last time, so the sheet opens at its final height. Until one has been
    /// measured, a close guess.
    private static var openingHeights: [Bool: CGFloat] = [:]

    init(
        offersFollowUps: Bool,
        isDemo: Bool = false,
        onAdded: @escaping (SplitPartnerOption) -> Void,
        onFollowUp: @escaping (FollowUp) -> Void
    ) {
        self.offersFollowUps = offersFollowUps
        self.isDemo = isDemo
        self.onAdded = onAdded
        self.onFollowUp = onFollowUp
        let guess: CGFloat = isDemo ? 190 : offersFollowUps ? 418 : 356
        let height = (isDemo ? nil : Self.openingHeights[offersFollowUps]) ?? UIFontMetrics.default.scaledValue(for: guess)
        _openingDetent = State(initialValue: .height(height + Self.barHeight))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                content
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 16)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        measuredHeight = height
                        if hasOpened { sheet.fit(height + Self.barHeight) }
                    }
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
        .background { FittedSheet.Finder(sheet: sheet) }
        .presentationDetents([openingDetent, .large])
        .task {
            // The first layout pass measures far too tall, and resizing the sheet while it slides in makes it
            // pop up instead. Take the height once it has opened.
            try? await Task.sleep(for: .seconds(0.6))
            guard !Task.isCancelled else { return }
            hasOpened = true
            guard let measuredHeight else { return }
            sheet.fit(measuredHeight + Self.barHeight)
            // Someone quick may already be somewhere else, which isn't how the sheet opens next time.
            guard step == .codes, !hasExpandedCodeEntry, !isDemo else { return }
            Self.openingHeights[offersFollowUps] = measuredHeight
        }
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(isWorking)
        // It would cover the end of the Add button; tapping or scrolling the sheet hides the keyboard too.
        .hidesFloatingKeyboardButton()
        .proPaywall(isPresented: $showsPaywall, source: "placeholder_friend") {
            // Upgraded on the paywall: carry on to the name now that it's gone.
            if subscriptions.isPro { show(.withoutAccount) }
        }
        .sheet(isPresented: $showsSignUp) { DemoSignUpSheet() }
        .errorToast($error)
    }

    /// The grab handle and the navigation bar above the content.
    private static let barHeight: CGFloat = 72

    private var canAddWithoutAccount: Bool {
        subscriptions.isPro || connectionStore.connections.count < FreePlan.people
    }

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
        case .codes where isDemo: demoStep.transition(.opacity)
        case .codes: codesStep.transition(.opacity)
        case .confirm(let name): confirmStep(name: name).transition(.opacity)
        case .withoutAccount: withoutAccountStep.transition(.opacity)
        case .added(let friend): addedStep(friend).transition(.opacity)
        }
    }

    // MARK: - Steps

    private var codesStep: some View {
        VStack(spacing: 12) {
            OwnConnectionCodeCard(invitation: $ownInvitation)
            ConnectionCodeEntryCard(
                code: $code,
                isWorking: isWorking,
                isOwnCode: enteredOwnCode,
                onExpand: { hasExpandedCodeEntry = true },
                onComplete: { Task { await preview() } }
            )
                .onChange(of: code) { enteredOwnCode = false }
            VStack(spacing: 0) {
                withoutAccountButton
                if offersFollowUps {
                    rowDivider
                    Button {
                        LoamFeedback.tap()
                        onFollowUp(.importFromSplitwise)
                        dismiss()
                    } label: {
                        row { ListRow("Import from Splitwise", symbol: "square.and.arrow.down") }
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(isWorking)
            .background(HomeTheme.surface, in: HomeTheme.cardShape)
        }
    }

    private var demoStep: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 0) {
                withoutAccountButton
                rowDivider
                Button {
                    LoamFeedback.tap()
                    showsSignUp = true
                } label: {
                    row { ListRow("Connect with a code", symbol: "person.2") }
                }
            }
            .buttonStyle(.plain)
            .background(HomeTheme.surface, in: HomeTheme.cardShape)
            Text("A code connects you with a real person, so it takes an account.")
                .font(.footnote)
                .foregroundStyle(HomeTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, HomeTheme.rowPadding)
        }
    }

    private var withoutAccountButton: some View {
        Button {
            LoamFeedback.tap()
            if canAddWithoutAccount { show(.withoutAccount) } else { showsPaywall = true }
        } label: {
            row {
                ListRow("Add without an account", symbol: "person.badge.plus") {
                    if isDemo { DemoProBadge() } else if !canAddWithoutAccount { ProBadge() }
                }
            }
        }
    }

    private var rowDivider: some View {
        Divider()
            .padding(.leading, HomeTheme.rowPadding + ListMark.size + ListMark.spacing)
            .padding(.trailing, HomeTheme.rowInsets.trailing)
    }

    private func row(@ViewBuilder _ label: () -> some View) -> some View {
        label()
            .padding(HomeTheme.rowInsets)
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
                .fieldNote("They appear in your friends like anyone else, and every expense you split with them is accepted right away.")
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
                    }
                    .buttonStyle(.loamSecondary)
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
                .foregroundStyle(HomeTheme.secondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
    }

    private func primaryButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SavingActionLabel(title: title, isSaving: isWorking)
        }
        .buttonStyle(.loamPrimary)
        .disabled(isWorking)
    }

    // MARK: - Actions

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func show(_ next: Step) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { step = next }
        sheet.returnsToFit = true
    }

    private func preview() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            // The server finds the member's own code too, and only refuses it once they try to connect.
            let own = if let ownInvitation { ownInvitation } else { try await connectionStore.activeInvitation() }
            if ConnectionCode.matches(code, own?.code) {
                enteredOwnCode = true
                LoamFeedback.error()
                return
            }
            show(.confirm(name: try await connectionStore.preview(code: code)))
        }
        catch { self.error = UserFacingError.message(for: error) }
    }

    private func connect() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do { finish(with: try await connectionStore.redeem(code: code)) }
        catch ConnectionError.unavailable {
            // Used or expired since the lookup, so trying again can't work: ask for another code.
            code = ""
            show(.codes)
            error = ConnectionError.unavailable.localizedDescription
        }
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
        catch ConnectionError.placeholderProRequired { showsPaywall = true }
        catch { self.error = UserFacingError.message(for: error) }
    }

    private func finish(with friend: SplitPartnerOption) {
        LoamFeedback.success()
        onAdded(friend)
        show(.added(friend))
    }
}

/// Sizes a sheet to its content through UIKit. SwiftUI holds a changed `presentationDetents` back until some later
/// update, which left a step shorter than the one before it in a sheet too tall for it.
@MainActor
final class FittedSheet {
    /// Whether the next fit also brings back a sheet that was pulled all the way up.
    var returnsToFit = false
    fileprivate weak var view: UIView?

    private static let fitted = UISheetPresentationController.Detent.Identifier("fitted")

    func fit(_ height: CGFloat) {
        guard let controller = sequence(first: view as UIResponder?, next: { $0?.next }).lazy
            .compactMap({ ($0 as? UIViewController)?.sheetPresentationController }).first
        else { return }
        let staysFull = controller.selectedDetentIdentifier == .large && !returnsToFit
        returnsToFit = false
        controller.animateChanges {
            controller.detents = [.custom(identifier: Self.fitted) { context in min(height, context.maximumDetentValue) }, .large()]
            controller.selectedDetentIdentifier = staysFull ? .large : Self.fitted
        }
    }

    /// An empty view inside the sheet, to reach its controller from.
    struct Finder: UIViewRepresentable {
        let sheet: FittedSheet

        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.isUserInteractionEnabled = false
            sheet.view = view
            return view
        }

        func updateUIView(_ view: UIView, context: Context) {}
    }
}

/// Presents the add-friend sheet and whatever it leads to. It goes on the screen itself, not a list row:
/// a sheet attached to a row is torn down whenever the row reloads.
private struct AddFriendSheetModifier: ViewModifier {
    @Binding var isPresented: Bool
    let offersFollowUps: Bool
    let onAdded: (SplitPartnerOption) -> Void

    @EnvironmentObject private var authSession: AuthSession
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
                    isDemo: authSession.isTryingDemo,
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
