import SwiftUI
import UIKit

/// A text field on its own rounded tile. The title rests in the middle while the field is empty and moves
/// above the value once there is something to show. Chain keyboard modifiers on it as on a `TextField`.
struct FloatingLabelField: View {
    /// What VoiceOver reads, and what the tile shows unless `label` says more.
    let title: LocalizedStringKey
    /// A longer version for the tile, such as "Amount (PLN)".
    var label: LocalizedStringKey?
    @Binding var text: String
    /// Shown in place of an empty value. The title stays above it, so it isn't mistaken for the title.
    var prompt: String?
    var axis: Axis = .horizontal
    var focusesOnAppear = false
    /// Raising it starts editing, to move on here from the field before.
    var focusRequests = 0
    /// In the demo, marks an empty field as part of Loam Pro.
    var showsProBadge = false

    @FocusState private var isFocused: Bool
    @State private var hasBeenFocused = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var labelHeight: CGFloat = 17

    private var isLabelRaised: Bool { isFocused || !text.isEmpty || prompt != nil }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ZStack(alignment: isLabelRaised ? .topLeading : .leading) {
                Text(label ?? title)
                    .font(.body)
                    .lineLimit(1)
                    .foregroundStyle(isFocused ? HomeTheme.accent : HomeTheme.secondary)
                    // Scaled rather than set in a smaller font, so the move between the two sizes is smooth.
                    .scaleEffect(isLabelRaised ? FieldTileMetrics.labelScale : 1, anchor: .topLeading)
                    .padding(.top, isLabelRaised ? FieldTileMetrics.verticalPadding : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                TextField(title, text: $text, prompt: Text(verbatim: prompt ?? ""), axis: axis)
                    .font(.system(.body, design: .rounded))
                    .focused($isFocused)
                    .accessibilityLabel(title)
                    .padding(.top, FieldTileMetrics.verticalPadding + labelHeight)
                    .padding(.bottom, FieldTileMetrics.verticalPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Full height by itself, so the text stays put when the clear button appears next to it.
            .fieldTileHeight()

            if showsProBadge, text.isEmpty {
                DemoProBadge()
                    .padding(.leading, 8)
                    .fieldTileHeight()
                    .fixedSize(horizontal: true, vertical: false)
                    .allowsHitTesting(false)
            }

            if isFocused, !text.isEmpty {
                Button { text = "" } label: {
                    ClearFieldIcon()
                        // As far from the edge as the text on the other side, and the whole corner takes the tap.
                        .padding(.leading, 12)
                        .padding(.trailing, FieldTileMetrics.horizontalPadding)
                        .frame(height: FieldTileMetrics.minHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear text")
                .transition(.opacity)
            }
        }
        .padding(.leading, FieldTileMetrics.horizontalPadding)
        .padding(.trailing, isFocused && !text.isEmpty ? 0 : FieldTileMetrics.horizontalPadding)
        .fieldTileSurface(isFocused: isFocused)
        .animation(reduceMotion ? nil : LoamMotion.field, value: isLabelRaised)
        .animation(reduceMotion ? nil : LoamMotion.field, value: isFocused)
        .animation(reduceMotion ? nil : LoamMotion.field, value: text.isEmpty)
        .onTapGesture { isFocused = true }
        .onChange(of: isFocused) { _, focused in
            guard focused else { return }
            // Opening a form that starts in this field isn't a tap.
            if focusesOnAppear, !hasBeenFocused { hasBeenFocused = true } else { LoamFeedback.selection() }
        }
        .task { if focusesOnAppear { await focusOnceShown() } }
        .onChange(of: focusRequests) { _, _ in isFocused = true }
    }

    /// A row of a `Form` appears before it can take the focus, and a request made that early is dropped.
    private func focusOnceShown() async {
        for _ in 0..<10 where !Task.isCancelled {
            isFocused = true
            try? await Task.sleep(for: .milliseconds(100))
            if isFocused { return }
        }
    }
}

/// The cross that empties a text or search field, a little larger than the field's text so it is easy to hit.
struct ClearFieldIcon: View {
    var body: some View {
        Image(systemName: "xmark.circle.fill")
            .font(.title3)
            .foregroundStyle(HomeTheme.tertiary)
    }
}

/// A title over a value, for tiles that open something instead of taking text.
struct FieldTileLabel<Value: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let value: Value

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.footnote)
                .foregroundStyle(HomeTheme.secondary)
            value
                .font(.system(.body, design: .rounded))
                .foregroundStyle(HomeTheme.text)
        }
        .lineLimit(1)
        .padding(.vertical, FieldTileMetrics.verticalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A field that shows its value but can't be edited. It is flatter and paler than the others and has a lock, so nobody
/// tries to type in it. A long press still copies the value.
struct ReadOnlyFieldTile: View {
    let title: LocalizedStringKey
    let value: String

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.footnote)
                Text(value)
                    .font(.system(.body, design: .rounded))
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            .lineLimit(1)
            .padding(.vertical, FieldTileMetrics.verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "lock.fill")
                .font(.footnote)
                .accessibilityHidden(true)
        }
        // Paler than an editable value, yet darker than the secondary gray, which is hard to read on this fill.
        .foregroundStyle(HomeTheme.text.opacity(0.62))
        .padding(.horizontal, FieldTileMetrics.horizontalPadding)
        .fieldTileHeight()
        .background(HomeTheme.surface.opacity(0.5), in: HomeTheme.cardShape)
        .accessibilityElement(children: .combine)
    }
}

struct DateFieldTile: View {
    let title: LocalizedStringKey
    @Binding var date: Date
    @State private var showsPicker = false

    private var dateText: String { DaySectionTitle.string(for: date, showsYearOutsideCurrent: true) }

    var body: some View {
        Button {
            LoamFeedback.selection()
            Keyboard.dismiss()
            showsPicker = true
        } label: {
            FieldTileLabel(title: title) {
                // Half a row on a narrow iPhone has no room for a long weekday.
                ViewThatFits(in: .horizontal) {
                    Text(dateText)
                    Text(DaySectionTitle.string(for: date, showsYearOutsideCurrent: true, weekday: .abbreviated))
                    Text(date.formatted(date: .numeric, time: .omitted))
                }
            }
                .padding(.horizontal, FieldTileMetrics.horizontalPadding)
                .fieldTileSurface(isFocused: showsPicker)
        }
        .buttonStyle(LoamPressStyle())
        .accessibilityLabel(title)
        .accessibilityValue(dateText)
        .datePickerPopover(title, isPresented: $showsPicker, date: $date)
    }
}

struct MenuFieldTile<Items: View>: View {
    let title: LocalizedStringKey
    let value: String
    /// In the demo, marks the field as part of Loam Pro.
    var showsProBadge = false
    @ViewBuilder let items: Items

    var body: some View {
        Menu {
            items
        } label: {
            HStack(spacing: 8) {
                FieldTileLabel(title: title) {
                    // Half a row on a narrow iPhone is tight for "Every 3 months" at larger text.
                    Text(value).minimumScaleFactor(0.75)
                }
                // The badge leaves the title less room, too little for "Powtarzaj" at larger text.
                .minimumScaleFactor(showsProBadge ? 0.75 : 1)
                if showsProBadge { DemoProBadge().fixedSize() }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, FieldTileMetrics.horizontalPadding)
            .fieldTileSurface()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .sensoryFeedback(.selection, trigger: value)
    }
}

/// Stands in for a field that needs Pro; tapping anywhere on it should open the paywall.
struct ProFieldTile: View {
    let title: LocalizedStringKey
    let onTap: () -> Void

    var body: some View {
        Button {
            LoamFeedback.selection()
            onTap()
        } label: {
            HStack {
                Text(title)
                    .foregroundStyle(HomeTheme.secondary)
                Spacer(minLength: 8)
                ProBadge()
            }
            .padding(.horizontal, FieldTileMetrics.horizontalPadding)
            .fieldTileSurface()
        }
        .buttonStyle(LoamPressStyle())
    }
}

/// Two tiles side by side, stacked when the text is too large for half the width.
struct FieldTilePair<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize >= .xxxLarge
            ? AnyLayout(VStackLayout(spacing: FieldTileMetrics.spacing))
            : AnyLayout(HStackLayout(alignment: .top, spacing: FieldTileMetrics.spacing))
        layout { content }
    }
}

/// Field tiles as one row of a `Form`, without the form's own card behind them.
struct FieldTileStack<Content: View>: View {
    /// Leave the larger gap where another function of the form ends or begins.
    var startsGroup = false
    var endsGroup = false
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: FieldTileMetrics.spacing) { content }
            // The form clips a row to its card's corners, so keep the tiles clear of them.
            .padding(.top, startsGroup ? FieldTileMetrics.groupSpacing - FieldTileMetrics.spacing : 8)
            .padding(.bottom, endsGroup ? FieldTileMetrics.groupSpacing - FieldTileMetrics.spacing : 8)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

enum Keyboard {
    @MainActor
    static func dismiss() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

/// Someone's avatar, with a small checkmark while they are picked.
struct SelectableAvatar: View {
    let userId: UUID
    let name: String
    let isSelected: Bool
    /// Fades someone who was left out, where the others are in.
    var isDimmed = false
    var size = ListMark.size

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        AvatarView(userId: userId, size: size, name: name)
            .opacity(isDimmed ? 0.4 : 1)
            .markBadge("checkmark", color: HomeTheme.accentFill, isShown: isSelected)
            .animation(reduceMotion ? nil : LoamMotion.smooth, value: isSelected)
            .animation(reduceMotion ? nil : LoamMotion.smooth, value: isDimmed)
            .accessibilityHidden(true)
    }
}

/// One height for tiles and form rows at every text size, whether they show one line or a title over a value.
private struct FieldTileHeight: ViewModifier {
    @ScaledMetric(relativeTo: .body) private var textHeight: CGFloat = FieldTileMetrics.minHeight - 2 * FieldTileMetrics.verticalPadding

    func body(content: Content) -> some View {
        content.frame(maxWidth: .infinity, minHeight: textHeight + 2 * FieldTileMetrics.verticalPadding, alignment: .leading)
    }
}

extension View {
    func fieldTileHeight() -> some View { modifier(FieldTileHeight()) }

    /// A calendar that closes once a day is picked.
    func datePickerPopover(_ title: LocalizedStringKey, isPresented: Binding<Bool>, date: Binding<Date>, in range: ClosedRange<Date> = .distantPast ... .distantFuture) -> some View {
        popover(isPresented: isPresented) {
            DatePicker(title, selection: date, in: range, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
                .padding(.horizontal, 12)
                .frame(width: 320)
                .presentationCompactAdaptation(.popover)
                .onChange(of: date.wrappedValue) { _, _ in isPresented.wrappedValue = false }
        }
    }

    /// A row of a form's card: as tall as a field tile, with its divider ending where the row's content does.
    /// Pass `fillsHeight` when the content already takes the whole height, as a button should, and `hasMark` when
    /// it starts with a `ListMark` or an avatar of that size, to line it up with the app's other lists.
    func formCardRow(fillsHeight: Bool = false, hasMark: Bool = false) -> some View {
        padding(.vertical, fillsHeight ? 0 : FieldTileMetrics.verticalPadding)
            .fieldTileHeight()
            .listRowInsets(EdgeInsets(top: 0, leading: hasMark ? HomeTheme.rowPadding : FieldTileMetrics.horizontalPadding, bottom: 0, trailing: FieldTileMetrics.horizontalPadding))
            .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
            .listCardRow()
    }

    /// Starts a row's divider at its text, after a leading avatar or icon of `width`.
    /// Without it the list may start at an avatar's initials, or at the edge when the text is a `TextField`.
    func dividerStartsAfterLeading(width: CGFloat = ListMark.size, spacing: CGFloat = ListMark.spacing) -> some View {
        alignmentGuide(.listRowSeparatorLeading) { $0[.leading] + width + spacing }
    }

    /// A line about a field, close under it and in line with its text, so the two read as one.
    func fieldNote(_ note: LocalizedStringKey) -> some View { fieldNote(Text(note)) }

    func fieldNote(_ note: Text) -> some View {
        VStack(alignment: .leading, spacing: FieldTileMetrics.noteSpacing) {
            self
            note
                .font(.footnote)
                .foregroundStyle(HomeTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, FieldTileMetrics.horizontalPadding)
        }
        // Further from the next field than from its own.
        .padding(.bottom, FieldTileMetrics.noteSpacing)
    }

    /// The rounded background of a field tile, with an accent ring while it is being edited.
    func fieldTileSurface(isFocused: Bool = false) -> some View {
        modifier(FieldTileSurface(isFocused: isFocused))
    }
}

private struct FieldTileSurface: ViewModifier {
    let isFocused: Bool
    func body(content: Content) -> some View {
        let surface = HomeTheme.cardShape
        content
            .fieldTileHeight()
            .background(HomeTheme.surface, in: surface)
            .overlay { surface.strokeBorder(HomeTheme.accent, lineWidth: isFocused ? 2 : 0) }
            .contentShape(surface)
    }
}

/// The field tile an amount is typed in.
struct AmountFieldTile: View {
    /// What the tile shows when it also names the currency, such as "Amount (PLN)".
    var label: LocalizedStringKey?
    @Binding var text: String
    /// Raising it starts editing, to move on here from the field before.
    var focusRequests = 0

    var body: some View {
        AmountInput(text: $text) { typed in
            FloatingLabelField(title: "Amount", label: label, text: typed, focusRequests: focusRequests)
                .keyboardType(.decimalPad)
                .monospacedDigit()
                .selectsAllOnFocus()
        }
    }
}
