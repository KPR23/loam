import SwiftUI
import UIKit

/// The system's segmented control at the height of a button. SwiftUI's own always stays at its small default.
struct SplitModeControl: UIViewRepresentable {
    @Binding var mode: ItemSplitDraft.Mode
    @Environment(\.dynamicTypeSize) private var typeSize
    private let modes = Array(ItemSplitDraft.Mode.allCases)

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UISegmentedControl {
        let control = UISegmentedControl(items: modes.map { String(localized: $0.title) })
        control.accessibilityLabel = String(localized: "Split by")
        control.apportionsSegmentWidthsByContent = true
        control.addAction(UIAction { [weak control, coordinator = context.coordinator] _ in
            guard let control else { return }
            coordinator.onSelect(control.selectedSegmentIndex)
        }, for: .valueChanged)
        return control
    }

    func updateUIView(_ control: UISegmentedControl, context: Context) {
        context.coordinator.onSelect = { index in
            if modes.indices.contains(index) { mode = modes[index] }
        }
        // Past 18 points the four Polish titles no longer fit side by side on the narrowest iPhone.
        let size = min(UIFontMetrics(forTextStyle: .subheadline).scaledValue(for: 15, compatibleWith: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))), 18)
        if context.coordinator.fontSize != size {
            context.coordinator.fontSize = size
            control.setTitleTextAttributes([.font: UIFont.systemFont(ofSize: size, weight: .medium)], for: .normal)
            control.setTitleTextAttributes([.font: UIFont.systemFont(ofSize: size, weight: .semibold)], for: .selected)
        }
        let index = modes.firstIndex(of: mode) ?? 0
        if control.selectedSegmentIndex != index { control.selectedSegmentIndex = index }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UISegmentedControl, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? uiView.intrinsicContentSize.width, height: 48)
    }

    @MainActor
    final class Coordinator {
        var onSelect: (Int) -> Void = { _ in }
        var fontSize: CGFloat = 0
    }
}

extension ItemSplitDraft.Mode {
    var title: LocalizedStringResource {
        switch self {
        case .equal: "Equally"
        case .percentages: "Percent"
        case .amounts: "Amounts"
        case .items: "Items"
        }
    }
}
