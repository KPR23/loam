import SwiftUI

extension ExpenseDetailSheet {
    private var largeHeader: Bool {
        #if DEBUG
        variant == .largeHeader
        #else
        false
        #endif
    }

    var header: some View {
        VStack(spacing: 0) {
            CategoryIconTile(systemImage: viewerCategory.systemImage, color: viewerCategory.color, size: largeHeader ? 104 : 64)

            Text(MoneyFormatter.string(from: expense.isShared ? myShare : expense.money))
                .font(largeHeader ? .system(size: 52, weight: .bold, design: .rounded) : .system(.largeTitle, design: .rounded).bold())
                .monospacedDigit()
                .strikethrough(expense.isRefunded)
                .foregroundStyle(expense.isRefunded ? HomeTheme.tertiary : HomeTheme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.top, 16)

            Group {
                if expense.isShared {
                    Text("Your share of \(MoneyFormatter.string(from: expense.money))")
                        .foregroundStyle(HomeTheme.secondary)
                }
                if expense.isRefunded {
                    Text("Refunded")
                        .fontWeight(.medium)
                        .foregroundStyle(HomeTheme.tertiary)
                }
            }
            .font(.system(.subheadline, design: .rounded))
            .padding(.top, 4)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 16)
        .padding(.vertical, largeHeader ? 32 : 0)
    }

    /// Someone who accepted another person's expense files it where they like, so for them the category is a button.
    private var categoryPicker: some View {
        ExpenseCategoryPicker(
            category: ownCategoryBinding,
            style: .row,
            addable: addableSenderCategory,
            onAdd: { _ in
                guard let myUserId else { return }
                Task { await expenseStore.addSenderCategory(for: expense, userId: myUserId) }
            }
        )
    }

    // MARK: - Actions

    var actionsMenu: some View {
        Menu {
            if canEdit, let onEdit {
                Button("Edit", systemImage: "pencil", action: onEdit)
            }
            if canSplit, let onSplit {
                Button(
                    expense.isShared ? "Edit split" : "Split expense",
                    systemImage: expense.sharedSplitSystemImage(for: myUserId),
                    action: onSplit
                )
            }
            if canProposeEdit, let onProposeEdit {
                Button("Suggest changes", systemImage: "square.and.pencil", action: onProposeEdit)
            }
            if let onMarkRefunded {
                if expense.isRefunded {
                    Button("Undo refund", systemImage: "arrow.uturn.forward") { onMarkRefunded(false) }
                } else {
                    Button("Mark as refund", systemImage: "arrow.uturn.backward") {
                        guard !expense.isRefunded else { return }
                        requestedConfirmation = .refund
                    }
                }
            }
            if onDelete != nil {
                Divider()
                Button(role: .destructive, action: { requestedConfirmation = .delete }) {
                    DestructiveMenuLabel(title: "Delete", systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .tint(HomeTheme.text)
        .accessibilityLabel("Expense actions")
        .afterMenuDismissal($requestedConfirmation) { request in
            switch request {
            case .refund: confirmRefund = !expense.isRefunded
            case .delete: confirmDelete = true
            }
        }
        .confirmationDialog("Mark as refund?", isPresented: $confirmRefund, titleVisibility: .visible) {
            Button("Mark as refund") {
                guard !expense.isRefunded else { return }
                onMarkRefunded?(true)
            }
        } message: {
            Text(refundConfirmMessage)
        }
        .expenseDeleteDialog(isPresented: $confirmDelete, expense: expense, onEditSplit: canSplit ? onSplit : nil) { mode in
            onDelete?(mode)
        }
        .onChange(of: expense.isRefunded) { _, refunded in
            guard refunded else { return }
            if requestedConfirmation == .refund { requestedConfirmation = nil }
            confirmRefund = false
        }
    }

    // MARK: - Facts

    var facts: some View {
        Section {
            InfoRow(label: "Title") { alignment in
                ExpenseTitleLabel(
                    title: expense.displayTitle,
                    showsAI: expense.displayTitleCorrectedByAI,
                    aiAccessibilityLabel: expense.hasCustomTitle ? ExpenseTitleLabel.titleAILabel : ExpenseTitleLabel.merchantAILabel,
                    alignment: alignment
                )
            }
            InfoRow("Date", value: expense.spentAt.formattedInAppTimeZone(.init(date: .abbreviated, time: .omitted)))
            categoryRow

            if expense.isShared {
                InfoRow("Paid by", value: shareLabel(for: expense.paidBy))
            }

            conversionRow

            if expense.hasCustomTitle, let merchant = expense.merchantSubtitle {
                InfoRow(label: "Merchant") { alignment in
                    ExpenseTitleLabel(
                        title: merchant,
                        showsAI: expense.merchantCorrectedByAI == true,
                        aiAccessibilityLabel: ExpenseTitleLabel.merchantAILabel,
                        alignment: alignment
                    )
                }
            }

            if FeatureFlags.places, let location = expense.location {
                LabeledContent("Location") {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(location.name)
                        if let subtitle = location.displaySubtitle {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(HomeTheme.secondary)
                        }
                    }
                }
            }

            if let note = ExpenseName.trimmed(expense.note) {
                InfoRow(label: "Note") { _ in
                    Text(note)
                }
            }
        }
        .monospacedDigit()
        .listCardRow()
    }

    @ViewBuilder
    private var categoryRow: some View {
        let showsAI = expense.categoryCorrectedByAI == true && isOwner
        if canFileOwnCategory {
            LabeledContent("Category") { categoryPicker }
        } else if viewerCategory.displayName != expense.displayTitle || showsAI {
            InfoRow(label: "Category") { _ in
                HStack(spacing: 5) {
                    Text(viewerCategory.displayName)
                    if showsAI {
                        Image(systemName: "sparkles")
                            .font(.system(.footnote, design: .rounded).weight(.semibold))
                            .accessibilityLabel("Category chosen by Loam AI")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var conversionRow: some View {
        if let convertedAmount, let exchangeRate {
            InfoRow(label: expense.isShared ? "Your share in \(defaultCurrency)" : "In \(defaultCurrency)") { alignment in
                VStack(alignment: alignment, spacing: 2) {
                    Text(ConvertedAmount.marked(MoneyFormatter.string(from: convertedAmount), isConverted: true))
                    Text(exchangeRate)
                        .font(.footnote)
                }
            }
        }
    }
}

extension ExpenseDetailSheet {
    var canOfferRepeat: Bool {
        canEdit && isOwner && !expense.isRecurring && !expense.isShared
    }

    private var canRepeat: Bool {
        canOfferRepeat && (subscriptions.isPro || (recurringCount ?? FreePlan.recurringExpenses) < FreePlan.recurringExpenses)
    }

    @ViewBuilder
    var suggestions: some View {
        let split = canSplit && !expense.isShared
        let note = canEdit && ExpenseName.trimmed(expense.note) == nil
        if split || note || canRepeat {
            Section {
                FieldTilePair {
                    if split, let onSplit {
                        suggestion("Split", symbol: expense.sharedSplitSystemImage(for: myUserId), action: onSplit)
                    }
                    if note {
                        suggestion("Add note", symbol: "note.text") { addingNote = true }
                    }
                    if canRepeat {
                        suggestion("Repeat", symbol: "repeat") { repeatingExpense = true }
                    }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
            .listSectionSpacing(FieldTileMetrics.groupSpacing)
        }
    }

    private func suggestion(_ title: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol).foregroundStyle(HomeTheme.accent)
                Text(title)
                    .font(.system(.footnote, design: .rounded).weight(.medium))
                    .multilineTextAlignment(.center)
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .fieldTileSurface()
        }
        .buttonStyle(LoamPressStyle())
    }

    @ViewBuilder
    var spendingContext: some View {
        if let myUserId, pendingActions == nil, expenseStore.currentUserId == myUserId,
           expenseStore.hasLoadedPeriod, expenseStore.period == DatePeriod(from: expense.spentAt) {
            let summary = expenseStore.summary
            if summary.unconvertedCount == 0,
               let slice = summary.categoryBreakdown.first(where: { $0.category == viewerCategory }) {
                let total = Money(amountMinor: slice.amountMinor, currencyCode: summary.totalMine.currencyCode)
                Section {
                    LabeledContent {
                        Text(MoneyFormatter.string(from: total)).fontWeight(.semibold).monospacedDigit()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(viewerCategory.displayName)
                            Text(expenseStore.period == .currentMonth ? String(localized: "This month") : expenseStore.period.headerTitle())
                                .font(.footnote)
                                .foregroundStyle(HomeTheme.secondary)
                        }
                    }
                }
                .listCardRow()
            }
            let similar = recentExpenses(for: myUserId)
            if !similar.isEmpty {
                Section {
                    ForEach(similar) { other in
                        similarRow(other, userId: myUserId)
                    }
                } header: {
                    markSectionHeader("Similar expenses")
                }
                .listRowCard()
            }
        }
    }

    private func recentExpenses(for userId: UUID) -> [ExpenseRecord] {
        let merchant = ExpenseName.trimmed(expense.merchant)?.lowercased()
        let category = viewerCategory
        let currentID = expense.id
        return Array(expenseStore.expenses.filter { other in
            guard other.id != currentID, other.acceptedShareMinor(for: userId) > 0 else { return false }
            return other.spendCategory(for: userId) == category
                || (merchant != nil && ExpenseName.trimmed(other.merchant)?.lowercased() == merchant)
        }.sorted { $0.spentAt > $1.spentAt }.prefix(3))
    }

    private func similarRow(_ other: ExpenseRecord, userId: UUID) -> some View {
        let category = other.spendCategory(for: userId)
        return ListRowLayout {
            ListMark(.icon(category.systemImage, color: category.color))
        } content: {
            Text(other.displayTitle).font(.system(.body, design: .rounded))
            Text(DaySectionTitle.string(for: other.spentAt, showsYearOutsideCurrent: true))
                .font(.footnote)
                .foregroundStyle(HomeTheme.secondary)
        } trailing: {
            Text(MoneyFormatter.string(from: other.share(for: userId)))
                .font(.system(.body, design: .rounded).weight(.semibold))
                .monospacedDigit()
        }
    }
}
