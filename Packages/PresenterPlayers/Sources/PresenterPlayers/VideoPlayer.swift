import AVFoundation
import AppKit
import Combine
import PresenterCore
import VideoToolbox

/// Plays one video file: once, holding its last frame, or as a gapless loop.
///
/// Events may come back into the player (the show controller answers one with a command),
/// so sending an event is always the last thing a method does.
public final class VideoPlayer: StagePlayer {
    private enum Phase { case unstarted, playing, finished, stopped }
    /// `preparing`: the file is open and its first frame is on the way.
    private enum Preparation { case closed, opening, preparing, ready, failed(PlayerError) }

    private let url: URL
    private let videoView = VideoView()
    /// A new one for every preparation: the old one's picture stays on the view until the new one has its own.
    /// Safe mode's overlays put it on a layer of their own; tests read it too.
    private(set) var player = AVQueuePlayer()
    /// Seconds the first frame may take, once the file is open or the video goes back to the beginning.
    var frameDeadline = 5.0

    private var phase = Phase.unstarted
    private var preparation = Preparation.closed
    private var clip: Clip?
    private var looper: AVPlayerLooper?
    /// The loop still on the view while its successor is prepared: without its looper it would go blank.
    private var oldLooper: AVPlayerLooper?
    /// How often in a row the layer has called itself ready.
    private var readyAnswers = 0
    /// It draws a little after the first time; in 80 starts and restarts with sound, five answers were always enough
    /// and three were not. Asked every 5 ms or slower, so seven take 30 ms or more.
    private static let readyAnswersNeeded = 7
    /// What the view shows while the player has no buffer for the present moment, as just after a jump.
    private var heldFrame: CVPixelBuffer?
    private var events: PlayerEventSink?
    private var loops = false
    private var isRestarting = false

    private var openTask: Task<Void, Never>?
    private var firstFrameTask: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var observers: Set<AnyCancellable> = []
    private var preloadWaiters: [CheckedContinuation<Result<Void, PlayerError>, Never>] = []

    public private(set) var position: Position?
    public var view: NSView { videoView }
    public var slideCount: Int? { clip == nil ? nil : 1 }
    public var isMuted = false { didSet { player.isMuted = isMuted } }
    public var mediaTime: MediaTime? {
        guard position != nil, let clip else { return nil }
        let elapsed = player.currentTime().seconds
        return MediaTime(elapsed: elapsed.isFinite ? min(max(elapsed, 0), clip.duration) : 0, duration: clip.duration)
    }

    public init(url: URL) { self.url = url }

    // MARK: Player

    public func preload() async throws(PlayerError) {
        open()
        if let outcome = preloadOutcome { return try outcome.get() }
        try await withCheckedContinuation { preloadWaiters.append($0) }.get()
    }

    /// A video has one slide, so any start slide means the beginning.
    public func start(at slide: Int, loops: Bool, events: @escaping PlayerEventSink) {
        guard phase == .unstarted else { return log("start ignored") }
        log(loops ? "start looping" : "start")
        phase = .playing
        self.loops = loops
        self.events = events
        switch preparation {
        case .closed: open()
        case .opening: break
        case .preparing: if loops { prepareItems() } // preloaded to play once
        case .ready: if loops { prepareItems() } else { begin() }
        case .failed(let error): fail(error)
        }
    }

    /// The video is its own last slide: Next leaves it, or starts a loop again.
    public func next() {
        guard mayAct("next") else { return }
        if loops { restart() } else if !isRestarting { finish(with: .ended) }
    }

    public func previous() {
        guard mayAct("previous") else { return }
        restart()
    }

    public func goTo(slide: Int) {
        guard mayAct("goTo") else { return }
        restart()
    }

    public func stop() {
        guard phase != .stopped else { return }
        log("stop")
        phase = .stopped
        events = nil
        cancelWork()
        openTask?.cancel()
        settlePreload()
    }

    public func notes(for slide: Int) async -> String? { nil }

    // MARK: StagePlayer

    /// Nothing to do: the layer scales the video.
    public func setOutputPixelSize(_ size: CGSize) {}

    /// Nil before `started`, which waits for the first frame; never nil after it, unless the format cannot be converted.
    public func currentFrame() -> CGImage? {
        guard position != nil, let clip, let buffer = currentBuffer ?? heldFrame else { return nil }
        return clip.picture(of: buffer)
    }

    public func image(for slide: Int, maxPixelSize: Int) async -> CGImage? {
        guard phase != .stopped, slide == 1, maxPixelSize > 0 else { return nil }
        if case .failed = preparation { return nil }
        let image = await Self.thumbnail(of: url, maxPixelSize: maxPixelSize)
        return phase == .stopped ? nil : image
    }

    private nonisolated static func thumbnail(of url: URL, maxPixelSize: Int) async -> CGImage? {
        let asset = Clip.asset(url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let start = try? await Clip.firstFrame(of: track) else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        return try? await generator.image(at: start).image
    }

    // MARK: Preparing

    private func open() {
        guard phase != .stopped, case .closed = preparation else { return }
        preparation = .opening
        openTask = Task { [weak self, url] in
            let result = await Clip.open(url)
            self?.opened(result)
        }
    }

    private func opened(_ result: Result<Clip, PlayerError>) {
        guard phase != .stopped else { return }
        switch result {
        case .success(let clip):
            self.clip = clip
            prepareItems()
        case .failure(let error): fail(error)
        }
    }

    /// Queues the clip from its first frame, paused, and waits until that frame is there.
    private func prepareItems() {
        guard let clip else { return }
        preparation = .preparing
        player.pause()
        observers = []
        if position != nil { heldFrame = currentBuffer ?? heldFrame }
        oldLooper = looper
        looper = nil
        // A player used again would still call its layer ready from the last picture, and turn it black meanwhile.
        player = AVQueuePlayer()
        player.isMuted = isMuted
        videoView.prepare(player)
        let item = AVPlayerItem(asset: clip.asset)
        if loops {
            // Raises an exception for a clip without duration or a range outside it; `Clip` rules both out.
            let looper = AVPlayerLooper(player: player, templateItem: item, timeRange: clip.loopRange)
            self.looper = looper
            observe(looper.publisher(for: \.status).filter { $0 == .failed }) { $0.playbackFailed(looper.error) }
            for item in looper.loopingPlayerItems { prepare(item) }
        } else {
            prepare(item)
            player.actionAtItemEnd = .pause
            player.insert(item, after: nil)
            // Before the first frame the layer is blank and yet says that it is ready.
            if clip.firstFrame > .zero { player.seek(to: clip.firstFrame, toleranceBefore: .zero, toleranceAfter: .zero) }
            observe(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item)) { $0.reachedEnd() }
        }
        startDeadline()
        firstFrameTask?.cancel()
        readyAnswers = 0
        firstFrameTask = Task { [weak self] in
            // The video output has no "first frame" signal that also covers the layer, so ask.
            while !Task.isCancelled, self?.takeFirstFrame() == false {
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
    }

    private func prepare(_ item: AVPlayerItem) {
        // The decoder's own pixel format: nothing is converted until somebody wants a still.
        item.add(AVPlayerItemVideoOutput(pixelBufferAttributes: nil))
        let center = NotificationCenter.default
        observe(item.publisher(for: \.status).filter { $0 == .failed }) { $0.playbackFailed(item.error) }
        observe(center.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)) { $0.playbackFailed(item.error) }
        observe(center.publisher(for: AVPlayerItem.playbackStalledNotification, object: item)) { $0.log("stalled") }
    }

    /// AVFoundation reports on any thread; `action` runs on the main one, in order.
    private func observe<P: Publisher>(_ publisher: P, _ action: @escaping @MainActor (VideoPlayer) -> Void) where P.Failure == Never {
        publisher.receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self else { return }
            action(self)
        }.store(in: &observers)
    }

    /// The picture that belongs to the present moment, in the decoder's format and orientation.
    private var currentBuffer: CVPixelBuffer? {
        guard let item = player.currentItem else { return nil }
        let output = item.outputs.lazy.compactMap { $0 as? AVPlayerItemVideoOutput }.first
        return output?.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil)
    }

    /// False while there is still something to wait for.
    private func takeFirstFrame() -> Bool {
        guard videoView.isPreparedReady, let buffer = currentBuffer else { return false }
        readyAnswers += 1
        guard readyAnswers >= Self.readyAnswersNeeded else { return false }
        videoView.showPrepared()
        oldLooper = nil
        heldFrame = buffer
        preparation = .ready
        deadline?.cancel()
        settlePreload()
        if phase == .playing { begin() }
        return true
    }

    /// Nil while there is still something to wait for.
    private var preloadOutcome: Result<Void, PlayerError>? {
        if phase == .stopped { return .failure(.stopped) }
        return switch preparation {
        case .closed, .opening, .preparing: nil
        case .ready: .success(())
        case .failed(let error): .failure(error)
        }
    }

    private func settlePreload() {
        guard !preloadWaiters.isEmpty, let outcome = preloadOutcome else { return }
        let waiters = preloadWaiters
        preloadWaiters = []
        for waiter in waiters { waiter.resume(returning: outcome) }
    }

    // MARK: Playing

    /// The first frame is on the view: play from here, for the first time or again.
    private func begin() {
        isRestarting = false
        deadline?.cancel()
        player.play()
        let isFirst = position == nil
        let new = Position(slide: 1, count: 1, isAtEnd: !loops)
        position = new
        log(isFirst ? "started" : "restarted")
        events?(isFirst ? .started(new) : .positionChanged(new))
    }

    /// After `started` and before `ended`, `failed` or `stop`.
    private func mayAct(_ command: String) -> Bool {
        let may = phase == .playing && position != nil
        log(may ? command : "\(command) ignored")
        return may
    }

    /// Back to the beginning. Pressing again meanwhile changes nothing: one answer covers all presses.
    private func restart() {
        guard !isRestarting else { return }
        isRestarting = true
        // A looper's items may not be moved in time (AVPlayerLooper.h), so a loop is set up again.
        guard !loops, let clip else { return prepareItems() }
        startDeadline()
        player.pause() // or it would run on from the beginning before the answer is sent
        Task { [weak self, player] in
            _ = await player.seek(to: clip.firstFrame, toleranceBefore: .zero, toleranceAfter: .zero)
            guard let self, phase == .playing else { return }
            begin()
        }
    }

    /// A file cut off before its first frame opens and then stays silent; without this the player would wait for ever.
    private func startDeadline() {
        deadline?.cancel()
        deadline = Task { [weak self, frameDeadline] in
            guard (try? await Task.sleep(for: .seconds(frameDeadline))) != nil, !Task.isCancelled else { return }
            self?.fail(.tooSlow)
        }
    }

    private func reachedEnd() {
        // An end that was on its way when the speaker went back to the beginning no longer counts.
        guard phase == .playing, position != nil, !isRestarting else { return }
        finish(with: .ended)
    }

    private func playbackFailed(_ error: (any Error)?) {
        if let error = error as NSError? { // domain and code only: the text may name the file
            PlayerLog.logger.error("video playback error \(error.domain, privacy: .public) \(error.code)")
        }
        fail(.unreadable)
    }

    private func fail(_ error: PlayerError) {
        guard phase == .unstarted || phase == .playing else { return }
        PlayerLog.logger.error("video failed: \(error.reason, privacy: .public)")
        preparation = .failed(error)
        settlePreload()
        if phase == .playing { finish(with: .failed(reason: error.reason)) } else { cancelWork() }
    }

    private func finish(with event: PlayerEvent) {
        phase = .finished
        cancelWork()
        let sink = events
        events = nil
        sink?(event)
    }

    /// The last picture stays on the view.
    private func cancelWork() {
        player.pause()
        firstFrameTask?.cancel()
        deadline?.cancel()
        observers = []
    }

    private func log(_ message: String) {
        PlayerLog.logger.info("video \(message, privacy: .public)")
    }
}

/// What must be known about a file before it may be played.
private struct Clip: Sendable {
    let asset: AVURLAsset
    let duration: Double
    let size: CGSize
    let transform: CGAffineTransform
    /// Usually zero. Later in files whose sound begins before their picture, or that were cut from a stream.
    let firstFrame: CMTime
    /// From the first frame to the end, so that a loop has no blank moment. Invalid: the whole clip.
    let loopRange: CMTimeRange

    /// Media outside the file is never played: it may be anywhere on this Mac, or gone when the show starts.
    static func asset(_ url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
    }

    static func open(_ url: URL) async -> Result<Clip, PlayerError> {
        guard FileManager.default.fileExists(atPath: url.path) else { return .failure(.fileMissing) }
        let asset = asset(url)
        do {
            let (tracks, isPlayable, duration) = try await asset.load(.tracks, .isPlayable, .duration)
            guard !tracks.isEmpty else { return .failure(.unreadable) }
            // The restrictions alone would let such a file open and then wait for frames that never come.
            for track in tracks where try await !track.load(.isSelfContained) {
                return .failure(.other("video is only a link to another file"))
            }
            guard isPlayable else { return .failure(.unsupported) }
            guard duration.isNumeric, duration > .zero else { return .failure(.empty) }
            // Without an enabled video track the layer never gets a picture.
            for track in tracks where track.mediaType == .video {
                let (isEnabled, size, transform) = try await track.load(.isEnabled, .naturalSize, .preferredTransform)
                guard isEnabled else { continue }
                let start = try await firstFrame(of: track)
                return .success(Clip(asset: asset, duration: duration.seconds, size: size, transform: transform,
                                     firstFrame: start, loopRange: loopRange(from: start, duration: duration)))
            }
            return .failure(.empty)
        } catch {
            return .failure(.unreadable)
        }
    }

    /// When the track's picture begins. Before that its layer is blank and yet says that it is ready.
    static func firstFrame(of track: AVAssetTrack) async throws -> CMTime {
        let start = try await track.load(.segments).first { !$0.isEmpty }?.timeMapping.target.start
        guard let start, start.isNumeric, start > .zero else { return .zero }
        return start
    }

    private static func loopRange(from start: CMTime, duration: CMTime) -> CMTimeRange {
        guard start > .zero else { return .invalid }
        // Rounding between time scales must not push the end past the clip's: the looper would raise an exception.
        let range = CMTimeRange(start: start, duration: duration - start - CMTime(value: 1, timescale: 10_000))
        return range.duration > .zero && range.end <= duration ? range : .invalid
    }

    /// The buffer as the audience sees it: turned by the track's transform, with square pixels.
    func picture(of buffer: CVPixelBuffer) -> CGImage? {
        var converted: CGImage?
        VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &converted)
        guard let image = converted else { return nil }
        let shown = CGRect(origin: .zero, size: size).applying(transform) // numbers from the file: anything is possible
        let isUpright = transform.a == 1 && transform.b == 0 && transform.c == 0 && transform.d == 1
        guard shown.width > 0, shown.height > 0, [shown.width, shown.height, shown.minX, shown.maxY].allSatisfy(\.isFinite),
              !isUpright || CGSize(width: image.width, height: image.height) != shown.size else { return image }
        let scale = min(1, Self.maxStillSide / max(shown.width, shown.height))
        guard let context = CGContext(data: nil, width: max(1, Int((shown.width * scale).rounded())),
                                      height: max(1, Int((shown.height * scale).rounded())),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return image }
        context.scaleBy(x: scale, y: scale)
        // The transform counts from the top left, Core Graphics from the bottom left: flip, turn, flip back.
        context.translateBy(x: -shown.minX, y: shown.maxY)
        context.scaleBy(x: 1, y: -1)
        context.concatenate(transform)
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: size))
        return context.makeImage()
    }

    /// Drawing a still happens on the main thread, so its cost must not be up to the file.
    private static let maxStillSide: CGFloat = 4096
}
