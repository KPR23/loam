import SwiftUI

struct ToastCard: View {
    let toast: Toast
    let isActivated: Bool
    let shownAt: Date
    let duration: TimeInterval
    let availableHeight: CGFloat
    let onAction: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var scaledIconSize: CGFloat = 21
    @ScaledMetric(relativeTo: .subheadline) private var lineHeight: CGFloat = 19

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 10) {
                        icon
                        message
                    }
                    actionButton
                }
            } else {
                HStack(spacing: 10) {
                    icon
                    message
                    actionButton
                }
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, toast.action == nil ? 16 : 10)
        .padding(.vertical, toast.action == nil ? 8 : 2)
        .frame(minHeight: ToastPlacement.usualToastHeight)
        .foregroundStyle(HomeTheme.text)
        .modifier(ToastActionFeedback(isActivated: isActivated, symbol: toast.action?.feedbackSymbol, tint: HomeTheme.accent))
        .background { surface }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(toast.message)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityActions {
            if let action = toast.action {
                Button(action.title, action: onAction)
            }
        }
        .accessibilityHidden(isActivated)
    }

    private var icon: some View {
        Group {
            if toast.style == .progress {
                ProgressView().tint(toast.style.tint)
            } else {
                Image(systemName: toast.style.symbolName)
                    .font(.system(size: min(scaledIconSize, 32), weight: .medium))
                    .foregroundStyle(toast.style.tint)
            }
        }
        .frame(minWidth: 22)
        .accessibilityHidden(true)
    }

    /// Leave space for the action when the keyboard and accessibility text share a short screen.
    private var messageLines: Int {
        guard dynamicTypeSize.isAccessibilitySize else { return 3 }
        let otherContent = toast.action == nil ? 16 : max(44, lineHeight + 14) + 10
        return min(6, max(1, Int((availableHeight - otherContent) / lineHeight)))
    }

    private var message: some View {
        Text(toast.message)
            .font(.subheadline.weight(.medium))
            .lineLimit(messageLines)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var actionButton: some View {
        if let action = toast.action {
            Button(action: onAction) {
                HStack(spacing: 8) {
                    if toast.onExpire != nil {
                        ToastCountdown(shownAt: shownAt, duration: duration)
                    }
                    Text(action.title).font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(HomeTheme.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 7)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(LoamPressStyle())
            .layoutPriority(1)
        }
    }

    @ViewBuilder
    private var surface: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        // Its own glass all along: borrowing the accessory's swapped the background on every scroll.
        if #available(iOS 26, *) {
            Color.clear.glassEffect(.regular, in: shape)
        } else {
            shape.fill(.regularMaterial)
                .shadow(color: .black.opacity(0.07), radius: 4, y: 1)
        }
    }
}

/// The message recedes and the action's symbol springs into the same glass. The original
/// contents still determine the size, so neither the surface nor the tab bar has to move.
private struct ToastActionFeedback: ViewModifier {
    let isActivated: Bool
    let symbol: String?
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(isActivated ? 0 : 1)
            .scaleEffect(isActivated && !reduceMotion ? 0.88 : 1)
            .blur(radius: isActivated && !reduceMotion ? 3 : 0)
            .animation(.easeOut(duration: 0.14), value: isActivated)
            .overlay {
                if let symbol {
                    Circle()
                        .strokeBorder(tint.opacity(0.35), lineWidth: 2)
                        .frame(width: 34, height: 34)
                        .scaleEffect(isActivated ? 1.38 : 0.55)
                        .opacity(isActivated ? 0 : 1)
                        .animation(.easeOut(duration: 0.38), value: isActivated)
                        .opacity(isActivated && !reduceMotion ? 1 : 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    Image(systemName: symbol)
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(tint)
                        .scaleEffect(isActivated || reduceMotion ? 1 : 0.45)
                        .rotationEffect(.degrees(isActivated || reduceMotion ? 0 : 32))
                        .opacity(isActivated ? 1 : 0)
                        .animation(reduceMotion ? .easeInOut(duration: 0.16) : .spring(duration: 0.32, bounce: 0.28), value: isActivated)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

/// A ring that empties while the change can still be undone.
private struct ToastCountdown: View {
    let shownAt: Date
    let duration: TimeInterval
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 1 : 1.0 / 30)) { context in
            let elapsed = context.date.timeIntervalSince(shownAt)
            let remaining = max(0, 1 - elapsed / max(duration, 0.1))
            ZStack {
                Circle()
                    .stroke(lineWidth: 2)
                    .opacity(0.25)
                Circle()
                    .trim(from: 0, to: remaining)
                    .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 16, height: 16)
        }
        .accessibilityHidden(true)
    }
}

extension Toast.Style {
    var symbolName: String {
        switch self {
        case .success: "checkmark.circle.fill"
        case .error: "exclamationmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .info: "info.circle.fill"
        case .progress: "arrow.triangle.2.circlepath"
        }
    }

    var tint: Color {
        switch self {
        case .success: .green
        case .error: .red
        case .warning: .orange
        case .info, .progress: HomeTheme.accent
        }
    }
}
