import SwiftUI

extension ExpenseDetailSheet {
    private enum StatusRole {
        case proposed
        case awaitingDecision
        case share(ExpenseShareStatus)
    }

    private struct StatusRow: Identifiable {
        let id: UUID
        let role: StatusRole
    }

    /// Suggested changes still waiting for the owner, then who proposed them,
    /// who still has to decide, and anyone else whose share would change.
    @ViewBuilder
    var statusSection: some View {
        Section {
            ForEach(proposals) { proposal in
                proposalCard(proposal)

                ForEach(statusRows(for: proposal)) { row in
                    ListRow(Text(shareLabel(for: row.id)), mark: ListMark(.person(row.id, name: SplitPartnerOption.displayName(for: row.id)))) {
                        statusRoleLabel(row.role)
                    }
                    .accessibilityElement(children: .combine)
                    .listRowInsets(HomeTheme.rowInsets)
                }
            }
        } header: {
            Text("Status")
        } footer: {
            Text(statusFooter)
        }
        .listCardRow()
    }

    /// The proposer, then the owner who has to decide, then anyone else
    /// (excluding both) whose current share amount this proposal would change.
    private func statusRows(for proposal: ExpenseEditProposal) -> [StatusRow] {
        var rows: [StatusRow] = [StatusRow(id: proposal.proposedBy, role: .proposed)]
        if proposal.proposedBy != expense.createdBy {
            rows.append(StatusRow(id: expense.createdBy, role: .awaitingDecision))
        }
        let exclude: Set<UUID> = [proposal.proposedBy, expense.createdBy]
        let currentAmounts = Dictionary(uniqueKeysWithValues: expense.shares.map { ($0.userId, $0.amountMinor) })
        let statusByUser = Dictionary(uniqueKeysWithValues: expense.shares.map { ($0.userId, $0.status) })
        for share in proposal.shares where !exclude.contains(share.userId) {
            guard currentAmounts[share.userId] != share.amountMinor else { continue }
            rows.append(StatusRow(id: share.userId, role: .share(statusByUser[share.userId] ?? .pending)))
        }
        return rows
    }

    @ViewBuilder
    private func statusRoleLabel(_ role: StatusRole) -> some View {
        switch role {
        case .proposed:
            responseLabel("Proposed changes", systemImage: "square.and.pencil", color: HomeTheme.accent)
        case .awaitingDecision:
            responseLabel("Awaiting response", systemImage: "clock.fill", color: .orange)
        case .share(let status):
            responseLabel(for: status)
        }
    }

    private func proposalCard(_ proposal: ExpenseEditProposal) -> some View {
        let proposerIsMe = proposal.proposedBy == myUserId
        let ownerName = SplitPartnerOption.displayName(for: expense.createdBy)
        let isResponding = respondingProposalId == proposal.id
        return EditProposalReviewCard(
            proposal: proposal,
            expense: expense,
            proposerName: proposerIsMe ? String(localized: "You") : SplitPartnerOption.displayName(for: proposal.proposedBy),
            nameFor: shareLabel(for:),
            awaitingReviewFrom: isOwner ? nil : ownerName,
            onAccept: isOwner && !isResponding ? { respond(to: proposal, accept: true) } : nil,
            onReject: isOwner && !isResponding ? { respond(to: proposal, accept: false) } : nil
        )
    }

    private func respond(to proposal: ExpenseEditProposal, accept: Bool) {
        guard let myUserId else { return }
        respondingProposalId = proposal.id
        Task {
            await expenseStore.respondToProposal(proposalId: proposal.id, userId: myUserId, accept: accept)
            respondingProposalId = nil
        }
    }

    /// The owner and the proposer are forced onto the new amounts once a
    /// proposal is applied, so only participants whose share would actually
    /// change need to answer again.
    private var affectedShares: [ExpenseShareRecord] {
        let owner = expense.createdBy
        let proposers = Set(proposals.map(\.proposedBy))
        let currentAmounts = Dictionary(uniqueKeysWithValues: expense.shares.map { ($0.userId, $0.amountMinor) })
        var affectedIds: Set<UUID> = []
        for proposal in proposals {
            for share in proposal.shares where share.userId != owner && !proposers.contains(share.userId) {
                if currentAmounts[share.userId] != share.amountMinor {
                    affectedIds.insert(share.userId)
                }
            }
        }
        return sortedShares.filter { affectedIds.contains($0.userId) }
    }

    private var statusFooter: String {
        let shares = affectedShares
        guard !shares.isEmpty else { return String(localized: "Everyone else's share stays the same.") }
        let accepted = shares.filter { $0.status == .accepted }.count
        let declined = shares.filter { $0.status == .rejected }.count
        let waiting = shares.count - accepted - declined
        var parts: [String] = []
        if accepted > 0 { parts.append(String(localized: "\(accepted) accepted")) }
        if declined > 0 { parts.append(String(localized: "\(declined) declined")) }
        if waiting > 0 { parts.append(String(localized: "\(waiting) awaiting a response")) }
        let affected = parts.joined(separator: ", ")
        return String(localized: "This change affects \(affected).")
    }

    @ViewBuilder
    func responseLabel(for status: ExpenseShareStatus, compact: Bool = false) -> some View {
        switch status {
        case .accepted:
            responseLabel("Accepted", systemImage: "checkmark.circle.fill", color: .green, compact: compact)
        case .rejected:
            responseLabel("Declined", systemImage: "xmark.circle.fill", color: .red, compact: compact)
        case .pending:
            responseLabel("Awaiting", systemImage: "clock.fill", color: .orange, compact: compact)
        }
    }

    func responseLabel(_ title: LocalizedStringKey, systemImage: String, color: Color, compact: Bool = false) -> some View {
        HStack(spacing: compact ? IconAndTextLabelStyle.compactSpacing : IconAndTextLabelStyle.spacing) {
            Image(systemName: systemImage)
            Text(title)
        }
        .font(compact ? .caption.weight(.medium) : .subheadline.weight(.medium))
        .foregroundStyle(color)
    }
}
