import AppKit
import AVFoundation

/// The video, aspect-fit and centred on black.
final class VideoView: NSView {
    /// The video on show.
    private(set) var playerLayer: AVPlayerLayer?
    /// The next one, behind it until its picture is there.
    private var prepared: AVPlayerLayer?
    private let rootLayer = CALayer()

    init() {
        super.init(frame: .zero)
        rootLayer.backgroundColor = CGColor(gray: 0, alpha: 1)
        // Set before `wantsLayer`: the view hosts our layer and AppKit never draws into it.
        layer = rootLayer
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    var isPreparedReady: Bool { prepared?.isReadyForDisplay == true }

    func prepare(_ player: AVPlayer) {
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        withoutAnimation {
            prepared?.removeFromSuperlayer()
            layer.frame = bounds
            rootLayer.insertSublayer(layer, at: 0)
        }
        prepared = layer
    }

    func showPrepared() {
        guard let prepared else { return }
        withoutAnimation { playerLayer?.removeFromSuperlayer() }
        playerLayer = prepared
        self.prepared = nil
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        withoutAnimation {
            playerLayer?.frame = bounds
            prepared?.frame = bounds
        }
    }

    /// Layers fade in and out and slide to a new frame by default.
    private func withoutAnimation(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}
