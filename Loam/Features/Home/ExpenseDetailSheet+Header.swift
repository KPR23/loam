import SwiftUI

extension ExpenseDetailSheet {
    /// The name, category and date are said here, so the rows below hold only what is left.
    var header: some View {
        VStack(spacing: 0) {
            CategoryIconTile(systemImage: viewerCategory.systemImage, color: viewerCategory.color, size: 64)

            ExpenseTitleLabel(
                title: expense.displayTitle,
                showsAI: expense.displayTitleCorrectedByAI,
                aiAccessibilityLabel: expense.hasCustomTitle ? ExpenseTitleLabel.titleAILabel : ExpenseTitleLabel.merchantAILabel,
                alignment: .center
            )
            .font(.system(.title3, design: .rounded).weight(.semibold))
            .foregroundStyle(HomeTheme.text)
            .padding(.top, 12)

            categoryAndDate
                .padding(.top, 2)

            Text(MoneyFormatter.string(from: expense.isShared ? myShare : expense.money))
                .font(.system(size: 40, weight: .bold, design: .rounded))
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
            .padding(.top, 2)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private var categoryAndDate: some View {
        let date = expense.spentAt.formattedInAppTimeZone(.init(date: .abbreviated, time: .omitted))
        Group {
            if canFileOwnCategory {
                VStack(spacing: 0) {
                    categoryPicker
                        .padding(.vertical, 6)
                    Text(date)
                }
            } else {
                let name = viewerCategory.displayName
                HStack(spacing: 5) {
                    Text(verbatim: name == expense.displayTitle ? date : "\(name) · \(date)")
                    if expense.categoryCorrectedByAI == true, isOwner {
                        Image(systemName: "sparkles")
                            .font(.system(.footnote, design: .rounded).weight(.semibold))
                            .accessibilityLabel("Category chosen by Loam AI")
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .font(.system(.subheadline, design: .rounded))
        .foregroundStyle(HomeTheme.secondary)
    }

    /// Someone who accepted another person's expense files it where they like, so for them the category is a button.
    private var categoryPicker: some View {
        ExpenseCategoryPicker(
            category: ownCategoryBinding,
            style: .capsule,
            addable: addableSenderCategory,
            onAdd: { _ in
                guard let myUserId else { return }
                Task { await expenseStore.addSenderCategory(for: expense, userId: myUserId) }
            }
        )
        // Its tap area reaches past the capsule; the spacing around it starts at what shows.
        .padding(.vertical, -4)
    }

    // MARK: - Actions

    /// Everything but Delete, which stays in the menu.
    @ViewBuilder
    var actions: some View {
        if hasActions {
            HStack(alignment: .top, spacing: 28) {
                if canEdit, let onEdit {
                    actionButton("Edit", systemImage: "pencil", accessibilityLabel: "Edit", action: onEdit)
                }
                if canSplit, let onSplit {
                    actionButton(
                        expense.isShared ? "Edit split" : "Split",
                        systemImage: expense.sharedSplitSystemImage(for: myUserId),
                        accessibilityLabel: expense.isShared ? "Edit split" : "Split expense",
                        action: onSplit
                    )
                }
                if canProposeEdit, let onProposeEdit {
                    actionButton("Suggest changes", systemImage: "square.and.pencil", accessibilityLabel: "Suggest changes", action: onProposeEdit)
                }
                if let onMarkRefunded {
                    if expense.isRefunded {
                        actionButton("Undo refund", systemImage: "arrow.uturn.forward", accessibilityLabel: "Undo refund", action: onMarkRefunded)
                    } else {
                        actionButton("Refund", systemImage: "arrow.uturn.backward", accessibilityLabel: "Mark as refund") { confirmRefund = true }
                            .confirmationDialog("Mark as refund?", isPresented: $confirmRefund, titleVisibility: .visible) {
                                Button("Mark as refund", action: onMarkRefunded)
                            } message: {
                                Text(refundConfirmMessage)
                            }
                    }
                }
            }
        }
    }

    /// `accessibilityLabel` says in full what the short title under the icon leaves out.
    private func actionButton(
        _ title: LocalizedStringKey,
        systemImage: String,
        accessibilityLabel: LocalizedStringKey,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 52, height: 52)
                    .background(HomeTheme.surface, in: Circle())
                Text(title)
                    .font(.system(.footnote, design: .rounded).weight(.medium))
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(HomeTheme.text)
            .frame(minWidth: 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(LoamPressStyle())
        .accessibilityLabel(accessibilityLabel)
    }

    // MARK: - Facts

    /// What the header doesn't say already.
    @ViewBuilder
    var facts: some View {
        let merchant = expense.hasCustomTitle ? expense.merchantSubtitle : nil
        let location = FeatureFlags.places ? expense.location : nil
        let note = ExpenseName.trimmed(expense.note)
        if merchant != nil || location != nil || note != nil || expense.isShared || convertedAmount != nil {
            Section {
                if let merchant {
                    InfoRow(label: "Merchant") { alignment in
                        ExpenseTitleLabel(
                            title: merchant,
                            showsAI: expense.merchantCorrectedByAI == true,
                            aiAccessibilityLabel: ExpenseTitleLabel.merchantAILabel,
                            alignment: alignment
                        )
                    }
                }

                if let location {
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

                if expense.isShared {
                    InfoRow("Paid by", value: shareLabel(for: expense.paidBy))
                }

                if let convertedAmount, let exchangeRate {
                    InfoRow(
                        expense.isShared ? "Your share in \(defaultCurrency)" : "In \(defaultCurrency)",
                        value: ConvertedAmount.marked(MoneyFormatter.string(from: convertedAmount), isConverted: true)
                    )
                    InfoRow(expense.spentAt > Date() ? "Today’s rate" : "Rate that day", value: exchangeRate)
                }

                if let note {
                    InfoRow(label: "Note") { _ in
                        Text(note)
                    }
                }
            }
            .monospacedDigit()
            .listCardRow()
        }
    }
}
