import SwiftUI

extension ExpenseDetailSheet {
    @ViewBuilder
    var historySection: some View {
        Section {
            ForEach(Array(pendingHistory.previews.reversed())) { preview in
                ListRowLayout {
                    ListMark(.icon("clock", color: HomeTheme.secondary))
                } content: {
                    Text(preview.title)
                        .font(.system(.subheadline, design: .rounded))
                    Text("Not synced yet")
                        .font(.caption)
                        .foregroundStyle(HomeTheme.secondary)
                } trailing: {
                    EmptyView()
                }
                .accessibilityElement(children: .combine)
            }
            if !history.isEmpty {
                ForEach(ExpenseHistoryEntry.entries(events: history, expense: expense).reversed()) { entry in
                    switch entry {
                    case let .event(event): historyRow(event)
                    case let .automaticAccept(_, userId, date): automaticAcceptRow(userId: userId, date: date)
                    }
                }
            } else if historyState == .loading {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
            } else if historyState == .failed {
                Text("History isn't available right now.")
                    .foregroundStyle(HomeTheme.secondary)
            } else if pendingHistory.previews.isEmpty {
                Text("No history yet.")
                    .foregroundStyle(HomeTheme.secondary)
            }
        } header: {
            markSectionHeader("History")
        }
        .listRowCard()
    }

    private func automaticAcceptRow(userId: UUID, date: Date) -> some View {
        ListRowLayout {
            ListMark(.icon("checkmark.circle.fill", color: ActivityEventKind.autoAccepted.tint))
        } content: {
            Text(userId == myUserId
                ? String(localized: "Your share was accepted automatically")
                : String(localized: "\(shareLabel(for: userId)): accepted automatically"))
                .font(.system(.subheadline, design: .rounded))
            historyDate(date)
        } trailing: {
            EmptyView()
        }
        .accessibilityElement(children: .combine)
    }

    private func historyDate(_ date: Date) -> some View {
        Text(date.formattedInAppTimeZone(.init(date: .abbreviated, time: .shortened)))
            .font(.caption)
            .foregroundStyle(HomeTheme.secondary)
    }

    private func historyRow(_ event: ActivityEvent) -> some View {
        ListRowLayout {
            ListMark(.icon(event.symbolName, color: event.kind.tint))
        } content: {
            Text(event.sentence(viewerId: myUserId ?? event.actorId))
                .font(.system(.subheadline, design: .rounded))
            historyDate(event.occurredAt)
            if let summary = event.changeSummary {
                Button {
                    changesEvent = event
                } label: {
                    HStack(spacing: IconAndTextLabelStyle.compactSpacing) {
                        Text("Changed: \(summary)")
                            .multilineTextAlignment(.leading)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                    }
                }
                .font(.system(.footnote, design: .rounded))
                .buttonStyle(.borderless)
                .padding(.top, 2)
                .accessibilityHint("Shows what changed")
            }
            if let field = revertableField(for: event) {
                Button("Revert", systemImage: "arrow.uturn.backward") {
                    Task { await revert(field) }
                }
                .labelStyle(.compactIconAndText)
                .font(.system(.footnote, design: .rounded).weight(.semibold))
                .buttonStyle(.borderless)
                .disabled(isReverting)
                .padding(.top, 2)
            }
        } trailing: {
            EmptyView()
        }
        .accessibilityElement(children: .contain)
    }

    /// The AI change this entry records, while it is still what the expense shows. A manual edit
    /// clears it, and a newer AI change of the same field takes over the button.
    private func revertableField(for event: ActivityEvent) -> WalletCorrectionField? {
        // The server refuses to change a refunded expense.
        guard !expense.isRefunded, expense.createdBy == myUserId, history.last(where: { $0.kind == event.kind })?.id == event.id else { return nil }
        switch event.kind {
        case .walletMerchantCorrected: return expense.merchantCorrectedByAI == true ? .merchant : nil
        case .walletCategoryCorrected: return expense.categoryCorrectedByAI == true ? .category : nil
        default: return nil
        }
    }

    private func revert(_ field: WalletCorrectionField) async {
        guard let myUserId, !isReverting else { return }
        isReverting = true
        defer { isReverting = false }
        if await expenseStore.revertWalletCorrection(id: expense.id, userId: myUserId, field: field) {
            LoamFeedback.success()
        }
    }

    struct HistoryRequest: Equatable {
        let userId: UUID?
        let expense: ExpenseRecord
        let proposalIds: [UUID]
        let revision: Int
        let writes: ExpenseHistoryWrites
        let online: Bool
    }

    func loadHistory(_ request: HistoryRequest) async {
        guard let userId = request.userId, !Task.isCancelled else { return }
        pendingHistory.follow(request.writes)
        guard !request.writes.isSending else { return }
        guard request.online else {
            historyState = .failed
            return
        }
        if history.isEmpty { historyState = .loading }
        do {
            let events = try await activityStore.history(forExpense: request.expense.id, userId: userId)
            guard !Task.isCancelled else { return }
            pendingHistory = request.writes
            history = events
            historyState = .loaded
        } catch {
            // A newer load replaces a cancelled one.
            guard !Task.isCancelled else { return }
            historyState = .failed
        }
    }
}

private extension ExpenseHistoryWrites.Preview {
    var title: LocalizedStringKey {
        switch kind {
        case .shared: "Expense split"
        case .accepted: "Accepted"
        case .rejected: "Declined"
        case .refunded: "You marked this as a refund"
        case .refundUndone: "You undid the refund"
        case .edited: "You edited a shared expense"
        }
    }
}
