import SwiftUI
import UIKit.UIGestureRecognizerSubclass

/// The math behind the taps felt while dragging Home's scroll indicator, apart from UIKit so it can be tested.
enum DayScrub {
    enum Drag: Equatable {
        case undecided
        case indicator
        case content
    }

    /// UIKit doesn't say when the indicator is being dragged. The indicator moves the list the same way as
    /// the finger, while dragging the content moves the offset the opposite way.
    static func drag(fingerDelta: CGFloat, offsetDelta: CGFloat) -> Drag {
        guard abs(fingerDelta) >= 4, abs(offsetDelta) >= 4 else { return .undecided }
        return (fingerDelta > 0) == (offsetDelta > 0) ? .indicator : .content
    }

    /// The content position level with the scroll position: the top at the start, the bottom at the end. The
    /// top edge of the screen wouldn't do, because the last days of a month never scroll up to it.
    static func contentY(offset: CGFloat, minOffset: CGFloat, maxOffset: CGFloat, contentHeight: CGFloat) -> CGFloat? {
        guard maxOffset > minOffset, contentHeight > 1 else { return nil }
        let progress = min(max((offset - minOffset) / (maxOffset - minOffset), 0), 1)
        return min(progress * contentHeight, contentHeight - 1)
    }

    /// Which day a list section shows: -1 above the first day, `dayCount` below the last. Counted from the
    /// end, since the cards above the days come and go.
    static func dayPosition(section: Int, sectionCount: Int, dayCount: Int, sectionsAfterDays: Int) -> Int {
        let index = section - (sectionCount - sectionsAfterDays - dayCount)
        return min(max(index, -1), dayCount)
    }

    /// A light tap for a cheap day up to a full one for the priciest. The square root keeps ordinary
    /// days apart when one of them holds the rent.
    static func intensities(dayTotals: [Int]) -> [CGFloat] {
        let highest = max(dayTotals.max() ?? 0, 1)
        return dayTotals.map { 0.35 + 0.65 * (CGFloat(max($0, 0)) / CGFloat(highest)).squareRoot() }
    }

    /// The tap for moving between two day positions; nil when no day was passed. A fast drag can pass several in one frame; the strongest wins.
    static func intensity(from old: Int, to new: Int, in intensities: [CGFloat]) -> CGFloat? {
        guard old != new else { return nil }
        let passed = new > old ? (old + 1)...new : new...(old - 1)
        return passed.filter(intensities.indices.contains).map { intensities[$0] }.max()
    }
}

/// Taps once for each day passed while the finger drags Home's scroll indicator, harder on pricier days.
@MainActor
final class DayScrubHaptics {
    struct Days {
        /// What the member spent each day in minor units, in list order.
        let totals: [Int]
        let sectionsAfterDays: Int
    }

    /// Read once per drag, so the totals aren't worked out on every frame. Home sets it while it's on
    /// screen and clears it after, because the closure holds on to Home.
    var days: (() -> Days)?

    /// Closer taps than this blur into a buzz.
    private static let shortestGap: TimeInterval = 0.03

    private weak var collectionView: UICollectionView?
    private var offsetObservation: NSKeyValueObservation?
    private let touch = TouchObserver(target: nil, action: nil)
    private let generator = UIImpactFeedbackGenerator(style: .rigid)

    private var drag = DayScrub.Drag.undecided
    private var startOffset: CGFloat = 0
    private var startSection = 0
    private var intensities: [CGFloat] = []
    private var sectionsAfterDays = 0
    private var currentDay = -1
    private var lastTap: TimeInterval = 0
    /// The strongest tap still waiting for `shortestGap` to pass.
    private var pendingIntensity: CGFloat?

    func attach(to view: UICollectionView) {
        guard view !== collectionView else { return }
        touch.view?.removeGestureRecognizer(touch)
        collectionView = view
        touch.cancelsTouchesInView = false
        touch.delaysTouchesEnded = false
        touch.onBegan = { [weak self] in self?.touchBegan() }
        view.addGestureRecognizer(touch)
        offsetObservation = view.observe(\.contentOffset) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.scrolled() }
        }
    }

    private func touchBegan() {
        guard let collectionView else { return }
        drag = .undecided
        startOffset = collectionView.contentOffset.y
        startSection = section(in: collectionView)
    }

    private func scrolled() {
        guard let collectionView, let fingerDelta = touch.translation else { return }
        if drag == .undecided {
            drag = DayScrub.drag(fingerDelta: fingerDelta, offsetDelta: collectionView.contentOffset.y - startOffset)
            if drag == .indicator { beginScrub(in: collectionView) }
        }
        guard drag == .indicator else { return }
        let day = dayPosition(of: section(in: collectionView), in: collectionView)
        let intensity = DayScrub.intensity(from: currentDay, to: day, in: intensities)
        currentDay = day
        if let intensity { tap(intensity) }
    }

    private func beginScrub(in collectionView: UICollectionView) {
        let days = days?()
        intensities = DayScrub.intensities(dayTotals: days?.totals ?? [])
        sectionsAfterDays = days?.sectionsAfterDays ?? 0
        // From where the finger landed, so a day passed before the drag was recognized still taps.
        currentDay = dayPosition(of: startSection, in: collectionView)
        generator.prepare()
    }

    /// Taps now, or as soon as the gap since the last tap has passed.
    private func tap(_ intensity: CGFloat) {
        if let pending = pendingIntensity {
            pendingIntensity = max(pending, intensity)
            return
        }
        let wait = lastTap + Self.shortestGap - CACurrentMediaTime()
        guard wait > 0 else { return play(intensity) }
        pendingIntensity = intensity
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, let pending = pendingIntensity else { return }
            pendingIntensity = nil
            play(pending)
        }
    }

    private func play(_ intensity: CGFloat) {
        lastTap = CACurrentMediaTime()
        generator.impactOccurred(intensity: intensity)
        generator.prepare()
    }

    private func dayPosition(of section: Int, in collectionView: UICollectionView) -> Int {
        DayScrub.dayPosition(
            section: section,
            sectionCount: collectionView.numberOfSections,
            dayCount: intensities.count,
            sectionsAfterDays: sectionsAfterDays
        )
    }

    /// The list section level with the scroll position.
    private func section(in collectionView: UICollectionView) -> Int {
        let insets = collectionView.adjustedContentInset
        let contentHeight = collectionView.contentSize.height
        guard let y = DayScrub.contentY(
            offset: collectionView.contentOffset.y,
            minOffset: -insets.top,
            maxOffset: contentHeight + insets.bottom - collectionView.bounds.height,
            contentHeight: contentHeight
        ) else { return 0 }
        // Headers and the space between sections hold no row, so look up to the section above them.
        for gap in stride(from: CGFloat(0), through: 160, by: 16) {
            let point = CGPoint(x: collectionView.bounds.midX, y: y - gap)
            if let indexPath = collectionView.indexPathForItem(at: point) { return indexPath.section }
        }
        return 0
    }
}

/// Follows a finger without ever recognizing, so scrolling, row taps and swipes work as before.
private final class TouchObserver: UIGestureRecognizer {
    var onBegan: () -> Void = {}
    /// How far the finger has moved down since it landed; nil while no finger is down.
    private(set) var translation: CGFloat?
    private var startY: CGFloat = 0
    private weak var finger: UITouch?

    // In the window, because positions in the list move along with its content.
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard finger == nil, let touch = touches.first else { return }
        finger = touch
        startY = touch.location(in: nil).y
        translation = 0
        onBegan()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let finger, touches.contains(finger) else { return }
        translation = finger.location(in: nil).y - startY
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { end(touches) }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { end(touches) }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func reset() {
        super.reset()
        finger = nil
        translation = nil
    }

    private func end(_ touches: Set<UITouch>) {
        guard let finger, touches.contains(finger) else { return }
        self.finger = nil
        translation = nil
        state = .failed
    }
}

/// Sits in a list row to find the collection view behind the list.
struct DayScrubHapticsInstaller: UIViewRepresentable {
    let haptics: DayScrubHaptics

    func makeUIView(context: Context) -> FinderView { FinderView(haptics: haptics) }

    func updateUIView(_ uiView: FinderView, context: Context) {}

    final class FinderView: UIView {
        private let haptics: DayScrubHaptics

        init(haptics: DayScrubHaptics) {
            self.haptics = haptics
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var ancestor = superview
            while let view = ancestor {
                if let list = view as? UICollectionView { return haptics.attach(to: list) }
                ancestor = view.superview
            }
        }
    }
}
