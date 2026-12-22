import AVFoundation
import PresenterCore
import QuartzCore

/// A manifest overlay whose file is there and whose rectangle can be used.
struct SafeModeOverlay: Equatable, Sendable {
    let video: URL
    /// Fractions of the slide image, origin top left.
    let rect: CGRect
    let loops: Bool

    init?(_ listed: SafeModeManifest.Overlay, in folder: URL) {
        // Far outside any slide is damage, and Core Animation raises on rectangles that overflow.
        let numbers = [listed.x, listed.y, listed.width, listed.height]
        guard listed.width > 0, listed.height > 0, numbers.allSatisfy({ abs($0) <= 10 }),
              let video = SafeModeManifest.file(listed.video, in: folder) else { return nil }
        self.video = video
        rect = CGRect(x: listed.x, y: listed.y, width: listed.width, height: listed.height)
        loops = listed.loops ?? false
    }

    /// The video's place on a layer whose origin is at the bottom left, for a picture at `imageRect`.
    func frame(in imageRect: CGRect) -> CGRect {
        CGRect(x: imageRect.minX + rect.minX * imageRect.width, y: imageRect.maxY - rect.maxY * imageRect.height,
               width: rect.width * imageRect.width, height: rect.height * imageRect.height)
    }
}

/// The videos over the visible slide of a safe-mode deck. A `VideoPlayer` runs each one, so a file that cannot
/// be played is found out there; the picture goes into a layer of our own, on top of the slide.
@MainActor final class VideoOverlays: PageDecoration {
    @MainActor private final class Playing {
        let overlay: SafeModeOverlay
        let video: VideoPlayer
        /// Transparent until the video has a picture.
        let layer = AVPlayerLayer()

        init(_ overlay: SafeModeOverlay) {
            self.overlay = overlay
            video = VideoPlayer(url: overlay.video)
        }

        func remove() {
            video.stop()
            withoutAnimation { layer.removeFromSuperlayer() }
            layer.player = nil
        }
    }

    /// By slide number. The page source fills it when it opens.
    var slides: [Int: [SafeModeOverlay]] = [:]
    /// How many videos of one slide play. Starting eight, one by one, held the main thread, and with it the clicker,
    /// for 60 ms at most in 19 of 20 runs and once for 0.3 s; with ten the long stalls became common.
    static let limit = 8
    /// Videos of the visible slide beyond `limit`: not played.
    private(set) var leftOut = 0
    private var playing: [Playing] = []
    private var isMuted = false
    private var imageRect = CGRect.zero
    /// Starts the videos after the first, one after the other.
    private var adding: Task<Void, Never>?

    func show(page: Int, on layer: CALayer, imageRect: CGRect) {
        removeAll()
        self.imageRect = imageRect
        let listed = slides[page] ?? []
        leftOut = max(0, listed.count - Self.limit)
        if leftOut > 0 {
            PlayerLog.logger.error("slide \(page) has \(listed.count) videos, \(self.leftOut) of them not played")
        }
        guard let first = listed.first else { return }
        var newest = add(first, on: layer)
        adding = Task { [weak self] in
            for overlay in listed.dropFirst().prefix(Self.limit - 1) {
                // Started together they would hold the main thread much longer. A silent one is not waited for.
                let patience = ContinuousClock.now + .milliseconds(250)
                while self?.isStarting(newest) == true, ContinuousClock.now < patience, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(5))
                }
                guard !Task.isCancelled, let self else { return }
                newest = add(overlay, on: layer)
            }
        }
    }

    /// Neither on the slide nor given up yet.
    private func isStarting(_ one: Playing) -> Bool {
        one.layer.player == nil && playing.contains { $0 === one }
    }

    private func add(_ overlay: SafeModeOverlay, on layer: CALayer) -> Playing {
        let one = Playing(overlay)
        playing.append(one)
        withoutAnimation {
            one.layer.frame = overlay.frame(in: imageRect)
            layer.addSublayer(one.layer)
        }
        one.video.isMuted = isMuted
        one.video.start(at: 1, loops: overlay.loops) { [weak self, weak one] event in
            guard let one else { return }
            switch event {
            case .started: one.layer.player = one.video.player
            case .failed: self?.drop(one) // the slide image stays
            case .positionChanged, .ended: break // an ended video holds its last frame
            }
        }
        return one
    }

    func layout(imageRect: CGRect) {
        self.imageRect = imageRect
        withoutAnimation {
            for one in playing { one.layer.frame = one.overlay.frame(in: imageRect) }
        }
    }

    func setMuted(_ muted: Bool) {
        isMuted = muted
        for one in playing { one.video.isMuted = muted }
    }

    /// The last pictures stay, as the slide does.
    func stop() {
        adding?.cancel()
        for one in playing { one.video.stop() }
    }

    private func drop(_ one: Playing) {
        one.remove()
        playing.removeAll { $0 === one }
    }

    private func removeAll() {
        adding?.cancel()
        for one in playing { one.remove() }
        playing = []
    }

    /// The player was released. Its view may live on, so the videos must be taken off it.
    deinit {
        let left = playing
        guard !left.isEmpty else { return }
        Task { @MainActor in
            for one in left { one.remove() }
        }
    }
}

/// A layer of our own would otherwise fade in and slide to a new frame.
@MainActor private func withoutAnimation(_ change: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    change()
    CATransaction.commit()
}
