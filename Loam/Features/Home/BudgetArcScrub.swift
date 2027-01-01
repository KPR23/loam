import SwiftUI
import UIKit

/// The dot under a finger resting on the arc, and the category it stands for.
struct BudgetArcFocus: Equatable {
    var tile: Int
    var category: SpendCategory
}

enum BudgetArcScrub {
    /// How far from a dot's centre a press may land and still pick it up.
    static let pickUpDistance: CGFloat = 34

    /// The lit dot nearest to `point`; nil when none is within `reach` or nothing is spent.
    static func focus(
        at point: CGPoint,
        tiles: [BudgetArcTile],
        slices: [CategorySpendSlice],
        reach: CGFloat = .infinity
    ) -> BudgetArcFocus? {
        var nearest: (focus: BudgetArcFocus, distance: CGFloat)?
        for (index, tile) in tiles.enumerated() {
            guard let category = BudgetArcFill.category(forTile: index, total: tiles.count, slices: slices) else { continue }
            let distance = hypot(tile.point.x - point.x, tile.point.y - point.y)
            if distance <= reach, distance < nearest?.distance ?? .infinity {
                nearest = (BudgetArcFocus(tile: index, category: category), distance)
            }
        }
        return nearest?.focus
    }
}

/// The focused category's dots, drawn over the dimmed arc: they swell and step outwards, most under the finger.
struct BudgetArcHighlight: View {
    var layout: BudgetArcLayout
    var slices: [CategorySpendSlice]
    var focus: BudgetArcFocus?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let tiles = layout.makeTiles(in: geometry.size)
            let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height * layout.centerYRatio)

            ForEach(Array(tiles.enumerated()), id: \.offset) { index, tile in
                if let category = BudgetArcFill.category(forTile: index, total: tiles.count, slices: slices) {
                    dot(tile, color: category.color, center: center, scale: scale(of: index, category: category, in: tiles))
                        .opacity(category == focus?.category ? 1 : 0)
                        // A new category blooms outwards from the finger; moving within it follows at once.
                        .animation(spring?.delay(delay(to: tile, in: tiles)), value: focus?.category)
                        .animation(spring, value: focus?.tile)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private var spring: Animation? {
        reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.66)
    }

    private func delay(to tile: BudgetArcTile, in tiles: [BudgetArcTile]) -> Double {
        guard let focus, tiles.indices.contains(focus.tile) else { return 0 }
        let finger = tiles[focus.tile].point
        return min(hypot(tile.point.x - finger.x, tile.point.y - finger.y) / 1100, 0.14)
    }

    /// A group that has the finger in it grows a little; the dot under the finger and its neighbours grow more.
    private func scale(of index: Int, category: SpendCategory, in tiles: [BudgetArcTile]) -> CGFloat {
        guard !reduceMotion, let focus, category == focus.category, tiles.indices.contains(focus.tile) else { return 1 }
        let finger = tiles[focus.tile].point
        let distance = hypot(tiles[index].point.x - finger.x, tiles[index].point.y - finger.y)
        let nearness = max(0, 1 - distance / 56)
        return 1.14 + 0.66 * nearness * nearness
    }

    private func dot(_ tile: BudgetArcTile, color: Color, center: CGPoint, scale: CGFloat) -> some View {
        // Out along the radius, further for the bigger dots, so the group leaves the arc without piling up.
        let push = (scale - 1) * 14
        let length = max(hypot(tile.point.x - center.x, tile.point.y - center.y), 1)
        return Circle()
            .fill(color)
            .frame(width: tile.size, height: tile.size)
            .scaleEffect(scale)
            .position(
                x: tile.point.x + (tile.point.x - center.x) / length * push,
                y: tile.point.y + (tile.point.y - center.y) / length * push
            )
    }
}

/// The focused category's icon and name, shown under its amount.
struct BudgetArcCategoryTag: View {
    var category: SpendCategory

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: category.systemImage)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(category.color.gradient, in: Circle())
            Text(category.displayName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(HomeTheme.text)
                .lineLimit(1)
        }
        .padding(.leading, 4)
        .padding(.trailing, 12)
        .padding(.vertical, 4)
        .background(category.color.opacity(0.14), in: Capsule())
    }
}

/// Reports a finger that rested on the arc and then moves along it. UIKit, because a SwiftUI long press
/// followed by a drag takes the list's scrolling with it. A swipe that starts here still scrolls.
struct BudgetArcTouchArea: UIViewRepresentable {
    /// Whether a press there should start, so a press away from the dots stays with the list.
    var canBegin: (CGPoint) -> Bool
    /// The finger's position; nil once it lifts.
    var onMove: (CGPoint?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(area: self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isAccessibilityElement = false
        let press = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pressed))
        press.minimumPressDuration = 0.22
        press.delegate = context.coordinator
        view.addGestureRecognizer(press)
        return view
    }

    func updateUIView(_: UIView, context: Context) {
        context.coordinator.area = self
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var area: BudgetArcTouchArea

        init(area: BudgetArcTouchArea) {
            self.area = area
        }

        @objc func pressed(_ press: UILongPressGestureRecognizer) {
            switch press.state {
            case .began, .changed: area.onMove(press.location(in: press.view))
            default: area.onMove(nil)
            }
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            area.canBegin(recognizer.location(in: recognizer.view))
        }
    }
}
