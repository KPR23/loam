import SwiftUI
import UIKit

/// Category control that keeps per-category colors (native Menu alone would tint with the app accent).
struct ExpenseCategoryPicker: View {
    enum Style {
        /// Capsule under the amount on the expense's details.
        case capsule
        /// Tile that sits among the text fields when adding, editing or suggesting changes.
        case field
        /// Compact chip for the amount step bottom bar.
        case chip
        /// Capsule as wide as its text, under a large amount.
        case pill
        /// Row of a list, with the name as its value.
        case row
        /// The mark and the name without a background, at the start of a card.
        case inline
    }

    @Binding var category: SpendCategory
    var style: Style = .field
    /// Defaults to the member's own: built-in categories they haven't removed, then theirs.
    var options: [SpendCategory]? = nil
    /// Someone else's custom category the member can add to their own (Pro); the last item of the menu.
    var addable: CustomCategory? = nil
    var onAdd: ((CustomCategory) -> Void)? = nil

    /// The current choice stays listed even when it is hidden or Pro has lapsed.
    private var menuOptions: [SpendCategory] {
        let base = options ?? CustomCategoryStore.shared.pickerOptions(isPro: CategoryCustomizer.shared.isActive)
        return base.contains(category) ? base : base + [category]
    }

    var body: some View {
        switch style {
        case .capsule:
            capsule
        case .field:
            field
        case .chip:
            chip
        case .pill:
            menuLabel {
                HStack(spacing: 8) {
                    categoryIcon
                    Text(category.displayName)
                        .font(.system(.body, design: .rounded).weight(.medium))
                        .foregroundStyle(HomeTheme.text)
                        .lineLimit(1)
                    chevron
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .background(HomeTheme.surface, in: Capsule())
                .contentShape(Capsule())
            }
            .accessibilityLabel("Category")
            .accessibilityValue(category.displayName)
        case .row:
            menuLabel {
                ListRow(Text("Category"), mark: ListMark(.icon(category.systemImage, color: category.color)), value: category.displayName) { chevron }
            }
            .accessibilityLabel("Category")
            .accessibilityValue(category.displayName)
        case .inline:
            menuLabel {
                HStack(spacing: 8) {
                    ListMark(.icon(category.systemImage, color: category.color))
                    Text(category.displayName)
                        .font(.system(.body, design: .rounded))
                        .foregroundStyle(HomeTheme.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    chevron
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Category")
            .accessibilityValue(category.displayName)
        }
    }

    private var capsule: some View {
        menuLabel {
            HStack(spacing: 8) {
                Text(category.displayName)
                    .font(.system(.subheadline, design: .rounded).weight(.medium))
                    .foregroundStyle(HomeTheme.text)
                chevron
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(minHeight: 36)
            .background(HomeTheme.surface, in: Capsule())
            // 44 pt to tap, though it looks smaller.
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Category")
        .accessibilityValue(category.displayName)
    }

    private var field: some View {
        menuLabel {
            HStack(spacing: 12) {
                ListMark(.icon(category.systemImage, color: category.color))
                FieldTileLabel(title: "Category") { Text(category.displayName) }
                chevron
            }
            .padding(.leading, HomeTheme.rowPadding)
            .padding(.trailing, FieldTileMetrics.horizontalPadding)
            .fieldTileSurface()
        }
        .accessibilityLabel("Category")
        .accessibilityValue(category.displayName)
    }

    private var chip: some View {
        menuLabel {
            HStack(spacing: 8) {
                categoryIcon

                Text(category.displayName)
                    .font(.system(.body, design: .rounded).weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 0)

                chevron
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(HomeTheme.surface, in: Capsule())
            .contentShape(Capsule())
        }
        .accessibilityLabel("Category")
        .accessibilityValue(category.displayName)
    }

    private var categoryIcon: some View {
        Image(systemName: category.systemImage)
            .font(.body)
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(category.color)
    }

    private var chevron: some View {
        Image(systemName: "chevron.up.chevron.down")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tertiary)
    }

    private func menuLabel<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        Menu {
            ForEach(menuOptions) { item in
                Button {
                    category = item
                } label: {
                    // UIMenu only keeps color when the image is `.alwaysOriginal`.
                    SwiftUI.Label {
                        Text(item.displayName)
                    } icon: {
                        Image(uiImage: item.menuIcon)
                    }
                }
            }
            if let addable, let onAdd {
                Divider()
                Button {
                    onAdd(addable)
                } label: {
                    SwiftUI.Label {
                        Text("Add “\(addable.name)”")
                    } icon: {
                        Image(uiImage: SpendCategory.custom(addable).menuIcon)
                    }
                }
            }
        } label: {
            label()
        }
        // Keep closed-state icon colors; Menu would otherwise recolor via accent/tint.
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: category)
    }
}

private extension SpendCategory {
    var menuIcon: UIImage {
        let config = UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)
        let base = UIImage(systemName: systemImage, withConfiguration: config)
            ?? UIImage(systemName: "circle.fill", withConfiguration: config)
            ?? UIImage()
        return base
            .withTintColor(UIColor(color), renderingMode: .alwaysOriginal)
    }
}
