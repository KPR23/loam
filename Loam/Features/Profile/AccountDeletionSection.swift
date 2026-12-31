import SwiftUI

/// Shown while an account deletion request is being processed.
struct AccountDeletionSection: View {
    @EnvironmentObject private var authSession: AuthSession

    var body: some View {
        Section("Account deletion") {
            Label(deletionStatusTitle, systemImage: deletionStatusSymbol)
                .labelStyle(.iconAndText)
            Text(deletionStatusDetail)
                .font(.footnote)
                .foregroundStyle(.secondary)
            if authSession.deletionStatus == .complete {
                Button("Dismiss confirmation") { authSession.dismissDeletionConfirmation() }
            } else {
                Button {
                    Task { await authSession.refreshDeletionStatus() }
                } label: {
                    HStack(spacing: 8) {
                        Text(authSession.isCheckingDeletionStatus ? "Checking…" : "Check deletion status")
                        if authSession.isCheckingDeletionStatus { ProgressView() }
                    }
                }
                .disabled(authSession.isCheckingDeletionStatus)
                if let checkedAt = authSession.deletionCheckedAt {
                    Text("Last checked \(checkedAt.formatted(date: .omitted, time: .standard))")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .listCardRow()
        .task { await authSession.watchDeletionStatus() }
    }

    private var deletionStatusTitle: LocalizedStringKey {
        switch authSession.deletionStatus {
        case .submissionUncertain: "Request status needs checking"
        case .processing: "Deletion in progress"
        case .needsAttention: "Deletion needs attention"
        case .complete: "Deletion complete"
        case .unavailable: "Status temporarily unavailable"
        case .none: "Deletion status"
        }
    }

    private var deletionStatusSymbol: String {
        switch authSession.deletionStatus {
        case .complete: "checkmark.circle.fill"
        case .needsAttention: "exclamationmark.triangle.fill"
        case .unavailable, .submissionUncertain: "arrow.clockwise.circle"
        default: "hourglass"
        }
    }

    private var deletionStatusDetail: LocalizedStringKey {
        switch authSession.deletionStatus {
        case .submissionUncertain: "We couldn’t confirm the request response. Check its status before trying again."
        case .processing: "Your account is closed. Deletion usually finishes within a few minutes."
        case .needsAttention: "Your account is closed, but processing is taking longer than expected. Contact support if this continues."
        case .complete: "Your account and private data have been deleted. Usage analytics are erased by our analytics provider, which can take a few days."
        case .unavailable: "The status service is unavailable. Your secure receipt is saved; try again shortly."
        case .none: ""
        }
    }
}
