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
    /// Starts editing as soon as the field appears.
    var focusesOnAppear = false

    @FocusState private var isFocused: Bool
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
            .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: isLabelRaised)

            if isFocused, !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(HomeTheme.tertiary)
                        .frame(width: 44, height: FieldTileMetrics.minHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear text")
            }
        }
        .padding(.leading, FieldTileMetrics.horizontalPadding)
        .padding(.trailing, isFocused && !text.isEmpty ? 0 : FieldTileMetrics.horizontalPadding)
        .fieldTileSurface(isFocused: isFocused)
        .onTapGesture { isFocused = true }
        .onAppear { if focusesOnAppear { isFocused = true } }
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

/// A day on a field tile; tapping it opens a calendar.
struct DateFieldTile: View {
    let title: LocalizedStringKey
    @Binding var date: Date
    @State private var showsPicker = false

    private var dateText: String { DaySectionTitle.string(for: date, showsYearOutsideCurrent: true) }

    var body: some View {
        Button {
            LoamFeedback.tap()
            Keyboard.dismiss()
            showsPicker = true
        } label: {
            FieldTileLabel(title: title) { Text(dateText) }
                .padding(.horizontal, FieldTileMetrics.horizontalPadding)
                .fieldTileSurface(isFocused: showsPicker)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(dateText)
        .popover(isPresented: $showsPicker) {
            DatePicker(title, selection: $date, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
                .padding(.horizontal, 12)
                .frame(width: 320)
                .presentationCompactAdaptation(.popover)
                .onChange(of: date) { _, _ in showsPicker = false }
        }
    }
}

/// Two tiles side by side, stacked when the text is too large for half the width.
struct FieldTilePair<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: FieldTileMetrics.spacing))
            : AnyLayout(HStackLayout(alignment: .top, spacing: FieldTileMetrics.spacing))
        layout { content }
    }
}

/// Field tiles as one row of a `Form`, without the form's own card behind them.
struct FieldTileStack<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: FieldTileMetrics.spacing) { content }
            // The form clips a row to its card's corners, so keep the tiles clear of them.
            .padding(.vertical, 8)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

enum FieldTileMetrics {
    static let minHeight: CGFloat = 60
    /// From iOS 26 the system's own form cards are this round, and tiles sit right above them.
    static var radius: CGFloat {
        if #available(iOS 26.0, *) { 26 } else { 20 }
    }
    static let horizontalPadding: CGFloat = 18
    static let verticalPadding: CGFloat = 10
    static let spacing: CGFloat = 12
    /// Footnote size next to body size.
    static let labelScale: CGFloat = 13 / 17
}

enum Keyboard {
    @MainActor
    static func dismiss() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

extension View {
    /// The background of a form row in a card under the field tiles. Before iOS 26 the system rounds a card's
    /// corners less than a tile's, so the first and last row round their own. From iOS 26 the tiles use the card's radius instead.
    @ViewBuilder
    func cardRow(isFirst: Bool = true, isLast: Bool = true) -> some View {
        if #available(iOS 26.0, *) {
            listRowBackground(HomeTheme.surface)
        } else {
            listRowBackground(
                UnevenRoundedRectangle(
                    topLeadingRadius: isFirst ? FieldTileMetrics.radius : 0,
                    bottomLeadingRadius: isLast ? FieldTileMetrics.radius : 0,
                    bottomTrailingRadius: isLast ? FieldTileMetrics.radius : 0,
                    topTrailingRadius: isFirst ? FieldTileMetrics.radius : 0,
                    style: .continuous
                )
                .fill(HomeTheme.surface)
            )
        }
    }

    /// The rounded background of a field tile, with an accent ring while it is being edited.
    func fieldTileSurface(isFocused: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: FieldTileMetrics.radius, style: .continuous)
        return frame(maxWidth: .infinity, minHeight: FieldTileMetrics.minHeight, alignment: .leading)
            .background(HomeTheme.surface, in: shape)
            .overlay { shape.strokeBorder(HomeTheme.accent, lineWidth: isFocused ? 2 : 0) }
            .contentShape(shape)
    }
}
