import CoreMotion
import SwiftUI

/// The paywall's hero: the PRO mark, floating gently and tilting with the phone.
/// Holds still with Reduce Motion.
struct ProEmblem: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            let lift = sin(t * 1.1) * 2.5

            TiltingProMark(height: ProMark.baseSize.height)
                .shadow(color: .black.opacity(0.12), radius: 12 - lift, y: 10 - lift)
                .offset(y: -lift)
        }
        .frame(width: ProMark.baseSize.width + 24, height: ProMark.baseSize.height + 24)
        .accessibilityHidden(true)
    }
}

/// The app's PRO mark as a soft clay tile: a pale accent pill with puffy accent lettering.
/// `height` scales the whole mark; the paywall hero uses the full 40 pt.
struct ProMark: View {
    static let baseSize = CGSize(width: 90, height: 40)

    var height: CGFloat = baseSize.height

    var body: some View {
        let accent = HomeTheme.solidAccent
        let clay = Self.pastel(of: accent)
        let scale = height / Self.baseSize.height

        ZStack {
            // Thickness: a slightly darker copy just below the face.
            Capsule()
                .fill(Self.pastel(of: accent, whiteness: 0.72))
                .offset(y: 3 * scale)

            // Face: lit from the top left, shaded toward the bottom right, like soft plastic.
            Capsule()
                .fill(
                    clay
                        .shadow(.inner(color: .white.opacity(0.9), radius: 4 * scale, x: 2 * scale, y: 3 * scale))
                        .shadow(.inner(color: accent.opacity(0.28), radius: 6 * scale, x: -3 * scale, y: -4 * scale))
                )

            Text("PRO")
                .font(.system(size: 22 * scale, weight: .heavy, design: .rounded))
                .tracking(1.5 * scale)
                .foregroundStyle(
                    accent
                        .shadow(.inner(color: .white.opacity(0.55), radius: 1.5 * scale, x: scale, y: 1.5 * scale))
                        .shadow(.drop(color: accent.opacity(0.35), radius: 2 * scale, y: 2 * scale))
                )
        }
        .frame(width: Self.baseSize.width * scale, height: height)
    }

    /// The accent mixed toward white, for the clay body.
    static func pastel(of color: Color, whiteness: CGFloat = 0.84) -> Color {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        let mix = { (channel: CGFloat) in channel + (1 - channel) * whiteness }
        return Color(red: mix(red), green: mix(green), blue: mix(blue))
    }
}

/// The PRO mark, turning in 3D as the phone tilts, like a physical badge.
/// Holds still when Reduce Motion is on.
struct TiltingProMark: View {
    var height: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var tilt = DeviceTilt()

    var body: some View {
        ProMark(height: height)
            .rotation3DEffect(.degrees(tilt.pitch * 16), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
            .rotation3DEffect(.degrees(tilt.roll * 22), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
            .onAppear { if !reduceMotion { tilt.start() } }
            .onDisappear { tilt.stop() }
            .onChange(of: reduceMotion) { _, reduced in
                if reduced { tilt.stop() } else { tilt.start() }
            }
    }
}

/// How far the phone has tilted since it started being watched, from -1 to 1 on each axis.
/// The first reading is the rest position, so the badge starts flat however the phone is held.
@MainActor
final class DeviceTilt: ObservableObject {
    @Published private(set) var roll: Double = 0
    @Published private(set) var pitch: Double = 0

    private let manager = CMMotionManager()
    private var reference: CMAttitude?
    /// Radians of tilt that count as a full -1...1 swing.
    private static let range = 0.6

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        reference = nil
        manager.deviceMotionUpdateInterval = 1 / 60
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, let attitude = motion?.attitude else { return }
            MainActor.assumeIsolated { self.update(with: attitude) }
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        reference = nil
        roll = 0
        pitch = 0
    }

    private func update(with attitude: CMAttitude) {
        guard let reference else {
            reference = attitude.copy() as? CMAttitude
            return
        }
        attitude.multiply(byInverseOf: reference)
        let clamp = { (value: Double) in min(max(value / Self.range, -1), 1) }
        // Eases toward the reading, so sensor jitter doesn't shake the badge.
        roll += (clamp(attitude.roll) - roll) * 0.2
        pitch += (clamp(attitude.pitch) - pitch) * 0.2
    }
}

/// Marks a control that opens the paywall for accounts without Pro.
struct ProBadge: View {
    var body: some View {
        Text("PRO")
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(Color.accentColor)
            .background(Color.accentColor.opacity(0.15), in: Capsule())
            .accessibilityLabel("Requires Loam Pro")
    }
}
