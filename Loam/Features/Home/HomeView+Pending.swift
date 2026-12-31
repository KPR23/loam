import SwiftUI

extension HomeView {
    @ViewBuilder
    var pendingAcceptanceSection: some View {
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
    var incomingProposalsSection: some View {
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
}
