import Foundation

extension ExpenseStore {
    func respondToShare(expenseId: UUID, userId: UUID, action: ExpenseShareResponseAction) async {
        await respondToShares(expenseIds: [expenseId], userId: userId, action: action)
    }

    /// Accepts or rejects multiple pending shares, refreshing once at the end.
    func respondToShares(expenseIds: [UUID], userId: UUID, action: ExpenseShareResponseAction) async {
        for id in expenseIds { await stagedChanges.settle(id) }
        var targets = expenseIds.compactMap { knownExpense(id: $0) }.filter { $0.isPendingAcceptance(for: userId) }
        guard !targets.isEmpty else { return }

        // Refreshing clears `lastError`, so the lookup warning is restored after it.
        var lookupWarning: String?
        // Trusting a creator also accepts everything else they are still waiting on you for,
        // including months other than the one on screen.
        if action == .acceptWithTrust {
            // Taken before the lookup, during which another month can replace what is loaded.
            let loaded = expenses + detachedExpenses
            do {
                targets += otherRequests(like: targets, in: loaded + (try await repository.fetchPendingAcceptance(for: userId)), userId: userId)
            } catch {
                // The chosen expenses are still answered; only the older ones can't be found.
                LoamErrorCapture.capture("expense.pending_lookup_failed")
                lookupWarning = String(localized: "Couldn't check for older requests from this person. They are still waiting for your answer.")
                targets += otherRequests(like: targets, in: loaded, userId: userId)
            }
        }

        var failure: Error?
        do {
            try await sendAnswers(action, to: targets, userId: userId)
        } catch {
            failure = error
        }
        await refreshUnlessSwitched(userId: userId)
        if let failure { lastError = UserFacingError.message(for: failure) }
        if let lookupWarning, lastError == nil { lastError = lookupWarning }
    }

    /// What else the same people wait on `userId` for, each once.
    private func otherRequests(like targets: [ExpenseRecord], in known: [ExpenseRecord], userId: UUID) -> [ExpenseRecord] {
        let creators = Set(targets.map(\.createdBy))
        var handled = Set(targets.map(\.id))
        return known.filter {
            creators.contains($0.createdBy) && $0.isPendingAcceptance(for: userId) && handled.insert($0.id).inserted
        }
    }

    /// Shows the answers at once, then sends them one by one.
    private func sendAnswers(_ action: ExpenseShareResponseAction, to targets: [ExpenseRecord], userId: UUID) async throws {
        for expense in targets {
            updateLoaded(expense.id) { loaded in
                guard let index = loaded.shares.firstIndex(where: { $0.userId == userId && $0.status == .pending }) else { return }
                loaded.shares[index].status = action == .reject ? .rejected : .accepted
                loaded.shares[index].respondedAt = Date()
            }
        }
        var trusted: Set<UUID> = []
        for expense in targets {
            // Trust is given once per creator.
            let answer = action == .acceptWithTrust && !trusted.insert(expense.createdBy).inserted ? .accept : action
            let isSent = try await submit(
                .respondToShare(expense, action: answer), userId: userId, failureEvent: "expense.share_response_failed"
            )
            guard isSent else { continue }
            await ExpenseActivity.record(answer == .reject ? .rejected : .accepted, expense: expense, userId: userId, recipients: [expense.createdBy])
        }
        if action != .reject { AppIconStore.shared.refreshSoon() }
    }

    func proposeEdit(_ proposal: ExpenseEditProposal, for expense: ExpenseRecord, userId: UUID) async throws {
        // A suggestion is checked against the version it was made on, so it needs a connection.
        guard isUsableOnline else { throw OfflineError.requiresConnection }
        let repository = repository
        try await LoamErrorCapture.withCapture("expense.edit_proposal_create_failed") {
            try await repository.createEditProposal(proposal)
        }
        await ExpenseActivity.record(.proposalCreated, expense: expense, userId: userId, recipients: [expense.createdBy])
        RecentSplitPartners.record(proposal.shares.map(\.userId).filter { $0 != userId }, for: userId)
        await refreshUnlessSwitched(userId: userId)
    }

    func respondToProposal(proposalId: UUID, userId: UUID, accept: Bool) async {
        guard isUsableOnline else {
            lastError = OfflineError.requiresConnection.localizedDescription
            return
        }
        let proposal = pendingProposals.first { $0.id == proposalId }
        if let proposal { await stagedChanges.settle(proposal.expenseId) }
        let expense = proposal.flatMap { self.expense(forProposal: $0) }
        let repository = repository
        do {
            try await LoamErrorCapture.withCapture("expense.edit_proposal_response_failed") {
                try await repository.respondToProposal(proposalId: proposalId, accept: accept)
            }
        } catch {
            lastError = UserFacingError.message(for: error)
            return
        }
        if let expense, let proposal {
            await ExpenseActivity.record(accept ? .proposalAccepted : .proposalRejected, expense: expense, userId: userId, recipients: [proposal.proposedBy])
        }
        // Answered, even if the reload below can't fetch the list again.
        // Accepting one edit withdraws the others waiting on the same expense.
        func isAnswered(_ other: ExpenseEditProposal) -> Bool {
            other.id == proposalId || (accept && other.expenseId == proposal?.expenseId)
        }
        if currentUserId == userId { removeProposals(where: isAnswered, userId: userId) }
        await refreshUnlessSwitched(userId: userId)
    }
}
