import AppKit
import AVFoundation

/// The video, aspect-fit and centred on black.
final class VideoView: NSView {
    let playerLayer: AVPlayerLayer

    init(player: AVPlayer) {
        playerLayer = AVPlayerLayer(player: player)
        playerLayer.videoGravity = .resizeAspect
        super.init(frame: .zero)
        let rootLayer = CALayer()
        rootLayer.backgroundColor = CGColor(gray: 0, alpha: 1)
        rootLayer.addSublayer(playerLayer)
        // Set before `wantsLayer`: the view hosts our layer and AppKit never draws into it.
        layer = rootLayer
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        // A sublayer animates to its new frame by default.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}
