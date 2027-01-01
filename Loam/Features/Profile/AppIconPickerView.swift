import SwiftUI

/// Picks the icon on the Home Screen. Three are free; the rest unlock with the number of expenses,
/// or all at once with Loam Pro.
struct AppIconPickerView: View {
    @EnvironmentObject private var authSession: AuthSession
    @EnvironmentObject private var subscriptions: SubscriptionStore
    @State private var showsPaywall = false
    @ScaledMetric(relativeTo: .subheadline) private var columnWidth = 96.0
    private let store = AppIconStore.shared

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 20) {
                    AppIconHeader(expenseCount: store.expenseCount, next: store.next, current: store.current)
                    if !subscriptions.isPro && store.next != nil {
                        Button("Unlock all with Pro") { showsPaywall = true }
                            .buttonStyle(LoamCapsuleButtonStyle(fillsWidth: false))
                            .proPaywall(isPresented: $showsPaywall, source: "app_icons")
                    }
                }
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: columnWidth), spacing: 12, alignment: .top)],
                    spacing: 24
                ) {
                    ForEach(AppIcon.allCases) { icon in
                        AppIconTile(
                            icon: icon,
                            isSelected: icon == store.current,
                            isUnlocked: store.isUnlocked(icon)
                        ) {
                            LoamFeedback.selection()
                            Task { await store.select(icon) }
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .readableContentWidth()
        .background(HomeTheme.background.ignoresSafeArea())
        .navigationTitle("App icon")
        .navigationBarTitleDisplayMode(.inline)
        .task { await store.refresh(userId: authSession.usesDemoMode ? nil : authSession.userId) }
    }
}

/// An arc like the one on Expenses, filling up toward the next icon, which sits where the month total does there.
private struct AppIconHeader: View {
    let expenseCount: Int
    let next: AppIcon?
    let current: AppIcon

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 0 until the screen appears, so the arc fills like it does on Expenses.
    @State private var reveal = 0.0

    private var progress: Double {
        next.map { Double(expenseCount) / Double($0.requiredExpenses) } ?? 1
    }

    var body: some View {
        VStack(spacing: 24) {
            GeometryReader { geometry in
                let anchor = AppIconArc.layout.labelAnchor(in: geometry.size)
                ZStack {
                    AppIconArc(reveal: reveal)
                        .animation(reduceMotion ? nil : .smooth(duration: 0.62), value: reveal)
                    Image((next ?? current).previewName)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 92, height: 92)
                        .position(x: anchor.x, y: anchor.y)
                }
            }
            .frame(width: 240, height: 160)
            .accessibilityHidden(true)
            VStack(spacing: 4) {
                if let next {
                    Text(next.title)
                        .font(.title3.weight(.medium))
                    Text("\(next.requiredExpenses - expenseCount) more expenses to unlock the next icon")
                        .font(.subheadline)
                        .foregroundStyle(HomeTheme.secondary)
                } else {
                    Text("You’ve unlocked every icon")
                        .font(.title3.weight(.medium))
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
        }
        .frame(maxWidth: .infinity)
        .task(id: progress) { reveal = progress }
    }
}

/// The two outer rows of the Expenses arc, drawn small around the icon, in the colors of the icons.
private struct AppIconArc: View, Animatable {
    var reveal: Double

    var animatableData: Double {
        get { reveal }
        set { reveal = newValue }
    }

    /// Row 0 only keeps the outer rows on the Expenses arc's curve; it isn't drawn.
    static let layout = BudgetArcLayout(
        rowCount: 3, columnCount: 14, squareSize: 7, outerSquareSize: 15, rowGap: 6,
        staggersOddRows: true, outerRowExtraGap: 2, horizontalInset: 0, topInset: 0, centerYRatio: 0.74
    )

    /// In the order the icons unlock. Shades that would fade into the background are deeper in light mode
    /// or lighter in dark mode.
    private static let colors: [Color] = [
        color(light: 0xFF673D, dark: 0xFF673D),
        color(light: 0xB5D943, dark: 0xDAF582),
        color(light: 0xEE9CC8, dark: 0xF7B8DC),
        color(light: 0x1C5C54, dark: 0x3F9C8D),
        color(light: 0x2A55C9, dark: 0x5986E8),
    ]

    private static func color(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { UIColor(hex: $0.userInterfaceStyle == .dark ? dark : light) })
    }

    var body: some View {
        Canvas { context, size in
            let tiles = Self.layout.makeTiles(in: size).filter { $0.row > 0 }
            for (index, tile) in tiles.enumerated() {
                let lit = BudgetArcFill.coverage(index: index, total: tiles.count, progress: reveal) > 0.5
                let color = Self.colors[index * Self.colors.count / tiles.count]
                let half = tile.size / 2
                context.fill(
                    Path(ellipseIn: CGRect(x: tile.point.x - half, y: tile.point.y - half, width: tile.size, height: tile.size)),
                    with: .color(lit ? color : HomeTheme.tileEmpty)
                )
            }
        }
    }
}

private struct AppIconTile: View {
    let icon: AppIcon
    let isSelected: Bool
    let isUnlocked: Bool
    let select: () -> Void
    /// Redraws the selection when the accent changes in Settings.
    @AppStorage("loam.accentColor") private var accentColor: AppAccentColor = .blue

    var body: some View {
        Button(action: select) {
            VStack(spacing: 8) {
                Image(icon.previewName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 80, height: 80)
                    .opacity(isUnlocked ? 1 : 0.35)
                    .padding(5)
                    .overlay {
                        if isSelected {
                            // Keeps the 2 pt gap around the icon even in the corners.
                            RoundedRectangle(cornerRadius: 26, style: .continuous)
                                .strokeBorder(HomeTheme.accent, lineWidth: 3)
                        }
                    }
                VStack(spacing: 2) {
                    Text(icon.title)
                        .font(.subheadline.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(isUnlocked ? HomeTheme.text : HomeTheme.secondary)
                    if !isUnlocked {
                        HStack(spacing: 5) {
                            Image(systemName: "lock.fill")
                            Text(icon.requiredExpenses, format: .number)
                        }
                        .font(.caption)
                        .foregroundStyle(HomeTheme.secondary)
                    }
                }
                .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!isUnlocked)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(icon.title)
        .accessibilityValue(isUnlocked ? Text(verbatim: "") : Text("Locked until you have \(icon.requiredExpenses) expenses"))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
