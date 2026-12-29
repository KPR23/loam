import SwiftUI
import UIKit

extension View {
    /// Puts list rows on a card with Loam's corners. Works on a row or a whole `Section`: each row finds out
    /// by itself whether it is the first or last of its section.
    func listCardRow(_ background: some View = HomeTheme.surface) -> some View {
        listRowBackground(background.overlay { ListCardCorners() })
    }
}

/// From iOS 26 the system rounds a grouped list's cards more than Loam does and has no setting for it, so this
/// invisible view changes the corners the row is clipped to. If it ever stops finding them, the row keeps the
/// system's. Earlier versions always keep them.
private struct ListCardCorners: UIViewRepresentable {
    func makeUIView(context: Context) -> ListCardCornersView { ListCardCornersView() }

    func updateUIView(_ view: ListCardCornersView, context: Context) {}
}

private final class ListCardCornersView: UIView {
    private weak var cell: UICollectionViewCell?
    private weak var list: UICollectionView?
    private var sizeObservation: NSKeyValueObservation?

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        sizeObservation = nil
        cell = nil
        list = nil
        guard #available(iOS 26, *), window != nil else { return }
        var ancestor = superview
        while let view = ancestor {
            if let found = view as? UICollectionViewCell { cell = found }
            if let found = view as? UICollectionView {
                list = found
                break
            }
            ancestor = view.superview
        }
        // A row added or removed next to this one changes which corners it rounds.
        sizeObservation = list?.observe(\.contentSize) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.setNeedsLayout() }
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard #available(iOS 26, *), let cell, let list, let indexPath = list.indexPath(for: cell),
              indexPath.section < list.numberOfSections else { return }
        let top: UICornerRadius = .fixed(indexPath.item == 0 ? HomeTheme.listCardRadius : 0)
        let isLast = indexPath.item == list.numberOfItems(inSection: indexPath.section) - 1
        let bottom: UICornerRadius = .fixed(isLast ? HomeTheme.listCardRadius : 0)
        let corners = UICornerConfiguration.corners(topLeftRadius: top, topRightRadius: top, bottomLeftRadius: bottom, bottomRightRadius: bottom)
        var ancestor = superview
        while let view = ancestor {
            if view === cell || view.clipsToBounds, view.cornerConfiguration != corners { view.cornerConfiguration = corners }
            if view === cell { break }
            ancestor = view.superview
        }
    }
}
