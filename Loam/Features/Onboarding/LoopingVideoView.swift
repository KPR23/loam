import AVFoundation
import SwiftUI

/// The short promo clips shipped inside the app. A clip that isn't bundled (or no clip for the
/// person's language) is nil, and the screens fall back to the Loam mark.
enum LoamVideo {
    /// Shown on the first onboarding page.
    static var onboardingPreview: URL? { url("onboarding-preview") }
    /// Plays quietly behind the sign-in screen.
    static var signInLoop: URL? { url("sign-in-loop") }

    /// `name-pl.mp4` for Polish and `name-en.mp4` otherwise, in the app bundle.
    private static func url(_ name: String) -> URL? {
        let language = Bundle.main.preferredLocalizations.first == "pl" ? "pl" : "en"
        return Bundle.main.url(forResource: "\(name)-\(language)", withExtension: "mp4")
            ?? Bundle.main.url(forResource: "\(name)-en", withExtension: "mp4")
    }
}

/// A muted clip that loops while `isPlaying`. It stays on its first frame when Reduce Motion is on.
struct LoopingVideoView: View {
    let url: URL
    var isPlaying = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        LoopingPlayerRepresentable(url: url, isPlaying: isPlaying && !reduceMotion)
    }
}

private struct LoopingPlayerRepresentable: UIViewRepresentable {
    let url: URL
    let isPlaying: Bool

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.load(url)
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        view.setPlaying(isPlaying)
    }

    static func dismantleUIView(_ view: PlayerView, coordinator: ()) {
        view.setPlaying(false)
    }
}

private final class PlayerView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }

    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?

    private var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }

    func load(_ url: URL) {
        // Ambient: mute it and don't interrupt the person's music.
        try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
        let player = AVQueuePlayer()
        player.isMuted = true
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        playerLayer?.player = player
        playerLayer?.videoGravity = .resizeAspectFill
        self.player = player
    }

    func setPlaying(_ playing: Bool) {
        if playing { player?.play() } else { player?.pause() }
    }
}
