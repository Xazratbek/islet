import SwiftUI
import AVFoundation
import AppKit

/// The iPhone-style Face ID unlock animation in the notch, using glance's (MIT) prebaked clips:
/// `.idle` is a still face glyph (first frame of the success clip, so the swap into video is seamless),
/// `.success` plays the face → orb → ring → checkmark, `.failure` the shake. Plays once and holds the
/// final frame. Adapted from jonnyoo/glance's ScanAnimationView.
enum ScanMedia: Equatable {
    case idle, success, failure

    var videoResourceName: String? {
        switch self {
        case .idle: nil
        case .success: "unlockanimation"
        case .failure: "unsuccessfulunlockanimation"
        }
    }
}

struct ScanAnimationView: NSViewRepresentable {
    let media: ScanMedia

    func makeNSView(context: Context) -> ScanAnimationHostView {
        let view = ScanAnimationHostView()
        view.apply(media: media)
        return view
    }

    func updateNSView(_ nsView: ScanAnimationHostView, context: Context) {
        nsView.apply(media: media)
    }
}

final class ScanAnimationHostView: NSView {
    private var player: AVPlayer?
    private let playerLayer = AVPlayerLayer()
    private let stillImageLayer = CALayer()
    private var currentMedia: ScanMedia?
    private var readyObservation: NSKeyValueObservation?
    private var fallbackRevealWorkItem: DispatchWorkItem?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = CALayer()

        stillImageLayer.contentsGravity = .resizeAspect
        if let still = Self.loadStill() { stillImageLayer.contents = still }
        layer?.addSublayer(stillImageLayer)

        playerLayer.videoGravity = .resizeAspect
        playerLayer.isHidden = true
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        stillImageLayer.frame = bounds
        CATransaction.commit()
    }

    func apply(media: ScanMedia) {
        guard media != currentMedia else { return }
        currentMedia = media
        readyObservation = nil
        fallbackRevealWorkItem?.cancel()

        guard let resource = media.videoResourceName else {
            teardownPlayer()
            playerLayer.isHidden = true
            stillImageLayer.isHidden = false
            return
        }
        guard let url = Bundle.main.url(forResource: resource, withExtension: "mp4") else {
            playerLayer.isHidden = true
            stillImageLayer.isHidden = false
            return
        }

        teardownPlayer()
        let newPlayer = AVPlayer(url: url)
        newPlayer.isMuted = true                 // plays on the lock screen — never make noise
        newPlayer.actionAtItemEnd = .none        // hold the final frame (checkmark), don't rewind
        playerLayer.player = newPlayer
        player = newPlayer

        let reveal: () -> Void = { [weak self] in
            guard let self else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.playerLayer.isHidden = false
            self.stillImageLayer.isHidden = true
            CATransaction.commit()
        }
        readyObservation = playerLayer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] _, change in
            guard change.newValue == true else { return }
            DispatchQueue.main.async {
                self?.fallbackRevealWorkItem?.cancel()
                reveal()
                self?.readyObservation = nil
            }
        }
        let fallback = DispatchWorkItem { reveal() }
        fallbackRevealWorkItem = fallback
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: fallback)

        newPlayer.seek(to: .zero)
        newPlayer.play()
    }

    private func teardownPlayer() {
        readyObservation = nil
        fallbackRevealWorkItem?.cancel()
        player?.pause()
        player = nil
        playerLayer.player = nil
    }

    private static func loadStill() -> NSImage? {
        guard let url = Bundle.main.url(forResource: "unlockstatic", withExtension: "png") else { return nil }
        return NSImage(contentsOf: url)
    }
}

/// Wraps `ScanAnimationView` to fill the island's unlock card, centered below the notch.
struct GlanceUnlockView: View {
    @Environment(AppModel.self) private var model
    let media: ScanMedia
    let layout: IslandLayout

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: model.state.notchSize.height)
            ScanAnimationView(media: media)
                .frame(width: 128, height: 128)
                .frame(maxWidth: .infinity)
            Spacer(minLength: 0)
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .top)
    }
}
