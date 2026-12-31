import SwiftUI

extension ExpenseDetailSheet {
    /// Accepted is the usual case, so a check on the avatar is enough; only what still needs attention gets a word.
    func shareRow(_ share: ExpenseShareRecord) -> some View {
        // A refunded expense can't be answered anymore, so a pending share isn't waiting on anyone.
        let needsWord = share.status != .accepted && !(expense.isRefunded && share.status == .pending)
        return ListRowLayout {
            ListMark(.person(share.userId, name: shareLabel(for: share.userId)))
                .markBadge("checkmark", color: .green, isShown: share.status == .accepted)
        } content: {
            Text(shareLabel(for: share.userId))
                .font(.system(.body, design: .rounded))
                .foregroundStyle(HomeTheme.text)
                .lineLimit(2)
        } trailing: {
            VStack(alignment: .trailing, spacing: 2) {
                Text(MoneyFormatter.string(from: Money(amountMinor: share.amountMinor, currencyCode: expense.currency)))
                    .font(.system(.body, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(HomeTheme.text)
                if needsWord {
                    responseLabel(for: share.status, compact: true)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(share.status == .accepted ? Text("Accepted") : Text(verbatim: ""))
    }

    /// What the expense was made of and who had each part. Whatever no item covers shows last, as the rest.
    var itemsSection: some View {
        let seed = ItemSplitDraft(expense: expense, myUserId: expense.createdBy)
        return Section("Items") {
            ForEach(expense.items) { item in
                itemRow(name: item.name, amountMinor: item.amountMinor, assignees: item.assigneeIds)
            }
            if expense.unlistedMinor > 0 {
                itemRow(
                    name: String(localized: "The rest"),
                    amountMinor: expense.unlistedMinor,
                    assignees: seed.unlistedAssignees,
                    splitUnevenly: seed.mode == .amounts
                )
            }
        }
        .listCardRow()
    }

    private func itemRow(name: String, amountMinor: Int, assignees: [UUID]?, splitUnevenly: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(name)
                Spacer()
                Text(MoneyFormatter.string(from: Money(amountMinor: amountMinor, currencyCode: expense.currency)))
                    .monospacedDigit()
                    .foregroundStyle(HomeTheme.secondary)
            }
            if expense.isShared {
                if splitUnevenly {
                    Text("Split unevenly")
                        .font(.footnote)
                        .foregroundStyle(HomeTheme.secondary)
                } else if let assignees {
                    HStack(spacing: -6) {
                        ForEach(assignees, id: \.self) { userId in
                            AvatarView(userId: userId, size: 22, name: shareLabel(for: userId))
                                .overlay { Circle().strokeBorder(HomeTheme.surface, lineWidth: 2) }
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(assignees.map(shareLabel(for:)).formatted(.list(type: .and)))
                } else {
                    Label("Everyone", systemImage: "person.2.fill")
                        .labelStyle(.compactIconAndText)
                        .font(.footnote)
                        .foregroundStyle(HomeTheme.secondary)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
