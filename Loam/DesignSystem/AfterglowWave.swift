import SwiftUI

/// One share of a month's spending, drawn as a bundle of the wave's strands.
struct WaveShare: Identifiable, Equatable {
    let id: String
    /// Minor units; only the proportions matter.
    let amount: Int
    let color: Color
}

/// The Afterglow wave: fine luminous strands braided into one ribbon.
///
/// At rest (`progress` 0) it is an illustration. Opening it (`progress` 1) sorts the strands into one
/// bundle per share, sized by its part of the total, ending in a point of light at each share's row.
/// It never moves on its own, so Reduce Motion only needs callers to skip animating `progress`.
struct AfterglowWave: View, Animatable {
    let shares: [WaveShare]
    var progress: Double = 0
    /// Dims every share but this one.
    var selection: String?

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    private struct Strand {
        let ys: [Double]
        let gradient: Gradient
        let emphasis: Double

        init(_ index: Int) {
            let v = 2 * Double(index) / Double(AfterglowWave.count - 1) - 1
            ys = (0...AfterglowWave.steps).map { j in
                let t = Double(j) / Double(AfterglowWave.steps) * 2 * .pi
                let mid = 0.51 + 0.18 * sin(t + 0.6) + 0.041 * sin(2 * t - 1)
                let offset = v * 0.25 * cos(t * 0.81 - 0.7)
                return mid + offset + 0.105 * sin(v * 2.7 + t * 1.5 - 0.4) + 0.04 * v * v
            }
            gradient = Gradient(colors: (0...16).map { i in
                let h = 0.5 + 0.62 * sin(6 * Double(i) / 16 + v * 1.8 - 2)
                return Aurora.spectrum[min(5, max(0, Int((h * 5).rounded())))]
            })
            emphasis = 0.105 + 0.12 * pow(0.5 + 0.5 * sin(25 * v), 3) + 0.41 * pow(abs(v), 10)
                + (index.isMultiple(of: 4) ? 0.26 : 0)
        }
    }

    fileprivate static let count = 156
    fileprivate static let steps = 80
    private static let strands = (0..<count).map(Strand.init)

    var body: some View {
        Canvas { context, size in
            let total = max(1, shares.reduce(0) { $0 + max(0, $1.amount) })
            // An empty month still shows the resting wave, as one quiet bundle.
            let parts = shares.contains { $0.amount > 0 } ? shares.filter { $0.amount > 0 } : [WaveShare(id: "", amount: 1, color: Aurora.personal)]
            let p = min(1, max(0, progress))
            let width = size.width, height = size.height
            let end = width * (1 - 0.61 * p)
            let pitch = height / Double(parts.count)
            context.blendMode = .plusLighter
            var start = 0.0
            for (index, part) in parts.enumerated() {
                let fraction = parts.count == 1 ? 1 : Double(max(0, part.amount)) / Double(total)
                let center = pitch * (Double(index) + 0.5)
                let alpha = (selection == nil || selection == part.id) ? 1 : 0.25
                let low = Int(round(start * Double(Self.count)))
                let high = min(Self.count, max(low + 1, Int(round((start + fraction) * Double(Self.count)))))
                start += fraction
                for k in low..<high {
                    let strand = Self.strands[k]
                    let v = (Double(k - low) + 0.5) / Double(high - low) - 0.5
                    var path = Path()
                    for j in 0...Self.steps {
                        let x = Double(j) / Double(Self.steps)
                        let arch = sin(x * .pi)
                        let spread = fraction * pitch * (0.25 + 0.78 * arch)
                        let spine = height / 2 + (center - height / 2) * (1 - pow(1 - x, 2.7))
                        let opened = spine + v * spread + 0.08 * height * sin(2 * .pi * x) * (1 - x)
                        let local = p + 1.35 * p * (1 - p) * (0.5 - x)
                        let y = strand.ys[j] * height
                        let point = CGPoint(x: x * end, y: y + (opened - y) * local)
                        if j == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                    let light = alpha * strand.emphasis
                    let spectrum = GraphicsContext.Shading.linearGradient(strand.gradient, startPoint: .zero, endPoint: CGPoint(x: end, y: 0))
                    let solid = GraphicsContext.Shading.color(part.color)
                    func draw(_ style: GraphicsContext.Shading, _ opacity: Double) {
                        guard opacity > 0 else { return }
                        context.opacity = opacity
                        context.stroke(path, with: style, lineWidth: 0.6)
                        if k.isMultiple(of: 3) {
                            context.opacity = opacity * 0.27
                            context.stroke(path, with: style, lineWidth: 3.2)
                            context.opacity = opacity * 0.03
                            context.stroke(path, with: style, style: StrokeStyle(lineWidth: 31, lineCap: .round))
                        }
                    }
                    draw(spectrum, light * (1 - p))
                    draw(solid, light * p * 0.71)
                }

                guard p > 0 else { continue }
                context.opacity = p * p * alpha
                let r = 18.0
                let point = CGPoint(x: end, y: center)
                context.fill(Path(ellipseIn: CGRect(x: end - r, y: center - r, width: 2 * r, height: 2 * r)),
                             with: .radialGradient(Gradient(colors: [part.color.opacity(0.62), .clear]), center: point, startRadius: 0, endRadius: r))
                context.fill(Path(ellipseIn: CGRect(x: end - 4, y: center - 4, width: 8, height: 8)), with: .color(part.color))
            }
        }
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .white, location: 0.125),
                                     .init(color: .white, location: 0.9), .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
        .accessibilityHidden(true)
    }
}

/// Ember, the Ask Loam mark: a small orb of the wave's light.
///
/// While Loam is thinking it breathes; with Reduce Motion it stays still and brightens instead.
struct EmberMark: View {
    var size: CGFloat = 22
    var isThinking = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathe = false

    var body: some View {
        ZStack {
            Circle()
                .fill(AngularGradient(colors: Aurora.spectrum.dropLast() + [Aurora.spectrum[0]], center: .center, angle: .degrees(200)))
                .blur(radius: size * 0.06)
            Circle()
                .fill(RadialGradient(colors: [.white.opacity(0.95), .white.opacity(0)], center: UnitPoint(x: 0.36, y: 0.32),
                                     startRadius: 0, endRadius: size * 0.42))
        }
        .clipShape(.circle)
        .frame(width: size * 0.84, height: size * 0.84)
        .shadow(color: Aurora.spectrum[2].opacity(isThinking && reduceMotion ? 0.95 : 0.6), radius: size * 0.22)
        .scaleEffect(breathe ? 1.08 : 1)
        .frame(width: size, height: size)
        .onChange(of: isThinking, initial: true) { _, thinking in
            guard !reduceMotion else { return }
            withAnimation(thinking ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true) : .easeOut(duration: 0.3)) {
                breathe = thinking
            }
        }
        .accessibilityHidden(true)
    }
}
