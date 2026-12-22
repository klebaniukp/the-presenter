import AppKit
import PresenterCore

public struct PagedOptions: Equatable, Sendable {
    /// A requested slide that takes longer than this fails the player.
    public var slideDeadline: Double
    /// How long each slide stays when the item loops. Nil: stay on the first slide.
    public var loopSlideSeconds: Double?
    /// Show black instead of failing when the start slide cannot be read.
    public var toleratesBadStartSlide: Bool

    public init(slideDeadline: Double = 5, loopSlideSeconds: Double? = 10, toleratesBadStartSlide: Bool = false) {
        self.slideDeadline = slideDeadline
        self.loopSlideSeconds = loopSlideSeconds
        self.toleratesBadStartSlide = toleratesBadStartSlide
    }
}

/// Plays anything made of pages: PDF, images, safe mode. The format is the `PageSource`'s business.
///
/// Events may come back into the player (the show controller answers one with a command),
/// so sending an event is always the last thing a method does.
public final class PagedPlayer: StagePlayer {
    typealias Sleep = @Sendable (Double) async throws -> Void

    private enum Phase { case unstarted, playing, finished, stopped }
    private enum Document { case closed, opening, open(count: Int), failed(PlayerError) }
    private struct Page {
        var image: CGImage? // nil: cannot be read, shown as black
        var size: PixelSize
        var error: PlayerError?
    }
    private struct ThumbnailRequest {
        let slide: Int
        let size: PixelSize
        let reply: CheckedContinuation<CGImage?, Never>
    }

    private let source: any PageSource
    private let options: PagedOptions
    private let decoration: (any PageDecoration)?
    private let sleep: Sleep
    private let kind: String
    private let pageView = PageView()

    private var phase = Phase.unstarted
    private var document = Document.closed
    private var outputSize: PixelSize
    private var events: PlayerEventSink?
    private var loops = false
    private var wanted = 1
    private var shown: Int? // differs from `wanted` while a slide is being prepared
    private var pages: [Int: Page] = [:] // only slides in `window`

    private var openTask: Task<Void, Never>?
    private var renderTask: Task<Void, Never>? // one at a time, so key mashing never builds a queue
    private var deadline: Task<Void, Never>? // runs only while a requested slide is awaited
    private var autoAdvance: Task<Void, Never>?

    private var isPreloading = false
    private var preloadWaiters: [CheckedContinuation<Result<Void, PlayerError>, Never>] = []
    private var openWaiters: [CheckedContinuation<Void, Never>] = []
    private var thumbnails: [ThumbnailRequest] = []
    private var currentThumbnail: ThumbnailRequest?

    public private(set) var position: Position?
    public var mediaTime: MediaTime? { nil }
    public var isMuted = false { didSet { decoration?.setMuted(isMuted) } }
    public var view: NSView { pageView }
    public var slideCount: Int? {
        if case .open(let count) = document { count } else { nil }
    }
    // For tests.
    var preparedSlides: Set<Int> { Set(pages.keys) }
    var isBusy: Bool {
        if case .opening = document, phase != .stopped { return true }
        return renderTask != nil
    }

    init(source: any PageSource, outputSize: CGSize, options: PagedOptions = .init(), decoration: (any PageDecoration)? = nil,
         sleep: @escaping Sleep = { try await Task.sleep(for: .seconds($0)) }) {
        self.source = source
        self.outputSize = PixelSize(outputSize)
        self.options = options
        self.decoration = decoration
        self.sleep = sleep
        kind = String(describing: type(of: source))
        pageView.onLayout = { [weak decoration] rect in decoration?.layout(imageRect: rect) }
    }

    // MARK: Player

    public func preload() async throws(PlayerError) {
        isPreloading = true
        openDocument()
        renderNext()
        if let outcome = preloadOutcome { return try outcome.get() }
        try await withCheckedContinuation { preloadWaiters.append($0) }.get()
    }

    public func start(at slide: Int, loops: Bool, events: @escaping PlayerEventSink) {
        guard phase == .unstarted else { return log("start ignored") }
        log("start", slide: slide)
        phase = .playing
        self.loops = loops
        self.events = events
        wanted = slide
        switch document {
        case .closed: openDocument()
        case .opening: break
        case .open(let count): begin(count: count)
        case .failed(let error): fail(error)
        }
    }

    public func next() {
        guard let count = commandCount("next") else { return }
        guard wanted == count else { return move(to: wanted + 1) }
        // The last slide is still being prepared: an impatient press must not skip it.
        guard shown == wanted else { return }
        if loops { move(to: 1) } else { finish(with: .ended) }
    }

    public func previous() {
        guard commandCount("previous") != nil else { return }
        move(to: max(wanted - 1, 1))
    }

    public func goTo(slide: Int) {
        guard let count = commandCount("goTo") else { return }
        move(to: min(max(slide, 1), count))
    }

    public func stop() {
        guard phase != .stopped else { return }
        log("stop")
        phase = .stopped
        events = nil
        cancelTimers()
        openTask?.cancel()
        renderTask?.cancel()
        renderTask = nil
        pages = [:]
        decoration?.stop()
        resumeOpenWaiters()
        settlePreload()
        rejectThumbnails()
    }

    public func notes(for slide: Int) async -> String? {
        guard phase != .stopped else { return nil }
        openDocument()
        if case .opening = document { await withCheckedContinuation { openWaiters.append($0) } }
        guard phase != .stopped, let slideCount, slide >= 1, slide <= slideCount else { return nil }
        return await source.notes(for: slide)
    }

    // MARK: StagePlayer

    public func setOutputPixelSize(_ size: CGSize) {
        let size = PixelSize(size)
        guard size != outputSize else { return }
        outputSize = size
        renderNext() // pages of the old size stay usable until replaced
    }

    public func currentFrame() -> CGImage? {
        shown == nil ? nil : pageView.image ?? Self.blackPixel
    }

    public func image(for slide: Int, maxPixelSize: Int) async -> CGImage? {
        guard phase != .stopped else { return nil }
        if case .failed = document { return nil }
        return await withCheckedContinuation { reply in
            thumbnails.append(ThumbnailRequest(slide: slide, size: PixelSize(width: maxPixelSize, height: maxPixelSize), reply: reply))
            openDocument()
            renderNext()
        }
    }

    // MARK: Opening

    private func openDocument() {
        guard phase != .stopped, case .closed = document else { return }
        document = .opening
        openTask = Task { [weak self, source] in
            let result: Result<Int, PlayerError>
            do throws(PlayerError) { result = .success(try await source.open()) } catch { result = .failure(error) }
            self?.opened(result)
        }
    }

    private func opened(_ result: Result<Int, PlayerError>) {
        guard phase != .stopped else { return }
        switch result {
        case .success(let count) where count >= 1: document = .open(count: count)
        case .success: document = .failed(.empty)
        case .failure(let error): document = .failed(error)
        }
        resumeOpenWaiters()
        settlePreload()
        switch document {
        case .open(let count) where phase == .playing: begin(count: count)
        case .failed(let error):
            rejectThumbnails()
            log("open failed: \(error.reason)")
            if phase == .playing { fail(error) }
        default: renderNext()
        }
    }

    private func resumeOpenWaiters() {
        let waiters = openWaiters
        openWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    /// Nil while there is still something to wait for. A start takes the preparation over, so it ends the wait.
    private var preloadOutcome: Result<Void, PlayerError>? {
        if phase == .stopped { return .failure(.stopped) }
        switch document {
        case .closed, .opening: return nil
        case .failed(let error): return .failure(error)
        case .open:
            guard phase == .unstarted else { return .success(()) }
            guard window.allSatisfy({ pages[$0] != nil }) else { return nil }
            if let error = pages[1]?.error, !options.toleratesBadStartSlide { return .failure(error) }
            return .success(())
        }
    }

    private func settlePreload() {
        guard !preloadWaiters.isEmpty, let outcome = preloadOutcome else { return }
        let waiters = preloadWaiters
        preloadWaiters = []
        for waiter in waiters { waiter.resume(returning: outcome) }
    }

    // MARK: Moving

    private func begin(count: Int) {
        wanted = min(max(wanted, 1), count)
        settlePreload()
        showOrPrepareWanted()
    }

    /// The slide count if a command may act now: after `started` and before `ended`, `failed` or `stop`.
    private func commandCount(_ command: String) -> Int? {
        guard phase == .playing, position != nil else { log("\(command) ignored"); return nil }
        log(command, slide: wanted)
        return slideCount
    }

    private func move(to slide: Int) {
        wanted = slide
        showOrPrepareWanted()
    }

    private func showOrPrepareWanted() {
        let window = window
        pages = pages.filter { window.contains($0.key) }
        guard shown != wanted, pages[wanted] == nil else { return showWanted() }
        autoAdvance?.cancel()
        // Pressing again does not extend a running deadline, or a hung render would never be noticed.
        if deadline == nil, position != nil { startDeadline() }
        renderNext()
    }

    /// `wanted` is prepared or already visible.
    private func showWanted() {
        if shown != wanted {
            let page = pages[wanted]
            if position == nil, let error = page?.error, !options.toleratesBadStartSlide { return fail(error) }
            pageView.show(page?.image)
            shown = wanted
            decoration?.show(page: wanted, on: pageView.rootLayer, imageRect: pageView.imageRect)
            log("shown", slide: wanted)
        }
        cancelTimers()
        startAutoAdvance()
        renderNext()
        let isFirst = position == nil
        let new = Position(slide: wanted, count: slideCount, isAtEnd: wanted == slideCount && !loops)
        position = new
        events?(isFirst ? .started(new) : .positionChanged(new))
    }

    private func fail(_ error: PlayerError) {
        PlayerLog.logger.error("\(self.kind, privacy: .public) failed: \(error.reason, privacy: .public)")
        finish(with: .failed(reason: error.reason))
    }

    private func finish(with event: PlayerEvent) {
        phase = .finished
        cancelTimers()
        let sink = events
        events = nil
        sink?(event)
    }

    // MARK: Timers

    private func startDeadline() {
        deadline?.cancel()
        deadline = after(options.slideDeadline) { $0.fail(.tooSlow) }
    }

    private func startAutoAdvance() {
        guard loops, let slideCount, slideCount > 1, let seconds = options.loopSlideSeconds, seconds > 0 else { return }
        autoAdvance = after(seconds) { $0.next() }
    }

    private func cancelTimers() {
        deadline?.cancel()
        deadline = nil
        autoAdvance?.cancel()
        autoAdvance = nil
    }

    private func after(_ seconds: Double, _ action: @escaping @MainActor (PagedPlayer) -> Void) -> Task<Void, Never> {
        Task { [weak self, sleep] in
            guard (try? await sleep(seconds)) != nil, !Task.isCancelled, let self else { return }
            action(self)
        }
    }

    // MARK: Rendering

    /// The slides to keep prepared, most urgent first: at most 4.
    private var window: [Int] {
        guard let slideCount else { return [] }
        switch phase {
        case .unstarted: return isPreloading ? Array(1...min(2, slideCount)) : []
        case .finished, .stopped: return []
        case .playing:
            func ahead(_ steps: Int) -> Int { loops ? (wanted - 1 + steps) % slideCount + 1 : wanted + steps }
            var slides: [Int] = []
            for slide in [wanted, ahead(1), wanted - 1, ahead(2)]
            where slide >= 1 && slide <= slideCount && !slides.contains(slide) { slides.append(slide) }
            return slides
        }
    }

    private func renderNext() {
        guard renderTask == nil, phase != .stopped, let slideCount else { return }
        let size = outputSize
        if let slide = window.first(where: { pages[$0]?.size != size }) {
            render(slide, size: size) { $0.rendered(slide, size: size, $1) }
            return
        }
        // Thumbnails wait until the stage has what it needs; the newest request first.
        while let request = thumbnails.popLast() {
            guard request.slide >= 1, request.slide <= slideCount else { request.reply.resume(returning: nil); continue }
            currentThumbnail = request
            render(request.slide, size: request.size) { player, result in
                player.currentThumbnail = nil
                request.reply.resume(returning: try? result.get())
                player.renderNext()
            }
            return
        }
    }

    private func render(_ slide: Int, size: PixelSize,
                        then: @escaping @MainActor (PagedPlayer, Result<CGImage, PlayerError>) -> Void) {
        renderTask = Task { [weak self, source] in
            let began = ContinuousClock.now
            let result: Result<CGImage, PlayerError>
            do throws(PlayerError) { result = .success(try await source.render(slide, fitting: size)) } catch { result = .failure(error) }
            guard let self, phase != .stopped else { return }
            renderTask = nil
            log("rendered in \(ContinuousClock.now - began)", slide: slide)
            // The renderer is alive but was busy with another slide or a thumbnail. The awaited slide is next and gets
            // its full time, once: the restart cannot repeat without a new press. If this was that slide, showing it
            // ends the deadline.
            if deadline != nil { startDeadline() }
            then(self, result)
        }
    }

    private func rendered(_ slide: Int, size: PixelSize, _ result: Result<CGImage, PlayerError>) {
        if window.contains(slide) {
            switch result {
            case .success(let image):
                pages[slide] = Page(image: image, size: size)
                if slide == shown {
                    pageView.show(image)
                    decoration?.layout(imageRect: pageView.imageRect)
                }
            case .failure(let error):
                PlayerLog.logger.error("\(self.kind, privacy: .public) slide \(slide) unreadable: \(error.reason, privacy: .public)")
                // A picture of the old size is better than black.
                let old = pages[slide]?.image
                pages[slide] = Page(image: old, size: size, error: old == nil ? error : nil)
            }
        }
        if phase == .playing, shown != wanted, pages[wanted] != nil { return showWanted() }
        settlePreload()
        renderNext()
    }

    private func rejectThumbnails() {
        let requests = thumbnails + [currentThumbnail].compactMap(\.self)
        thumbnails = []
        currentThumbnail = nil
        for request in requests { request.reply.resume(returning: nil) }
    }

    /// Stands for a black slide in `currentFrame()`; it fills any size once scaled.
    private static let blackPixel = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()

    private func log(_ message: String, slide: Int? = nil) {
        PlayerLog.logger.info("\(self.kind, privacy: .public) \(message, privacy: .public) slide \(slide ?? 0)")
    }
}
