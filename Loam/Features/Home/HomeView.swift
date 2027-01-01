import SwiftUI

struct HomeView: View {
    @EnvironmentObject var authSession: AuthSession
    @EnvironmentObject var expenseStore: ExpenseStore
    @EnvironmentObject private var pushStore: PushNotificationStore
    @EnvironmentObject private var navigator: AppNavigator
    @ObservedObject var offlineSync = OfflineSync.shared
    @Environment(\.accessibilityReduceMotion) var reduceMotion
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
    @State var actionRequest: ExpenseActionRequest?
    @State private var isPresentingExpenseAction = false
    @State var expensePendingDelete: ExpenseRecord?
    @State var selectedExpense: ExpenseRecord?
    @State var showAllPendingExpenses = false
    @State var searchText = ""
    @State var isSearchPresented = false
    @State var searchResults: [ExpenseRecord] = []
    @State var isSearching = false
    @State var lastSearchedQuery = ""
    @FocusState var isSearchFieldFocused: Bool
    /// Apple Pay expenses on screen that the member hasn't seen yet; cleared a moment after they show.
    @State var unseenApplePayIds: Set<UUID> = []
    @State private var isHomeVisible = false
    @State private var dayScrubHaptics = DayScrubHaptics()

    let homePendingPreviewLimit = 2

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

    @State var listHeight: CGFloat = 0
    @State private var firstStepsHeight: CGFloat = 0

    /// What an empty month still shows over its empty state.
    var heightAboveEmptyState: CGFloat {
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
                        .demoTourTarget(.month)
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

                if expenseStore.period == .currentMonth && !isLoadingMonth && !authSession.isTryingDemo {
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
            .onChange(of: showMonthPicker || showAllPendingExpenses || selectedExpense != nil || actionRequest != nil || expensePendingDelete != nil || isPresentingExpenseAction || isSearchPresented, initial: true) { _, isOpen in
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
        .demoTourTarget(.addExpense)
        .padding(.horizontal, 20)
    }

    var isLoadingMonth: Bool {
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
}

#Preview {
    HomeView()
        .environmentObject(AuthSession())
        .environmentObject(ExpenseStore())
        .environmentObject(PushNotificationStore.shared)
        .environmentObject(AppNavigator())
        .environmentObject(ConnectionStore())
}
