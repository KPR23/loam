import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var authSession: AuthSession
    @EnvironmentObject private var expenseStore: ExpenseStore
    @EnvironmentObject private var pushStore: PushNotificationStore
    @EnvironmentObject private var navigator: AppNavigator
    @ObservedObject private var offlineSync = OfflineSync.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var arcReloadToken: Int = 0
    /// Off on iOS 26 and later, where Add expense has its own button at the end of the tab bar.
    var showsAddExpenseButton = true
    var onAddExpense: () -> Void = {}
    var recurringReminderRoute: NotificationRoute?
    /// Set while Home has a sheet, search or detail open, so nothing interrupts it.
    var hasSheetOpen: Binding<Bool> = .constant(false)

    @State private var showMonthPicker = false
    @State private var collapseProgress: CGFloat = 0
    @State private var isTopBarCollapsed = false
    @State private var showsAddExpenseButtonDuringMonthLoad = false
    @State private var listWidth: CGFloat?
    @State private var listMinX: CGFloat = 0
    @State private var arcReveal: Double = 0
    @State private var actionRequest: ExpenseActionRequest?
    @State private var isPresentingExpenseAction = false
    @State private var selectedExpense: ExpenseRecord?
    @State private var showAllPendingExpenses = false
    @State private var searchText = ""
    @State private var isSearchPresented = false
    @State private var searchResults: [ExpenseRecord] = []
    @State private var isSearching = false
    @State private var lastSearchedQuery = ""
    @FocusState private var isSearchFieldFocused: Bool
    /// Apple Pay expenses on screen that the member hasn't seen yet; cleared a moment after they show.
    @State private var unseenApplePayIds: Set<UUID> = []
    @State private var isHomeVisible = false
    @State private var dayScrubHaptics = DayScrubHaptics()

    private let homePendingPreviewLimit = 2

    private var monthChangeAnimation: Animation {
        HomeMonthChange.animation(reduceMotion: reduceMotion)
    }

    /// Waits a moment first, so a quick refresh doesn't flash a toast.
    private func showUpdatingToast() async {
        guard expenseStore.isUpdatingShownMonth else { return ToastCenter.shared.setUpdating(false) }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        ToastCenter.shared.setUpdating(true)
    }

    @State private var listHeight: CGFloat = 0
    @State private var firstStepsHeight: CGFloat = 0

    /// What an empty month still shows over its empty state.
    private var heightAboveEmptyState: CGFloat {
        // Splits waiting for an answer come first, so the empty state just follows them.
        let proposals = authSession.userId.map { expenseStore.incomingProposals(for: $0) } ?? []
        if !expenseStore.pendingAcceptanceExpenses.isEmpty || !proposals.isEmpty { return listHeight }
        // A card's own padding and the gap under it, then the Add button past months keep on top.
        let firstSteps = firstStepsHeight > 0 ? firstStepsHeight + 47 : 0
        return firstSteps + (showsStandaloneAddExpenseButton ? 70 : 0)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if showsHero {
                        MonthlySpendHero(
                            amount: expenseStore.summary.totalMine,
                            categoryBreakdown: expenseStore.summary.categoryBreakdown,
                            comparison: expenseStore.spendComparison,
                            isLoading: isLoadingMonth,
                            reloadToken: arcReloadToken,
                            collapseProgress: collapseProgress,
                            isAmountHidden: isTopBarCollapsed,
                            displayedReveal: $arcReveal
                        )
                        .id(expenseStore.period)
                        .transition(monthContentTransition)
                        .reportHomeHeroScrollOffset()
                        .background(DayScrubHapticsInstaller(haptics: dayScrubHaptics))
                        .listRowInsets(EdgeInsets(top: -2, leading: 0, bottom: 0, trailing: 0))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }

                    // The hero's top inset (-2) cancels the 2pt content margin, leaving no gap above the graph;
                    // the button adds 14pt below so it doesn't crowd the graph.
                    if showsStandaloneAddExpenseButton {
                        addExpenseButton
                            .listRowInsets(EdgeInsets(top: 14, leading: 0, bottom: 0, trailing: 0))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                }

                if expenseStore.period == .currentMonth && !isLoadingMonth {
                    FirstStepsCard(
                        onAddExpense: onAddExpense,
                        onInviteFriend: { navigator.pendingScreen = .profile },
                        onSeeBalances: { navigator.pendingScreen = .balances },
                        height: $firstStepsHeight
                    )
                }
                pendingAcceptanceSection
                incomingProposalsSection
                expenseList
            }
            .listStyle(.insetGrouped)
            .readableContentWidth()
            .coordinateSpace(name: "homeScroll")
            .trackHomeScrollCollapse($collapseProgress)
            // The whole list, not its readable column: the top bar centres its title on the bar.
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                listWidth = frame.width
                listMinX = frame.minX
            }
            .contentMargins(.top, 2, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .background(HomeTheme.background.ignoresSafeArea())
            .readsVisibleHeight($listHeight)
            .animation(monthChangeAnimation, value: expenseStore.period)
            .onChange(of: expenseStore.period) { _, _ in
                // Month jumps from + / edit also keep this binding; reset so the dots can fill again.
                var reset = Transaction()
                reset.disablesAnimations = true
                withTransaction(reset) { arcReveal = 0 }
            }
            .navigationBarTitleDisplayMode(.inline)
            .hidesTabBar(isSearchPresented)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    HomeCollapsingTopBar(
                        period: expenseStore.period,
                        amount: expenseStore.summary.totalMine,
                        isCollapsed: isTopBarCollapsed,
                        isLoading: isLoadingMonth,
                        containerWidth: listWidth,
                        containerMinX: listMinX
                    )
                }
                // Adjacent trailing items share one glass capsule on iOS 26, so calendar and search read as a group.
                ToolbarItem(placement: .topBarTrailing) {
                    HomeTopBarCalendarButton(
                        period: expenseStore.period,
                        onPickMonth: { showMonthPicker = true }
                    )
                    .tint(HomeTheme.text)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HomeTopBarSearchButton(onSearch: openSearch)
                        .tint(HomeTheme.text)
                }
            }
            // The month-over-month comparison moves on a day at midnight in Loam's time zone, which can
            // differ from the device's, and catches up on coming back to Loam after one passed.
            .task { await recomputeAtEachMidnight() }
            .onChange(of: showMonthPicker || showAllPendingExpenses || selectedExpense != nil || actionRequest != nil || isPresentingExpenseAction || isSearchPresented, initial: true) { _, isOpen in
                hasSheetOpen.wrappedValue = isOpen
            }
            .onAppear {
                isHomeVisible = true
                dayScrubHaptics.days = { scrubbedDays }
            }
            .onDisappear {
                isHomeVisible = false
                dayScrubHaptics.days = nil
                ToastCenter.shared.setUpdating(false)
            }
            .task(id: expenseStore.isUpdatingShownMonth) { await showUpdatingToast() }
            .task(id: UnseenTrigger(
                userId: authSession.userId, expenseCount: expenseStore.expenses.count,
                isLoading: isLoadingMonth, hasLoaded: expenseStore.hasLoadedPeriod,
                isActive: scenePhase == .active && isHomeVisible
            )) {
                await highlightUnseenApplePayExpenses()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { expenseStore.recomputeSummary() }
            }
            // Without the hero nothing reports the scroll position, so the bar can't expand again by itself.
            .onChange(of: showsHero) { _, shows in
                guard !shows else { return }
                collapseProgress = 0
                isTopBarCollapsed = false
            }
            .onChange(of: collapseProgress) { _, progress in
                let collapsed = HomeTopBarCollapse.isCollapsed(after: progress, was: isTopBarCollapsed)
                guard collapsed != isTopBarCollapsed else { return }
                withAnimation(HomeTopBarCollapse.animation(reduceMotion: reduceMotion)) {
                    isTopBarCollapsed = collapsed
                }
            }
            .task(id: SearchTrigger(text: searchText, revision: expenseStore.searchRevision)) {
                await runSearch()
            }
            .task(id: authSession.userId) {
                await expenseStore.loadIfNeeded(userId: authSession.userId)
            }
            .refreshable {
                await expenseStore.refresh(userId: authSession.userId)
            }
        }
        // The top bar's search button opens this; pulling the list down only refreshes.
        // It covers the whole stack, top bar included, instead of hiding the bar: hiding it
        // shrinks the list's top inset, which pulls the list past its top and shows the refresh spinner.
        .overlay {
            if isSearchPresented { searchOverlay }
        }
        .sheet(isPresented: $showMonthPicker) {
            MonthPickerSheet(period: expenseStore.period) { newPeriod in
                guard let userId = authSession.userId, newPeriod != expenseStore.period else { return }
                showsAddExpenseButtonDuringMonthLoad = showsStandaloneAddExpenseButton
                withAnimation(monthChangeAnimation) {
                    _ = expenseStore.applyPeriod(newPeriod)
                }
                Task { await expenseStore.refresh(userId: userId) }
            }
        }
        .sheet(isPresented: $showAllPendingExpenses) {
            if let userId = authSession.userId {
                PendingExpensesSheet(myUserId: userId)
            }
        }
        .expenseActionsHost(selectedExpense: $selectedExpense, request: $actionRequest, isPresentingAction: $isPresentingExpenseAction)
        .task(id: showMonthPicker || showAllPendingExpenses ? nil : recurringReminderRoute) {
            guard !showMonthPicker, !showAllPendingExpenses, let recurringReminderRoute else { return }
            await openRecurringReminder(recurringReminderRoute)
        }
        // Waits while another sheet is up; a newer id cancels the older lookup.
        .task(id: showMonthPicker || showAllPendingExpenses ? nil : navigator.pendingExpenseId) {
            guard !showMonthPicker, !showAllPendingExpenses, let id = navigator.pendingExpenseId else { return }
            await openPendingExpense(id)
        }
    }

    private struct UnseenTrigger: Equatable {
        let userId: UUID?
        let expenseCount: Int
        let isLoading: Bool
        /// The server's rows can replace the saved ones without changing how many there are.
        let hasLoaded: Bool
        let isActive: Bool
    }

    /// Marks the new Apple Pay expenses once they've been on screen for a few seconds, so paying
    /// twice without opening Loam shows both, once, and the next visit is back to normal.
    private func highlightUnseenApplePayExpenses() async {
        guard let userId = authSession.userId, !isLoadingMonth,
              scenePhase == .active, isHomeVisible else { return }
        var unseen = UnseenApplePayExpenses.unseen(among: expenseStore.expenses.map(\.id), userId: userId)
        #if DEBUG
        if let held = UnseenHighlight.debugSeedCount {
            unseenApplePayIds = Set(expenseStore.expenses.prefix(held).map(\.id))
            return
        }
        #endif
        if unseen.isEmpty, unseenApplePayIds.isEmpty { return }
        unseen.formUnion(unseenApplePayIds.intersection(expenseStore.expenses.map(\.id)))
        withAnimation(.easeOut(duration: 0.3)) { unseenApplePayIds = unseen }
        guard !unseen.isEmpty else { return }
        try? await Task.sleep(for: .seconds(3))
        guard !Task.isCancelled else { return }
        UnseenApplePayExpenses.markSeen(unseen, userId: userId)
        withAnimation(.easeOut(duration: 0.8)) { unseenApplePayIds.subtract(unseen) }
    }

    private func openRecurringReminder(_ route: NotificationRoute) async {
        guard let userId = authSession.userId, let reminder = route.recurringReminder,
              pushStore.pendingRoute == route else { return }
        guard route.userId == userId else {
            _ = pushStore.consumeRoute(for: userId)
            return
        }
        let expense = await expenseStore.fetchRecurringExpense(for: reminder, userId: userId)
        guard !Task.isCancelled, authSession.userId == userId,
              pushStore.pendingRoute == route else { return }
        _ = pushStore.consumeRoute(for: userId)
        if let expense {
            selectedExpense = expense
        } else {
            ToastCenter.shared.show(.warning(String(localized: "This expense was deleted or you no longer have access to it.")))
        }
    }

    /// Opens the expense a notification pointed at. One that is gone (undone, or not synced
    /// yet) leaves Expenses as it is.
    private func openPendingExpense(_ id: UUID) async {
        guard let userId = authSession.userId else {
            navigator.pendingExpenseId = nil
            return
        }
        let expense = await expenseStore.fetchExpense(id: id, userId: userId)
        guard !Task.isCancelled, authSession.userId == userId, navigator.pendingExpenseId == id else { return }
        navigator.pendingExpenseId = nil
        if let expense { selectedExpense = expense }
    }

    private struct SearchTrigger: Equatable {
        let text: String
        let revision: Int
    }

    private var trimmedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Waits for a pause in typing, then searches; a newer keystroke cancels this task.
    private func runSearch() async {
        let query = trimmedSearchText
        guard query.count >= 2 else {
            searchResults = []
            lastSearchedQuery = ""
            isSearching = false
            return
        }
        isSearching = true
        // Typing waits for a pause; a refresh after a delete, edit or undo runs at once.
        if query != lastSearchedQuery {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
        }
        let found = await expenseStore.search(query, userId: authSession.userId)
        guard !Task.isCancelled else { return }
        searchResults = found
        lastSearchedQuery = query
        isSearching = false
    }

    private var searchResultsByDay: [(date: Date, expenses: [ExpenseRecord])] {
        let calendar = AppPreferences.calendar
        return Dictionary(grouping: searchResults) { calendar.startOfDay(for: $0.spentAt) }
            .map { (date: $0.key, expenses: $0.value.sorted { $0.createdAt > $1.createdAt }) }
            .sorted { $0.date > $1.date }
    }

    private func openSearch() {
        guard !isSearchPresented else { return }
        withAnimation(searchAnimation) { isSearchPresented = true }
    }

    private func closeSearch() {
        isSearchFieldFocused = false
        withAnimation(searchAnimation) { isSearchPresented = false }
        // Clear after the fade-out so the results don't flash to the empty state while leaving.
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !isSearchPresented else { return }
            searchText = ""
            searchResults = []
        }
    }

    /// One curve for both directions, so closing feels like the reverse of opening.
    private var searchAnimation: Animation? {
        reduceMotion ? nil : .smooth(duration: 0.3)
    }

    private var searchOverlay: some View {
        VStack(spacing: 0) {
            searchBar
                // Grows out of the top bar's search button (top trailing) instead of sliding in from off-screen.
                .transition(.scale(scale: 0.85, anchor: .topTrailing).combined(with: .opacity))
            searchResultsView
        }
        .background(HomeTheme.background.ignoresSafeArea())
        .transition(.opacity)
    }

    private var searchBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.body.weight(.medium))
                        .foregroundStyle(HomeTheme.secondary)
                    TextField("Search expenses", text: $searchText)
                        .font(.body)
                        .tint(HomeTheme.accent)
                        .focused($isSearchFieldFocused)
                        // Tapping the search button means "I want to type", so the keyboard comes up straight away.
                        .task {
                            // Let the open animation start before the keyboard takes over the frame.
                            try? await Task.sleep(for: .milliseconds(120))
                            isSearchFieldFocused = true
                        }
                        .submitLabel(.search)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            ClearFieldIcon()
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 14)
                .frame(minHeight: FieldTileMetrics.searchHeight)
                .background(HomeTheme.surface, in: HomeTheme.cardShape)

                Button("Cancel", action: closeSearch)
                    .font(.body)
                    .foregroundStyle(HomeTheme.text)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 12)
            // Lines up with the results' readable column below it.
            .frame(maxWidth: ReadableContentWidth.standard)
        }
    }

    @ViewBuilder
    private var searchResultsView: some View {
        List {
            ForEach(searchResultsByDay, id: \.date) { section in
                Section {
                    ForEach(section.expenses) { expenseRow($0) }
                } header: {
                    Text(section.date.formatted(
                        Date.FormatStyle(timeZone: AppPreferences.calendar.timeZone).day().month(.abbreviated).year()
                    ))
                    .font(.subheadline)
                    .foregroundStyle(HomeTheme.secondary)
                    .textCase(nil)
                }
                .listCardRow()
            }
        }
        .listStyle(.insetGrouped)
        .readableContentWidth()
        .scrollContentBackground(.hidden)
        .background(HomeTheme.background.ignoresSafeArea())
        .scrollDismissesKeyboard(.interactively)
        .overlay {
            if trimmedSearchText.count < 2 {
                ContentUnavailableView("Search expenses", systemImage: "magnifyingglass",
                    description: Text("Find an expense by its title, merchant, note or place."))
            } else if searchResults.isEmpty && !isSearching {
                ContentUnavailableView.search(text: trimmedSearchText)
            }
        }
    }

    /// Recomputes the summary just after each midnight in Loam's time zone, while Home is on screen.
    private func recomputeAtEachMidnight() async {
        while !Task.isCancelled {
            let now = Date()
            guard let midnight = AppPreferences.calendar.nextDate(
                after: now,
                matching: DateComponents(hour: 0, minute: 0, second: 0),
                matchingPolicy: .nextTime
            ) else { return }
            try? await Task.sleep(for: .seconds(midnight.timeIntervalSince(now) + 1))
            guard !Task.isCancelled else { return }
            expenseStore.recomputeSummary()
        }
    }

    /// Matches Record repayment on Balances: a full-width accent capsule with subheadline text.
    private var addExpenseButton: some View {
        Button {
            onAddExpense()
        } label: {
            Label("Add expense", systemImage: "plus")
                .labelStyle(.iconAndText)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .tint(HomeTheme.accentFill)
        .buttonBorderShape(.capsule)
        .padding(.horizontal, 20)
    }

    @ViewBuilder
    private var pendingAcceptanceSection: some View {
        if !isLoadingMonth, let userId = authSession.userId {
            let allPending = expenseStore.pendingAcceptanceExpenses
            if !allPending.isEmpty {
                let preview = Array(allPending.prefix(homePendingPreviewLimit))
                let remainingCount = allPending.count - preview.count

                Section {
                    ForEach(preview) { expense in
                        PendingExpenseListRow(
                            expense: expense,
                            myUserId: userId,
                            onProposeEdit: {
                                actionRequest = .proposeEdit(expense)
                            },
                            onShowDetails: {
                                selectedExpense = expense
                            }
                        )
                    }

                    if remainingCount > 0 {
                        Button {
                            showAllPendingExpenses = true
                        } label: {
                            HStack {
                                Text("See all")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(HomeTheme.tertiary)
                            }
                        }
                        .tint(HomeTheme.text)
                        .accessibilityHint("Shows all expenses awaiting your approval")
                    }
                } header: {
                    PendingAcceptanceFormatting.sectionHeader(
                        expenses: allPending,
                        userId: userId,
                        previewLimit: homePendingPreviewLimit
                    )
                }
                .listCardRow()
            }
        }
    }

    @ViewBuilder
    private var incomingProposalsSection: some View {
        if let userId = authSession.userId {
            let proposals = expenseStore.incomingProposals(for: userId)
            if !proposals.isEmpty {
                Section {
                    ForEach(proposals) { proposal in
                        if let expense = expenseStore.expense(forProposal: proposal) {
                            EditProposalSummaryCard(
                                proposal: proposal,
                                expense: expense,
                                proposerName: SplitPartnerOption.displayName(for: proposal.proposedBy),
                                onAccept: {
                                    Task {
                                        await expenseStore.respondToProposal(
                                            proposalId: proposal.id,
                                            userId: userId,
                                            accept: true
                                        )
                                    }
                                },
                                onReject: {
                                    Task {
                                        await expenseStore.respondToProposal(
                                            proposalId: proposal.id,
                                            userId: userId,
                                            accept: false
                                        )
                                    }
                                },
                                onShowDetails: {
                                    selectedExpense = expense
                                }
                            )
                        }
                    }
                } header: {
                    Text("Suggested edits")
                        .font(.subheadline.weight(.semibold))
                        .textCase(nil)
                }
                .listCardRow()
            }
        }
    }

    @ViewBuilder
    private var expenseList: some View {
        if isLoadingMonth {
            Section {
                SkeletonRows(showsCaption: false)
            } header: {
                daySectionHeader(title: Text(verbatim: "0000000000"), total: Text(verbatim: "000000"))
                    .redacted(reason: .placeholder)
                    .skeletonPulse()
                    .accessibilityHidden(true)
            }
            .listCardRow()
        } else if expenseStore.expenses.isEmpty {
            Section {
                emptyState.centeredEmptyState(listHeight: listHeight, above: heightAboveEmptyState)
            }
            .emptyStateRow()
        } else {
            ForEach(expensesByDay, id: \.date) { section in
                Section {
                    ForEach(section.expenses) { expense in
                        expenseRow(expense)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if isCreator(of: expense) {
                                    // Avoid `role: .destructive` — it triggers immediate row removal
                                    // before the confirmation alert; tint keeps the delete styling.
                                    Button {
                                        actionRequest = .delete(expense)
                                    } label: {
                                        Label {
                                            Text("Delete")
                                                .fontWeight(.semibold)
                                        } icon: {
                                            Image(systemName: "trash")
                                        }
                                    }
                                    .tint(.red)
                                }
                            }
                            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                                if canEdit(expense) {
                                    Button {
                                        actionRequest = .edit(expense)
                                    } label: {
                                        Label {
                                            Text("Edit")
                                                .fontWeight(.semibold)
                                        } icon: {
                                            Image(systemName: "pencil")
                                        }
                                    }
                                    .tint(HomeTheme.recurringHighlight)
                                }
                                if canSplit(expense) {
                                    Button {
                                        actionRequest = .split(expense)
                                    } label: {
                                        Label {
                                            Text(expense.isShared ? "Edit split" : "Split")
                                                .fontWeight(.semibold)
                                        } icon: {
                                            Image(systemName: expense.sharedSplitSystemImage(for: authSession.userId))
                                        }
                                    }
                                    .tint(HomeTheme.accentFill)
                                }
                                if canPropose(expense) {
                                    Button {
                                        actionRequest = .proposeEdit(expense)
                                    } label: {
                                        Label {
                                            Text("Suggest changes")
                                                .fontWeight(.semibold)
                                        } icon: {
                                            Image(systemName: "square.and.pencil")
                                        }
                                    }
                                    .tint(HomeTheme.accentFill)
                                }
                            }
                    }
                } header: {
                    daySectionHeader(date: section.date, expenses: section.expenses)
                }
                .listCardRow()
            }
        }

        if !isLoadingMonth, let note = conversionNote {
            Section {
                Label(note, systemImage: "arrow.left.arrow.right")
                    .labelStyle(.compactIconAndText)
                    .font(.footnote)
                    .foregroundStyle(HomeTheme.secondary)
                    .listRowBackground(Color.clear)
            }
        }

        if !expenseStore.failingRecurringRules.isEmpty {
            Section {
                ForEach(expenseStore.failingRecurringRules) { rule in
                    Label {
                        Text("\u{201C}\(rule.displayTitle)\u{201D} didn't repeat: \(rule.generationFailure ?? ""). Edit or stop it to continue.")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                    }
                    .labelStyle(.compactIconAndText)
                    .font(.footnote)
                    .foregroundStyle(.orange)
                }
            }
            .listCardRow()
        }
    }

    private var isLoadingMonth: Bool {
        expenseStore.isLoadingMonth
    }

    /// An empty month has nothing to chart, so its empty state takes the screen instead of a zero.
    private var showsHero: Bool {
        isLoadingMonth || !expenseStore.expenses.isEmpty
    }

    private var showsStandaloneAddExpenseButton: Bool {
        guard showsAddExpenseButton else { return false }
        if isLoadingMonth { return showsAddExpenseButtonDuringMonthLoad }
        return expenseStore.period != .currentMonth || !expenseStore.expenses.isEmpty
    }

    private var monthContentTransition: AnyTransition {
        let direction = expenseStore.lastPeriodChangeDirection
        // Reduce Motion keeps a short opacity fade; the nudge is what we skip.
        guard !reduceMotion, direction != 0 else {
            return .opacity
        }
        // Nudge only on insertion. Removal stays a fade so it doesn't reuse a stale
        // direction from the outgoing hero's last-rendered transition.
        let insertX = CGFloat(direction) * 28
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(x: insertX)),
            removal: .opacity
        )
    }

    @ViewBuilder
    private var emptyState: some View {
        if expenseStore.period == .currentMonth {
            LoamEmptyState(
                title: String(localized: "No expenses this month yet"),
                message: String(localized: "Log what you spend and Loam totals your month by category. Split any expense with a friend to keep track of who owes whom."),
                illustration: .emptyHome
            ) {
                Button {
                    onAddExpense()
                } label: {
                    Label("Add an expense", systemImage: "plus")
                        .labelStyle(.iconAndText)
                        .fontWeight(.semibold)
                }
            }
        } else {
            LoamEmptyState(
                title: String(localized: "No expenses in \(expenseStore.period.displayTitle)"),
                message: String(localized: "Nothing was logged this month. Tap the month at the top to see another one."),
                illustration: .emptyPastMonth
            )
        }
    }

    private var expensesByDay: [(date: Date, expenses: [ExpenseRecord])] {
        let calendar = AppPreferences.calendar
        let listedExpenses = expenseStore.expenses.filter { expense in
            guard let userId = authSession.userId else { return true }
            return !expense.isPendingAcceptance(for: userId)
        }
        let grouped = Dictionary(grouping: listedExpenses) { expense in
            calendar.startOfDay(for: expense.spentAt)
        }
        return grouped
            .map { date, expenses in
                (
                    date: date,
                    expenses: expenses.sorted { $0.createdAt > $1.createdAt }
                )
            }
            .sorted { $0.date > $1.date }
    }

    /// The day sections for the scroll indicator's haptics. The sections counted after them are the ones
    /// `expenseList` puts below the days.
    private var scrubbedDays: DayScrubHaptics.Days {
        let hasDays = !isLoadingMonth && !expenseStore.expenses.isEmpty
        return DayScrubHaptics.Days(
            totals: hasDays ? expensesByDay.map { dayTotal(for: $0.expenses).amountMinor } : [],
            sectionsAfterDays: (conversionNote == nil ? 0 : 1) + (expenseStore.failingRecurringRules.isEmpty ? 0 : 1)
        )
    }

    private func daySectionHeader(date: Date, expenses: [ExpenseRecord]) -> some View {
        daySectionHeader(
            title: Text(daySectionTitle(for: date)),
            total: Text(MoneyFormatter.string(from: dayTotal(for: expenses)))
        )
    }

    private func daySectionHeader(title: Text, total: Text) -> some View {
        HStack(alignment: .firstTextBaseline) {
            title
                .font(.subheadline)
                .fontWeight(.regular)
                .foregroundStyle(HomeTheme.secondary)
            Spacer()
            total
                .font(.system(.subheadline, design: .rounded))
                .fontWeight(.regular)
                .foregroundStyle(HomeTheme.secondary)
                .monospacedDigit()
        }
        .textCase(nil)
    }

    private func daySectionTitle(for date: Date) -> String {
        DaySectionTitle.string(for: date)
    }

    /// In the default currency, like the month total, so a day mixing currencies adds up.
    private func dayTotal(for expenses: [ExpenseRecord]) -> Money {
        guard let userId = authSession.userId else {
            return expenses.first?.money ?? Money(amountMinor: 0, currencyCode: AppPreferences.defaultCurrencyCode)
        }
        return ExpenseStore.makeSummary(expenses: expenses, userId: userId, rates: ExchangeRateStore.shared.rates).totalMine
    }

    /// Warns that totals leave out expenses in another currency whose rates haven't loaded.
    /// How conversion works is explained once, in the default currency picker.
    private var conversionNote: String? {
        let summary = expenseStore.summary
        guard summary.unconvertedCount > 0 else { return nil }
        let count = summary.unconvertedCount
        let currency = summary.totalMine.currencyCode
        return String(localized: "\(count) expenses in another currency aren't counted in \(currency) totals until exchange rates load.")
    }

    private func expenseRow(_ expense: ExpenseRecord) -> some View {
        HomeExpenseRow(
            expense: expense,
            myUserId: authSession.userId,
            highlightsRecurringIcon: expenseStore.isInitialRecurringOccurrence(expense),
            isWaitingToSync: offlineSync.pendingExpenseIds.contains(expense.id),
            isNewFromApplePay: unseenApplePayIds.contains(expense.id)
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        // A pointer on iPad lights up the row it would open.
        .hoverEffect(.highlight)
        .listRowInsets(HomeTheme.rowInsets)
        // End the separator exactly where the amount ends, whatever the device's list margin.
        .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
        .onTapGesture {
            if unseenApplePayIds.remove(expense.id) != nil, let userId = authSession.userId {
                UnseenApplePayExpenses.markSeen([expense.id], userId: userId)
            }
            selectedExpense = expense
        }
        .contextMenu {
            // Someone else's expense offers no other actions, so the menu would otherwise be empty.
            if !isCreator(of: expense) {
                Button("View details", systemImage: "info.circle") {
                    selectedExpense = expense
                }
            }
            if canEdit(expense) {
                Button("Edit", systemImage: "pencil") {
                    actionRequest = .edit(expense)
                }
            }
            if canSplit(expense) {
                Button(
                    expense.isShared ? "Edit split" : "Split",
                    systemImage: expense.sharedSplitSystemImage(for: authSession.userId)
                ) {
                    actionRequest = .split(expense)
                }
            }
            if isCreator(of: expense) {
                Button(role: .destructive) {
                    actionRequest = .delete(expense)
                } label: {
                    DestructiveMenuLabel(title: "Delete", systemImage: "trash")
                }
            }
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Shows expense details")
    }

    // Only the creator can change or delete an expense; the server rejects anyone else.
    private func isCreator(of expense: ExpenseRecord) -> Bool {
        guard let userId = authSession.userId else { return false }
        return expense.createdBy == userId
    }

    private func canSplit(_ expense: ExpenseRecord) -> Bool {
        isCreator(of: expense)
            && !expense.isRefunded
            && SplitPartnerOption.isSplitAvailable(usesRemoteBackend: SupabaseConfig.isConfigured)
    }

    private func canEdit(_ expense: ExpenseRecord) -> Bool {
        isCreator(of: expense) && !expense.isRefunded
    }

    /// Participants who already answered a shared expense can suggest changes;
    /// pending ones get the same option from the pending actions bar.
    private func canPropose(_ expense: ExpenseRecord) -> Bool {
        guard let userId = authSession.userId,
              expense.createdBy != userId,
              expense.shareRecord(for: userId) != nil else { return false }
        return !expense.isPendingAcceptance(for: userId) && !expense.isRefunded
    }
}

#Preview {
    HomeView()
        .environmentObject(AuthSession())
        .environmentObject(ExpenseStore())
        .environmentObject(PushNotificationStore.shared)
        .environmentObject(AppNavigator())
        .environmentObject(ConnectionStore())
}
