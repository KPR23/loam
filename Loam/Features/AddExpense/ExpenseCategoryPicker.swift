import SwiftUI
import UIKit

/// Category control that keeps per-category colors (native Menu alone would tint with the app accent).
struct ExpenseCategoryPicker: View {
    enum Style {
        /// Form row with “Category” label — used on the expense's details.
        case formRow
        /// Tile that sits among the text fields when adding, editing or suggesting changes.
        case field
        /// Compact chip for the amount step bottom bar.
        case chip
    }

    @Binding var category: SpendCategory
    var style: Style = .formRow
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
        case .formRow:
            formRow
        case .field:
            field
        case .chip:
            chip
        }
    }

    private var formRow: some View {
        LabeledContent("Category") {
            menuLabel {
                HStack(spacing: 6) {
                    categoryIcon
                        .frame(width: 22, alignment: .center)

                    Text(category.displayName)
                        .font(.system(.body, design: .rounded))
                        .foregroundStyle(.primary)

                    chevron
                }
                .padding(.vertical, 2)
            }
        }
        .accessibilityLabel("Category")
        .accessibilityValue(category.displayName)
    }

    private var field: some View {
        menuLabel {
            HStack(spacing: 12) {
                CategoryIconTile(systemImage: category.systemImage, color: category.color, size: 36)
                FieldTileLabel(title: "Category") { Text(category.displayName) }
                chevron
            }
            .padding(.leading, 12)
            .padding(.trailing, FieldTileMetrics.horizontalPadding)
            .fieldTileSurface()
        }
        .accessibilityLabel("Category")
        .accessibilityValue(category.displayName)
    }

    private var chip: some View {
        menuLabel {
            HStack(spacing: 6) {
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
