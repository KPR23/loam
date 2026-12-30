import SwiftUI

/// Shared expense row for Home list + pending acceptance preview.
struct HomeExpenseRow: View {
    struct AcceptanceActions {
        let creatorName: String
        let onAccept: () -> Void
        let onAcceptWithTrust: () -> Void
        let onReject: () -> Void
        let onProposeEdit: () -> Void
    }

    let expense: ExpenseRecord
    let myUserId: UUID?
    var showsCreatorLabel: Bool = false
    var creatorName: String? = nil
    var acceptance: AcceptanceActions? = nil
    var onTap: (() -> Void)? = nil
    /// When true, the recurring glyph uses `HomeTheme.recurringHighlight` (seed occurrence of that series only).
    var highlightsRecurringIcon: Bool = false
    /// Changed offline and not on the server yet.
    var isWaitingToSync: Bool = false
    /// Added by the Apple Pay automation and not seen on Home yet: a small dot on the category tile.
    var isNewFromApplePay: Bool = false

    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject private var exchangeRates = ExchangeRateStore.shared
    @AppStorage(AppPreferences.defaultCurrencyKey) private var defaultCurrency = AppPreferences.fallbackCurrencyCode

    private var myShare: Money {
        guard let myUserId else { return expense.money }
        return expense.share(for: myUserId)
    }

    /// What a payment in another currency adds to the totals. A refunded one adds nothing. A split row
    /// already has two amounts, so its details show this one.
    private var convertedShare: Money? {
        guard !expense.isRefunded, !showsShareBreakdown else { return nil }
        return exchangeRates.rates.converted(myShare, to: defaultCurrency, on: expense.spentAt)
    }

    private var showsShareBreakdown: Bool {
        expense.isShared || acceptance != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let onTap {
                Button {
                    LoamFeedback.tap()
                    onTap()
                } label: {
                    rowContent
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(LoamPressStyle())
                .accessibilityHint("Shows expense details")
            } else {
                rowContent
            }

            if let acceptance {
                PendingExpenseActions(
                    creatorName: acceptance.creatorName,
                    onAccept: acceptance.onAccept,
                    onAcceptWithTrust: acceptance.onAcceptWithTrust,
                    onReject: acceptance.onReject,
                    onProposeEdit: acceptance.onProposeEdit
                )
            }
        }
        .accessibilityElement(children: .contain)
        // A pending expense can be from a month that isn't loaded, and neither are its rates.
        .task(id: DatePeriod(from: expense.spentAt)) {
            guard expense.currency.uppercased() != defaultCurrency.uppercased() else { return }
            await ExchangeRateStore.shared.ensureRates(for: DatePeriod(from: expense.spentAt))
        }
    }

    private var rowContent: some View {
        ListRowLayout {
            categoryIcon
        } content: {
            ExpenseTitleLabel(
                title: expense.displayTitle,
                showsAI: expense.displayTitleCorrectedByAI,
                aiAccessibilityLabel: expense.hasCustomTitle ? ExpenseTitleLabel.titleAILabel : ExpenseTitleLabel.merchantAILabel
            )
            // Lighter than the amount, which comes first.
            .font(.system(.body, design: .rounded))
            .foregroundStyle(HomeTheme.text)
            .multilineTextAlignment(.leading)
            // The details show the whole title. Someone deciding on a pending expense sees it right away.
            .lineLimit(acceptance == nil && !typeSize.isAccessibilitySize ? 1 : nil)

            if acceptance != nil { pendingDetails }
        } trailing: {
            VStack(alignment: .trailing, spacing: 2) {
                HStack(spacing: 8) {
                    if isWaitingToSync {
                        amountAccessoryIcon("icloud.and.arrow.up", color: .orange)
                    }
                    if acceptance == nil {
                        if expense.isRecurring {
                            amountAccessoryIcon(
                                "arrow.trianglehead.counterclockwise",
                                color: highlightsRecurringIcon
                                    ? HomeTheme.recurringHighlight
                                    : HomeTheme.secondary
                            )
                        }
                        if expense.isShared {
                            amountAccessoryIcon(
                                expense.sharedSplitSystemImage(for: myUserId),
                                color: HomeTheme.secondary
                            )
                        }
                    }

                    Text(MoneyFormatter.string(from: myShare))
                        .font(.system(.body, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                        .strikethrough(expense.isRefunded)
                        .foregroundStyle(expense.isRefunded ? HomeTheme.tertiary : HomeTheme.text)
                }

                if expense.isRefunded {
                    Text("Refunded")
                        .font(.system(.caption, design: .rounded))
                        .foregroundStyle(HomeTheme.tertiary)
                } else if showsShareBreakdown {
                    Text("of \(MoneyFormatter.string(from: expense.money))")
                        .font(.system(.caption, design: .rounded))
                        .foregroundStyle(HomeTheme.secondary)
                        .monospacedDigit()
                }
                if let convertedShare {
                    Text(verbatim: "≈ \(MoneyFormatter.string(from: convertedShare))")
                        .font(.system(.caption, design: .rounded))
                        .foregroundStyle(HomeTheme.secondary)
                        .monospacedDigit()
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(amountAccessibilityLabel)
        }
    }

    /// What helps decide on a pending expense. Once it's in the list, the details have it.
    @ViewBuilder
    private var pendingDetails: some View {
        if let merchant = expense.merchantSubtitle {
            Text(merchant)
                .font(.caption)
                .foregroundStyle(HomeTheme.secondary)
                .lineLimit(1)
        }

        if FeatureFlags.places,
           let placeName = expense.location?.name,
           placeName.caseInsensitiveCompare(expense.displayTitle) != .orderedSame,
           placeName.caseInsensitiveCompare(expense.merchantSubtitle ?? "") != .orderedSame {
            Text(placeName)
                .font(.caption)
                .foregroundStyle(HomeTheme.secondary)
                .lineLimit(1)
        }

        if let note = expense.note, !note.isEmpty {
            Text(note)
                .font(.caption)
                .foregroundStyle(HomeTheme.secondary)
                .lineLimit(2)
        }

        if showsCreatorLabel, let creatorName, !creatorName.isEmpty {
            Text("Added by \(creatorName)")
                .font(.caption)
                .foregroundStyle(HomeTheme.tertiary)
        }
    }

    private var categoryIcon: some View {
        ListMark(.icon(expense.spendCategory(for: myUserId).systemImage, color: expense.spendCategory(for: myUserId).color))
            .overlay(alignment: .topTrailing) {
                if isNewFromApplePay {
                    Circle()
                        .fill(HomeTheme.accent)
                        .frame(width: 10, height: 10)
                        .overlay(Circle().stroke(HomeTheme.surface, lineWidth: 2))
                        .offset(x: 1, y: -1)
                        .transition(.scale.combined(with: .opacity))
                        .accessibilityHidden(true)
                }
            }
    }

    /// Shared size/weight/spacing chrome for every glyph beside the amount.
    private func amountAccessoryIcon(_ systemName: String, color: Color) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 14, weight: .semibold))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(color)
            .accessibilityHidden(true)
    }

    private var amountAccessibilityLabel: String {
        var parts: [String] = []
        if showsShareBreakdown {
            let share = MoneyFormatter.string(from: myShare)
            if let myUserId, expense.paidBy == myUserId {
                parts.append(String(localized: "Your share \(share), you paid shared expense"))
            } else {
                parts.append(String(localized: "Your share \(share), shared expense"))
            }
        } else {
            parts.append(MoneyFormatter.string(from: myShare))
        }
        if let convertedShare {
            parts.append(String(localized: "about \(MoneyFormatter.string(from: convertedShare))"))
        }
        if expense.isRefunded {
            parts.append(String(localized: "refunded"))
        }
        if expense.isRecurring {
            parts.append(String(localized: "recurring"))
        }
        if isWaitingToSync {
            parts.append(String(localized: "waiting to sync"))
        }
        if isNewFromApplePay {
            parts.append(String(localized: "new from Apple Pay"))
        }
        return parts.joined(separator: ", ")
    }
}

/// Keeps the new title in place while the old one fades out and explains AI changes inline.
struct ExpenseTitleLabel: View {
    static var titleAILabel: LocalizedStringKey { "Title corrected by Loam AI" }
    static var merchantAILabel: LocalizedStringKey { "Merchant corrected by Loam AI" }

    let title: String
    let showsAI: Bool
    var aiAccessibilityLabel: LocalizedStringKey = Self.titleAILabel
    var alignment: HorizontalAlignment = .leading

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: alignment, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        layout {
            ZStack(alignment: Alignment(horizontal: alignment, vertical: .center)) {
                Text(title)
                    .multilineTextAlignment(textAlignment)
                    .id(title)
                    .transition(titleTransition)
            }
            .layoutPriority(1)

            if showsAI {
                aiBadge
                    .transition(reduceMotion ? .identity : .scale(scale: 0.88).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.36), value: title)
        .animation(reduceMotion ? nil : .smooth(duration: 0.36), value: showsAI)
        .accessibilityElement(children: .combine)
    }

    private var textAlignment: TextAlignment {
        switch alignment {
        case .trailing: .trailing
        case .center: .center
        default: .leading
        }
    }

    private var titleTransition: AnyTransition {
        guard !reduceMotion else { return .identity }
        return .asymmetric(
            insertion: .offset(y: 5).combined(with: .opacity),
            removal: .offset(y: -5).combined(with: .opacity)
        )
    }

    private var aiBadge: some View {
        Image(systemName: "sparkles")
            .font(.system(.footnote, design: .rounded).weight(.semibold))
            .foregroundStyle(HomeTheme.secondary)
            .accessibilityLabel(aiAccessibilityLabel)
    }
}
