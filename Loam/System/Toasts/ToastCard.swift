import SwiftUI

struct ToastCard: View {
    let toast: Toast
    let shownAt: Date
    let duration: TimeInterval
    let onAction: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var scaledIconSize: CGFloat = 36

    /// The gap around the icon: the same on its left, top and bottom.
    private let inset: CGFloat = 10

    private var isDark: Bool { colorScheme == .dark }

    private var iconSize: CGFloat { min(scaledIconSize, 56) }

    /// Concentric with the round icon: a capsule while the text fits beside it, and the same corners when it's taller.
    private var card: RoundedRectangle { RoundedRectangle(cornerRadius: iconSize / 2 + inset, style: .continuous) }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                // Large text: the message gets the full width and the action sits under it.
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 12) {
                        icon
                        message
                    }
                    actionButton
                }
            } else {
                HStack(spacing: 12) {
                    icon
                    message
                    actionButton
                }
            }
        }
        .padding(.leading, inset)
        // With an action, its button mirrors the icon: the same gap to the right edge as the icon's to the left.
        .padding(.trailing, toast.action == nil ? 20 : inset)
        .padding(.vertical, inset)
        .modifier(ToastSurface(shape: card, isDark: isDark))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(toast.message)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityActions {
            if let action = toast.action {
                Button(action.title, action: onAction)
            }
        }
    }

    private var icon: some View {
        Group {
            if toast.style == .progress {
                ProgressView()
                    .tint(toast.style.tint)
            } else {
                Image(systemName: toast.style.symbolName)
                    .font(.system(size: iconSize * 0.44, weight: .semibold))
                    .foregroundStyle(toast.style.tint)
            }
        }
            .frame(width: iconSize, height: iconSize)
            .background(toast.style.tint.opacity(isDark ? 0.22 : 0.14), in: Circle())
            .accessibilityHidden(true)
    }

    private var message: some View {
        Text(toast.message)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(HomeTheme.text)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 6 : 3)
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
                    Text(action.title)
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(HomeTheme.accent)
                .padding(.horizontal, 14)
                // As tall as the icon, so the two ends of the toast match.
                .frame(height: iconSize)
                .background(HomeTheme.accent.opacity(isDark ? 0.22 : 0.12), in: Capsule())
                // The tap area reaches past the button to 44 points.
                .contentShape(Rectangle().inset(by: -6))
            }
            .buttonStyle(LoamPressStyle())
        }
    }
}

/// White in light mode and a step lighter than cards in dark mode, with an outline and a shadow: a toast often lies
/// on cards of its own color, which would otherwise run into it.
private struct ToastSurface: ViewModifier {
    let shape: RoundedRectangle
    let isDark: Bool

    private var fill: Color { isDark ? Color(UIColor(hex: 0x3A3D46)) : .white }

    func body(content: Content) -> some View {
        content
            .background {
                shape.fill(fill)
                    .shadow(color: .black.opacity(isDark ? 0.3 : 0.08), radius: 3, y: 1)
                    .shadow(color: .black.opacity(isDark ? 0.5 : 0.2), radius: 20, y: 8)
            }
            .overlay(shape.strokeBorder(Color.primary.opacity(isDark ? 0.16 : 0.08), lineWidth: 1))
    }
}

/// A ring that empties while the change can still be undone.
private struct ToastCountdown: View {
    let shownAt: Date
    let duration: TimeInterval

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
            let elapsed = context.date.timeIntervalSince(shownAt)
            let remaining = max(0, 1 - elapsed / max(duration, 0.1))
            ZStack {
                Circle()
                    .stroke(HomeTheme.accent.opacity(0.25), lineWidth: 2)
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
        case .success: "checkmark"
        case .error: "exclamationmark"
        case .warning: "exclamationmark.triangle.fill"
        case .info: "info"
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
