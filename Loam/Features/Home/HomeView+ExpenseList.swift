import SwiftUI

extension HomeView {
    @ViewBuilder
    var expenseList: some View {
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
                                if canDelete(expense) {
                                    // Avoid `role: .destructive` — it triggers immediate row removal
                                    // before the confirmation; tint keeps the delete styling.
                                    Button {
                                        askToDelete(expense)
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
    var scrubbedDays: DayScrubHaptics.Days {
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

    func expenseRow(_ expense: ExpenseRecord, inSearch: Bool = false) -> some View {
        // Search covers the month list, which can hold the same expense; only the row on screen asks.
        let asksToDelete = expensePendingDelete?.id == expense.id && inSearch == isSearchPresented
        return HomeExpenseRow(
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
            if canDelete(expense) {
                Button(role: .destructive) {
                    askToDelete(expense)
                } label: {
                    DestructiveMenuLabel(title: "Delete", systemImage: "trash")
                }
            }
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Shows expense details")
        .expenseDeleteDialog(
            isPresented: Binding(
                get: { asksToDelete },
                set: { if !$0, asksToDelete { expensePendingDelete = nil } }
            ),
            expense: expense,
            onEditSplit: canSplit(expense) ? { actionRequest = .split(expense) } : nil,
            onDelete: { mode in
                guard let userId = authSession.userId else { return }
                Task { await expenseStore.deleteWithUndo(id: expense.id, userId: userId, recurringMode: mode) }
            }
        )
    }

    /// Deferred until the swipe actions or menu finish dismissing, so the row stays put until confirmed.
    private func askToDelete(_ expense: ExpenseRecord) {
        Task { @MainActor in
            expensePendingDelete = expense
        }
    }

    /// Nothing can be deleted from the demo.
    private func canDelete(_ expense: ExpenseRecord) -> Bool { isCreator(of: expense) && !authSession.isTryingDemo }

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
