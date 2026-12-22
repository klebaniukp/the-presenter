import AppKit
import Foundation
import PresenterCore
import Testing
@testable import PresenterPlayers

// MARK: Helpers

/// Slide n is a solid colour that encodes n, so a rendered bitmap tells which slide it shows.
/// While held, a render stays unanswered until it is released, whatever happens to its task: a hung decoder.
private final class FakeSource: PageSource, @unchecked Sendable {
    private let lock = NSLock()
    private var _held = false
    private var _opens = 0
    private var _renders: [Int] = []
    private var _finished = 0
    private var _ranOnMain = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    let count: Int
    let openError: PlayerError?
    let bad: Set<Int>
    let picture: @Sendable (Int, PixelSize) -> CGImage?

    init(count: Int, openError: PlayerError? = nil, bad: Set<Int> = [], held: Bool = false,
         picture: @escaping @Sendable (Int, PixelSize) -> CGImage? = {
             TestImages.solid(FakeSource.colour($0), width: min($1.width, 16), height: min($1.height, 9))
         }) {
        self.count = count
        self.openError = openError
        self.bad = bad
        self.picture = picture
        _held = held
    }

    static func colour(_ slide: Int) -> Pixel { Pixel(red: UInt8(slide * 5), green: 200, blue: 100) }

    var opens: Int { lock.withLock { _opens } }
    var renders: [Int] { lock.withLock { _renders } }
    var ranOnMain: Bool { lock.withLock { _ranOnMain } }
    /// Renders and opens that have begun and not returned.
    var unanswered: Int { lock.withLock { _opens + _renders.count - _finished } }

    var isHolding: Bool { lock.withLock { !waiting.isEmpty } }

    func hold() { lock.withLock { _held = true } }

    /// Answers what waits now; later calls still wait.
    func releaseOne() { lock.withLock { waiting.isEmpty ? nil : waiting.removeFirst() }?.resume() }

    func release() {
        let all = lock.withLock { _held = false; defer { waiting = [] }; return waiting }
        for one in all { one.resume() }
    }

    private func pass() async {
        await withCheckedContinuation { continuation in
            let mustWait = lock.withLock { if _held { waiting.append(continuation) }; return _held }
            if !mustWait { continuation.resume() }
        }
    }

    private func noteThread() { let main = pthread_main_np() != 0; lock.withLock { _ranOnMain = _ranOnMain || main } }

    func open() async throws(PlayerError) -> Int {
        noteThread()
        lock.withLock { _opens += 1 }
        await pass()
        lock.withLock { _finished += 1 }
        if let openError { throw openError }
        return count
    }

    func render(_ page: Int, fitting: PixelSize) async throws(PlayerError) -> CGImage {
        noteThread()
        lock.withLock { _renders.append(page) }
        await pass()
        lock.withLock { _finished += 1 }
        guard !bad.contains(page), let image = picture(page, fitting) else { throw .unreadable }
        return image
    }

    func notes(for page: Int) async -> String? { page == 1 ? "first notes" : nil }
}

/// Time that passes only when a test says so.
private final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var sleepers: [Int: (seconds: Double, due: Double, continuation: CheckedContinuation<Void, any Error>)] = [:]
    private var _now = 0.0
    private var cancelled: Set<Int> = []
    private var nextID = 0

    var now: Double { lock.withLock { _now } }
    var pending: [Double] { lock.withLock { sleepers.values.map(\.seconds).sorted() } }

    func sleep(_ seconds: Double) async throws {
        let id = lock.withLock { nextID += 1; return nextID }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let isCancelled = lock.withLock {
                    if cancelled.contains(id) { return true }
                    sleepers[id] = (seconds, _now + seconds, continuation)
                    return false
                }
                if isCancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            lock.withLock { cancelled.insert(id); return sleepers.removeValue(forKey: id) }?
                .continuation.resume(throwing: CancellationError())
        }
    }

    /// Ends every running sleep of this length.
    func fire(_ seconds: Double) { wake { length, _ in length == seconds } }

    /// Lets time pass and ends the sleeps that are over by then.
    func advance(_ seconds: Double) {
        let now = lock.withLock { _now += seconds; return _now }
        wake { _, due in due <= now }
    }

    private func wake(_ isOver: (_ seconds: Double, _ due: Double) -> Bool) {
        let over = lock.withLock {
            let ids = sleepers.filter { isOver($0.value.seconds, $0.value.due) }.keys
            return ids.compactMap { sleepers.removeValue(forKey: $0) }
        }
        for sleeper in over { sleeper.continuation.resume() }
    }
}

@MainActor private final class Decoration: PageDecoration {
    var calls: [String] = []
    var rect = CGRect.zero
    func show(page: Int, on layer: CALayer, imageRect: CGRect) { calls.append("show \(page)"); rect = imageRect }
    func layout(imageRect: CGRect) { rect = imageRect }
    func setMuted(_ muted: Bool) { calls.append("muted \(muted)") }
    func stop() { calls.append("stop") }
}

/// A player with everything a test needs around it.
@MainActor private final class Stage {
    let source: FakeSource
    let clock = ManualClock()
    let player: PagedPlayer
    var events: [String] = []

    init(_ source: FakeSource, options: PagedOptions = .init(), decoration: (any PageDecoration)? = nil,
         outputSize: CGSize = CGSize(width: 160, height: 90)) {
        self.source = source
        player = PagedPlayer(source: source, outputSize: outputSize, options: options, decoration: decoration,
                             sleep: { [clock] in try await clock.sleep($0) })
        player.view.setFrameSize(NSSize(width: 160, height: 90))
    }

    func start(at slide: Int = 1, loops: Bool = false) {
        player.start(at: slide, loops: loops) { [unowned self] in events.append(Self.text($0)) }
    }

    /// Starts and waits until the slide is up and its neighbours are prepared.
    func started(at slide: Int = 1, loops: Bool = false) async throws {
        start(at: slide, loops: loops)
        try await until("started") { !self.events.isEmpty }
        try await idle()
        events = []
    }

    /// Nothing is being opened or rendered, and the player has taken every answer in.
    func idle() async throws {
        // `isBusy` settles it while the player runs; the extra rounds let an answer that comes after `stop` arrive.
        var quiet = 0
        try await until("idle") {
            quiet = self.source.unanswered == 0 && !self.player.isBusy ? quiet + 1 : 0
            return quiet > 5
        }
    }

    /// The slide the view's layer draws, read from a bitmap; 0 for black.
    var slideOnView: Int? {
        guard let layer = player.view.layer, let pixels = PixelReader(layer: layer) else { return nil }
        let pixel = pixels[80, 45]
        if pixel == .black { return 0 }
        return pixel.isClose(to: FakeSource.colour(Int((Double(pixel.red) / 5).rounded())), tolerance: 2)
            ? Int((Double(pixel.red) / 5).rounded()) : nil
    }

    static func text(_ event: PlayerEvent) -> String {
        func text(_ position: Position) -> String { "\(position.slide)/\(position.count ?? 0)\(position.isAtEnd ? " end" : "")" }
        return switch event {
        case .started(let position): "started \(text(position))"
        case .positionChanged(let position): "at \(text(position))"
        case .ended: "ended"
        case .failed(let reason): "failed: \(reason)"
        }
    }
}

private struct TimedOut: Error { let what: String }

@MainActor private func until(_ what: String, _ condition: () -> Bool) async throws {
    let limit = ContinuousClock.now + .seconds(10)
    while !condition() {
        guard ContinuousClock.now < limit else { throw TimedOut(what: what) }
        try await Task.sleep(for: .milliseconds(1))
    }
}

private enum Command: String, CaseIterable, CustomStringConvertible {
    case next, previous, goToFirst, goToSecond, goToLast, goToBelow, goToAbove
    var description: String { rawValue }

    @MainActor func send(to player: PagedPlayer, count: Int) {
        switch self {
        case .next: player.next()
        case .previous: player.previous()
        case .goToFirst: player.goTo(slide: 1)
        case .goToSecond: player.goTo(slide: 2)
        case .goToLast: player.goTo(slide: count)
        case .goToBelow: player.goTo(slide: 0)
        case .goToAbove: player.goTo(slide: 99)
        }
    }
}

private struct Row: CustomTestStringConvertible, Sendable {
    let command: Command, start: Int, count: Int, loops: Bool, expected: String
    var testDescription: String { "\(command) at \(start) of \(count)\(loops ? ", loops" : "")" }
}

/// Columns: first, middle and last of three slides, then a single slide.
private let commandTable: [Row] = [
    (Command.next, false, ["at 2/3", "at 3/3 end", "ended", "ended"]),
    (.next, true, ["at 2/3", "at 3/3", "at 1/3", "at 1/1"]),
    (.previous, false, ["at 1/3", "at 1/3", "at 2/3", "at 1/1 end"]),
    (.previous, true, ["at 1/3", "at 1/3", "at 2/3", "at 1/1"]),
    (.goToFirst, false, ["at 1/3", "at 1/3", "at 1/3", "at 1/1 end"]),
    (.goToFirst, true, ["at 1/3", "at 1/3", "at 1/3", "at 1/1"]),
    (.goToSecond, false, ["at 2/3", "at 2/3", "at 2/3", "at 1/1 end"]),
    (.goToSecond, true, ["at 2/3", "at 2/3", "at 2/3", "at 1/1"]),
    (.goToLast, false, ["at 3/3 end", "at 3/3 end", "at 3/3 end", "at 1/1 end"]),
    (.goToLast, true, ["at 3/3", "at 3/3", "at 3/3", "at 1/1"]),
    (.goToBelow, false, ["at 1/3", "at 1/3", "at 1/3", "at 1/1 end"]),
    (.goToBelow, true, ["at 1/3", "at 1/3", "at 1/3", "at 1/1"]),
    (.goToAbove, false, ["at 3/3 end", "at 3/3 end", "at 3/3 end", "at 1/1 end"]),
    (.goToAbove, true, ["at 3/3", "at 3/3", "at 3/3", "at 1/1"]),
].flatMap { command, loops, expected in
    zip([(1, 3), (2, 3), (3, 3), (1, 1)], expected).map { Row(command: command, start: $0.0, count: $0.1, loops: loops, expected: $1) }
}

// MARK: Tests

@MainActor @Suite(.timeLimit(.minutes(1))) struct PagedPlayerTests {
    // MARK: Commands and events

    @Test(arguments: commandTable) fileprivate func command(row: Row) async throws {
        let stage = Stage(FakeSource(count: row.count))
        try await stage.started(at: row.start, loops: row.loops)
        row.command.send(to: stage.player, count: row.count)
        try await until("an event") { !stage.events.isEmpty }
        try await stage.idle()
        #expect(stage.events == [row.expected])
        if row.expected == "ended" {
            #expect(stage.slideOnView == row.start) // the last picture stays
        } else {
            #expect(stage.events == stage.player.position.map { [Stage.text(.positionChanged($0))] })
            #expect(stage.slideOnView == stage.player.position?.slide)
        }
    }

    @Test(arguments: [(-3, 1), (0, 1), (2, 2), (9, 3)]) func startClampsTheSlide(asked: Int, shown: Int) async throws {
        let stage = Stage(FakeSource(count: 3))
        #expect(stage.player.position == nil && stage.player.currentFrame() == nil && stage.player.slideCount == nil)
        stage.start(at: asked)
        #expect(stage.events.isEmpty) // returns at once
        try await until("started") { !stage.events.isEmpty }
        #expect(stage.events == ["started \(shown)/3\(shown == 3 ? " end" : "")"])
        #expect(stage.slideOnView == shown)
        #expect(stage.player.slideCount == 3 && stage.player.mediaTime == nil)
        #expect(!stage.source.ranOnMain)
    }

    @Test func nothingFollowsEnded() async throws {
        let stage = Stage(FakeSource(count: 2))
        stage.start()
        stage.player.next() // before `started`: ignored
        try await until("started") { !stage.events.isEmpty }
        try await stage.idle()
        stage.player.next()
        for _ in 1...3 { stage.player.next() }
        for command in Command.allCases { command.send(to: stage.player, count: 2) }
        stage.start()
        stage.player.stop()
        try await stage.idle()
        #expect(stage.events == ["started 1/2", "at 2/2 end", "ended"])
    }

    @Test func nothingFollowsFailed() async throws {
        let stage = Stage(FakeSource(count: 9))
        try await stage.started()
        stage.source.hold()
        stage.player.goTo(slide: 7)
        try await until("the deadline") { stage.clock.pending == [5] }
        stage.clock.fire(5)
        try await until("failed") { !stage.events.isEmpty }
        for command in Command.allCases { command.send(to: stage.player, count: 9) }
        stage.source.release()
        try await stage.idle()
        #expect(stage.events == ["failed: slide not ready in time"])
        #expect(stage.slideOnView == 1)
    }

    /// The show controller answers events with commands, from inside the event.
    @Test func commandsFromInsideAnEventKeepTheOrder() async throws {
        let source = FakeSource(count: 3)
        let stage = Stage(source)
        try await stage.player.preload()
        stage.player.start(at: 1, loops: false) { event in
            stage.events.append(Stage.text(event))
            if stage.events.count < 3 { stage.player.next() }
        }
        try await until("three events") { stage.events.count == 3 }
        try await stage.idle()
        #expect(stage.events == ["started 1/3", "at 2/3", "at 3/3 end"])
    }

    @Test func aPreparedSlideIsShownInsideTheCall() async throws {
        let stage = Stage(FakeSource(count: 5))
        try await stage.started(at: 2)
        stage.player.next()
        #expect(stage.events == ["at 3/5"] && stage.slideOnView == 3)
        stage.player.previous()
        #expect(stage.events == ["at 3/5", "at 2/5"] && stage.slideOnView == 2)
    }

    // MARK: Slow slides

    @Test(arguments: [false, true]) func nextIsIgnoredWhileTheLastSlideIsPending(loops: Bool) async throws {
        let stage = Stage(FakeSource(count: 9))
        try await stage.started(at: 4, loops: loops)
        stage.source.hold()
        stage.player.goTo(slide: 9)
        for _ in 1...5 { stage.player.next() }
        #expect(stage.events.isEmpty && stage.slideOnView == 4 && stage.player.position?.slide == 4)
        stage.source.release()
        try await until("the last slide") { !stage.events.isEmpty }
        try await stage.idle()
        #expect(stage.events == [loops ? "at 9/9" : "at 9/9 end"])
        #expect(stage.slideOnView == 9)
    }

    @Test func mashingNextRendersOnlyWhatIsNeeded() async throws {
        let stage = Stage(FakeSource(count: 40))
        try await stage.started()
        #expect(stage.source.renders == [1, 2, 3])
        stage.source.hold()
        for _ in 1...20 {
            stage.player.next()
            #expect(stage.player.preparedSlides.count <= 4)
        }
        stage.source.release()
        try await until("slide 21") { stage.player.position?.slide == 21 }
        try await stage.idle()
        // Slide 4 was in flight after the first press; then the wanted slide and its neighbours by urgency.
        #expect(stage.source.renders == [1, 2, 3, 4, 21, 22, 20, 23])
        #expect(stage.events == ["at 2/40", "at 3/40", "at 21/40"])
        #expect(stage.slideOnView == 21)
    }

    @Test(arguments: [false, true]) func theCacheHoldsAtMostFourSlides(loops: Bool) async throws {
        let stage = Stage(FakeSource(count: 12))
        try await stage.started(loops: loops)
        for slide in [2, 3, 4, 5, 11, 12, 1, 7, 6, 5] {
            stage.player.goTo(slide: slide)
            #expect(stage.player.preparedSlides.count <= 4)
            try await until("slide \(slide)") {
                #expect(stage.player.preparedSlides.count <= 4)
                return stage.player.position?.slide == slide
            }
            try await stage.idle()
            #expect(stage.player.preparedSlides.count <= 4)
        }
        #expect(stage.player.preparedSlides == [4, 5, 6, 7])
    }

    @Test func goingBackToTheVisibleSlideEndsTheWait() async throws {
        let stage = Stage(FakeSource(count: 9))
        try await stage.started()
        stage.source.hold()
        stage.player.goTo(slide: 8)
        try await until("the deadline") { stage.clock.pending == [5] }
        stage.player.goTo(slide: 1)
        #expect(stage.events == ["at 1/9"])
        try await until("no deadline") { stage.clock.pending.isEmpty }
        stage.source.release()
        try await stage.idle()
        #expect(stage.events == ["at 1/9"])
    }

    @Test func pressingAgainDoesNotExtendTheDeadlineOfAHungRender() async throws {
        let stage = Stage(FakeSource(count: 9))
        try await stage.started()
        stage.source.hold()
        stage.player.goTo(slide: 6)
        try await until("the deadline") { stage.clock.pending == [5] }
        stage.player.next()
        stage.player.next()
        #expect(stage.clock.pending == [5]) // a restarted deadline would not be asleep yet
        stage.clock.fire(5)
        try await until("failed") { !stage.events.isEmpty }
        #expect(stage.events == ["failed: slide not ready in time"])
        stage.source.release()
    }

    @Test func aSlideAskedForDuringASlowRenderGetsItsFullTime() async throws {
        let source = FakeSource(count: 20)
        let stage = Stage(source)
        try await stage.started()
        source.hold()
        stage.player.goTo(slide: 6)
        try await until("slide 6 in work") { source.renders.last == 6 && source.isHolding && stage.clock.pending == [5] }
        stage.player.goTo(slide: 12)
        source.releaseOne()
        try await until("slide 12 in work") { source.renders.last == 12 && stage.clock.pending == [5] }
        #expect(stage.events.isEmpty)
        source.release()
        try await until("slide 12") { !stage.events.isEmpty }
        #expect(stage.events == ["at 12/20"])
        try await until("no deadline") { stage.clock.pending.isEmpty }
    }

    /// What the renderer is busy with when a slide that is not prepared is asked for.
    private enum Busy: CaseIterable { case neighbour, thumbnail }

    /// Shows slide 5 of 30, then asks for slide 4 or 20 while the renderer has just begun something else.
    /// Returns the slide asked for.
    private func ask(_ stage: Stage, whileBusyWith busy: Busy) async throws -> Int {
        try await stage.started(at: 5)
        stage.source.hold()
        let player = stage.player
        let asked: Int
        switch busy {
        case .neighbour: // Next begins slide 8; slide 4 is no longer kept when the second Back asks for it
            player.next()
            try await until("slide 8 in work") { stage.source.renders.last == 8 && stage.source.isHolding }
            player.previous()
            player.previous()
            asked = 4
        case .thumbnail: // several wait: only the one in work may go first
            for slide in 10...12 { Task { await player.image(for: slide, maxPixelSize: 8) } }
            try await until("a thumbnail in work") { stage.source.renders.count == 5 && stage.source.isHolding }
            player.goTo(slide: 20)
            asked = 20
        }
        stage.events = []
        try await until("the deadline") { stage.clock.pending == [5] }
        return asked
    }

    /// The other render ends; waits until the asked slide is in work and a deadline runs.
    private func finishOther(_ stage: Stage, thenRenders asked: Int) async throws {
        stage.source.releaseOne()
        try await until("slide \(asked) in work") {
            stage.source.renders.last == asked && stage.source.isHolding && stage.clock.pending == [5]
        }
    }

    /// Lets time pass; if that ends the deadline, waits for what follows.
    private func pass(_ seconds: Double, _ stage: Stage) async throws {
        stage.clock.advance(seconds)
        try await until("time to pass") { !stage.clock.pending.isEmpty || !stage.events.isEmpty }
    }

    /// 3 s for the other render and 3 s for the slide: each is in time, the sum is not.
    @Test(arguments: Busy.allCases) private func aSlideIsNotChargedForAnotherRender(busy: Busy) async throws {
        let stage = Stage(FakeSource(count: 30))
        let asked = try await ask(stage, whileBusyWith: busy)
        try await pass(3, stage)
        try await finishOther(stage, thenRenders: asked)
        try await pass(3, stage)
        #expect(stage.events.isEmpty)
        stage.source.release()
        try await until("an event") { !stage.events.isEmpty }
        try await stage.idle()
        #expect(stage.events == ["at \(asked)/30"])
        #expect(stage.slideOnView == asked)
        try await until("no deadline") { stage.clock.pending.isEmpty }
    }

    @Test(arguments: Busy.allCases) private func aHungSlideFailsWithinTenSecondsOfThePress(busy: Busy) async throws {
        let stage = Stage(FakeSource(count: 30))
        let asked = try await ask(stage, whileBusyWith: busy)
        try await pass(4.75, stage)
        try await finishOther(stage, thenRenders: asked)
        try await pass(4.75, stage)
        #expect(stage.events.isEmpty)
        try await pass(0.25, stage)
        #expect(stage.events == ["failed: slide not ready in time"])
        #expect(stage.clock.now == 9.75)
        stage.source.release()
        try await stage.idle()
        #expect(stage.events == ["failed: slide not ready in time"])
    }

    @Test(arguments: Busy.allCases) private func aHangInTheOtherRenderFailsAfterFiveSeconds(busy: Busy) async throws {
        let stage = Stage(FakeSource(count: 30))
        _ = try await ask(stage, whileBusyWith: busy)
        try await pass(4.75, stage)
        #expect(stage.events.isEmpty)
        try await pass(0.25, stage)
        #expect(stage.events == ["failed: slide not ready in time"])
        stage.source.release()
        try await stage.idle()
    }

    // MARK: Failures

    @Test func aBadSlideIsBlackAndTheDeckGoesOn() async throws {
        let stage = Stage(FakeSource(count: 4, bad: [2]))
        try await stage.started()
        stage.player.next()
        #expect(stage.events == ["at 2/4"] && stage.slideOnView == 0)
        let still = try #require(stage.player.currentFrame())
        #expect(PixelReader(still)?[0, 0] == .black)
        stage.player.next()
        #expect(stage.events == ["at 2/4", "at 3/4"] && stage.slideOnView == 3)
    }

    @Test func aBadLastSlideStillEndsTheDeck() async throws {
        let stage = Stage(FakeSource(count: 2, bad: [2]))
        try await stage.started()
        stage.player.next()
        stage.player.next()
        #expect(stage.events == ["at 2/2 end", "ended"])
    }

    @Test(arguments: [false, true]) func aBadStartSlideFails(preloaded: Bool) async throws {
        let stage = Stage(FakeSource(count: 3, bad: [1]))
        if preloaded { await #expect(throws: PlayerError.unreadable) { try await stage.player.preload() } }
        stage.start()
        try await until("an event") { !stage.events.isEmpty }
        try await stage.idle()
        #expect(stage.events == ["failed: file cannot be read"])
        #expect(stage.player.position == nil)
    }

    @Test func aBadStartSlideIsBlackWhenTolerated() async throws {
        let stage = Stage(FakeSource(count: 3, bad: [1]), options: PagedOptions(toleratesBadStartSlide: true))
        try await stage.player.preload()
        stage.start()
        #expect(stage.events == ["started 1/3"] && stage.slideOnView == 0)
    }

    @Test(arguments: [
        (FakeSource(count: 3, openError: .passwordProtected), PlayerError.passwordProtected),
        (FakeSource(count: 0), .empty),
    ]) fileprivate func aFileThatCannotBeOpenedFails(source: FakeSource, error: PlayerError) async throws {
        let stage = Stage(source)
        stage.start()
        try await until("failed") { !stage.events.isEmpty }
        #expect(stage.events == ["failed: \(error.reason)"])
        #expect(await stage.player.image(for: 1, maxPixelSize: 10) == nil)
        #expect(await stage.player.notes(for: 1) == nil)

        let preloaded = Stage(source)
        await #expect(throws: error) { try await preloaded.player.preload() }
        preloaded.start()
        #expect(preloaded.events == ["failed: \(error.reason)"])
        #expect(source.renders.isEmpty)
    }

    // MARK: Stop

    private enum Moment: String, CaseIterable { case idle, opening, preloading, ready, starting, playing, pending, ended, failed }

    @Test(arguments: Moment.allCases) private func stopIsSilentAndIdempotent(moment: Moment) async throws {
        let stage = Stage(FakeSource(count: 9))
        let player = stage.player
        switch moment {
        case .idle: break
        case .opening:
            stage.source.hold()
            stage.start()
            try await until("opening") { stage.source.opens == 1 }
        case .preloading:
            stage.source.hold()
            Task { try? await player.preload() }
            try await until("opening") { stage.source.isHolding }
            stage.source.releaseOne()
            try await until("rendering") { !stage.source.renders.isEmpty }
        case .ready: try await player.preload()
        case .starting:
            try await player.preload()
            stage.source.hold()
            stage.start(at: 6)
        case .playing: try await stage.started()
        case .pending, .failed:
            try await stage.started()
            stage.source.hold()
            player.goTo(slide: 6)
            if moment == .failed {
                try await until("the deadline") { stage.clock.pending == [5] }
                stage.clock.fire(5)
                try await until("failed") { !stage.events.isEmpty }
            }
        case .ended:
            try await stage.started(at: 9)
            player.next()
        }
        let frame = player.currentFrame()
        stage.events = []
        player.stop()
        player.stop()
        for command in Command.allCases { command.send(to: player, count: 9) }
        stage.start()
        stage.source.release()
        try await stage.idle()
        try await until("no timers") { stage.clock.pending.isEmpty }
        #expect(stage.events.isEmpty)
        #expect(player.preparedSlides.isEmpty)
        #expect(player.currentFrame() === frame) // the view keeps its last picture
        await #expect(throws: PlayerError.stopped) { try await player.preload() }
        #expect(await player.image(for: 1, maxPixelSize: 10) == nil)
        #expect(await player.notes(for: 1) == nil)
    }

    @Test func stopReleasesEveryoneWhoWaits() async throws {
        for held in ["open", "render"] {
            let stage = Stage(FakeSource(count: 3))
            let player = stage.player
            if held == "open" { stage.source.hold() } else { #expect(await player.notes(for: 1) == "first notes"); stage.source.hold() }
            let preload = Task { () -> PlayerError? in
                do throws(PlayerError) { try await player.preload(); return nil } catch { return error }
            }
            let thumbnails = (1...3).map { slide in Task { await player.image(for: slide, maxPixelSize: 10) } }
            let notes = Task { await player.notes(for: 2) }
            try await until("the hang") { stage.source.unanswered == 1 }
            _ = await Task { }.value
            player.stop()
            #expect(await preload.value == .stopped)
            for thumbnail in thumbnails { #expect(await thumbnail.value == nil) }
            #expect(await notes.value == nil)
            stage.source.release()
            try await stage.idle()
        }
    }

    // MARK: Preload

    @Test func preloadPreparesTwoSlidesAndStartIsImmediate() async throws {
        let stage = Stage(FakeSource(count: 9))
        async let first: Void = stage.player.preload()
        async let second: Void = stage.player.preload()
        _ = try await (first, second)
        #expect(stage.player.preparedSlides == [1, 2] && stage.source.renders == [1, 2] && stage.source.opens == 1)
        #expect(stage.events.isEmpty && stage.player.currentFrame() == nil)
        stage.start()
        #expect(stage.events == ["started 1/9"] && stage.slideOnView == 1)
        try await stage.idle()
        #expect(stage.source.renders == [1, 2, 3] && stage.source.opens == 1)
    }

    @Test func startDuringPreloadOpensTheSourceOnce() async throws {
        let stage = Stage(FakeSource(count: 9, held: true))
        let player = stage.player
        let preload = Task { try await player.preload() }
        try await until("opening") { stage.source.opens == 1 }
        stage.start(at: 5)
        #expect(stage.events.isEmpty)
        stage.source.release()
        try await until("started") { !stage.events.isEmpty }
        try await preload.value // ends, although slides 1 and 2 are never prepared
        try await stage.idle()
        #expect(stage.events == ["started 5/9"])
        #expect(stage.source.opens == 1)
        #expect(stage.source.renders == [5, 6, 4, 7])
    }

    // MARK: Loop

    @Test func aLoopAdvancesByItselfAndWraps() async throws {
        let stage = Stage(FakeSource(count: 3))
        try await stage.started(loops: true)
        for expected in ["at 2/3", "at 3/3", "at 1/3", "at 2/3"] {
            try await until("the timer") { stage.clock.pending == [10] }
            stage.events = []
            stage.clock.fire(10)
            try await until("an advance") { !stage.events.isEmpty }
            try await stage.idle()
            #expect(stage.events == [expected])
        }
        stage.player.stop()
        try await until("no timer") { stage.clock.pending.isEmpty }
    }

    @Test(arguments: [(3, false, 10.0), (1, true, 10), (3, true, nil), (3, true, 0)] as [(Int, Bool, Double?)])
    func noAutoAdvance(count: Int, loops: Bool, seconds: Double?) async throws {
        let stage = Stage(FakeSource(count: count), options: PagedOptions(loopSlideSeconds: seconds))
        try await stage.started(loops: loops)
        #expect(stage.clock.pending.isEmpty)
    }

    // MARK: Picture

    @Test func resizeKeepsTheOldPictureUntilTheNewOneIsReady() async throws {
        let source = FakeSource(count: 5, picture: { TestImages.solid(FakeSource.colour($0), width: $1.width, height: $1.height) })
        let stage = Stage(source)
        try await stage.started(at: 2)
        source.hold()
        stage.player.setOutputPixelSize(CGSize(width: 320, height: 180))
        try await until("a new render") { source.renders.count == 5 }
        #expect(stage.player.currentFrame()?.width == 160 && stage.slideOnView == 2)
        stage.player.next() // the old size is good enough to move on
        #expect(stage.events == ["at 3/5"] && stage.slideOnView == 3)
        #expect(stage.player.currentFrame()?.width == 160)
        source.release()
        try await until("the new picture") { stage.player.currentFrame()?.width == 320 }
        try await stage.idle()
        #expect(stage.events == ["at 3/5"] && stage.slideOnView == 3) // a new size is not a move
        let renders = source.renders.count
        stage.player.setOutputPixelSize(CGSize(width: 320, height: 180))
        try await stage.idle()
        #expect(source.renders.count == renders)
    }

    @Test(arguments: [
        (CGSize(width: 100, height: 200), CGRect(x: 75, y: 0, width: 50, height: 100)), // narrower than the view
        (CGSize(width: 400, height: 100), CGRect(x: 0, y: 25, width: 200, height: 50)), // wider
        (CGSize(width: 200, height: 100), CGRect(x: 0, y: 0, width: 200, height: 100)),
        (CGSize(width: 20, height: 10), CGRect(x: 0, y: 0, width: 200, height: 100)), // smaller: scaled up
    ]) func thePictureIsAspectFitOnBlack(picture: CGSize, expected: CGRect) async throws {
        let stage = Stage(FakeSource(count: 1, picture: { _, _ in
            TestImages.fourColours(width: Int(picture.width), height: Int(picture.height))
        }))
        try await stage.started()
        stage.player.view.setFrameSize(NSSize(width: 200, height: 100))
        let layer = try #require(stage.player.view.layer)
        let pixels = try #require(PixelReader(layer: layer))
        #expect(pixels.width == 200 && pixels.height == 100)
        let left = Int(expected.minX), right = Int(expected.maxX) - 1, top = Int(expected.minY), bottom = Int(expected.maxY) - 1
        #expect(pixels[left + 2, top + 2].isClose(to: .red))
        #expect(pixels[right - 2, top + 2].isClose(to: .green))
        #expect(pixels[left + 2, bottom - 2].isClose(to: .blue))
        #expect(pixels[right - 2, bottom - 2].isClose(to: .white))
        if left > 0 { #expect(pixels[left - 2, 50] == .black && pixels[right + 2, 50] == .black) }
        if top > 0 { #expect(pixels[100, top - 2] == .black && pixels[100, bottom + 2] == .black) }
    }

    @Test func pixelSizesAreClamped() {
        #expect(PixelSize(CGSize(width: 1920, height: 1080)) == PixelSize(width: 1920, height: 1080))
        #expect(PixelSize(CGSize(width: 0, height: -5)) == PixelSize(width: 1, height: 1))
        #expect(PixelSize(CGSize(width: CGFloat.nan, height: .infinity)) == PixelSize(width: 1, height: 4096))
        #expect(PixelSize(width: 0, height: 9000) == PixelSize(width: 1, height: 4096))
    }

    // MARK: Notes, thumbnails, decoration

    @Test func notesAndThumbnails() async throws {
        let stage = Stage(FakeSource(count: 9, bad: [3]))
        #expect(await stage.player.notes(for: 1) == "first notes") // opens the file by itself
        #expect(await stage.player.notes(for: 2) == nil)
        #expect(await stage.player.notes(for: 0) == nil)
        #expect(stage.source.renders.isEmpty)
        #expect(await stage.player.image(for: 8, maxPixelSize: 8)?.width == 8)
        for slide in [0, 3, 10] { #expect(await stage.player.image(for: slide, maxPixelSize: 8) == nil) }
        #expect(stage.source.opens == 1 && stage.player.preparedSlides.isEmpty)
    }

    @Test func thumbnailsWaitForTheStage() async throws {
        let stage = Stage(FakeSource(count: 30))
        try await stage.started()
        stage.source.hold()
        let player = stage.player
        let thumbnails = (20...25).map { slide in Task { await player.image(for: slide, maxPixelSize: 8) } }
        try await until("a thumbnail in work") { stage.source.renders.count == 4 }
        player.goTo(slide: 10)
        stage.source.release()
        for thumbnail in thumbnails { #expect(await thumbnail.value != nil) }
        #expect(Array(stage.source.renders[4...7]) == [10, 11, 9, 12])
    }

    @Test func theDecorationFollowsThePage() async throws {
        let decoration = Decoration()
        let stage = Stage(FakeSource(count: 3), decoration: decoration)
        try await stage.started()
        #expect(decoration.rect == CGRect(x: 0, y: 0, width: 160, height: 90))
        stage.player.view.setFrameSize(NSSize(width: 160, height: 180))
        #expect(decoration.rect == CGRect(x: 0, y: 45, width: 160, height: 90))
        stage.player.isMuted = true
        stage.player.next()
        stage.player.goTo(slide: 2)
        stage.player.stop()
        stage.player.stop()
        #expect(decoration.calls == ["show 1", "muted true", "show 2", "stop"])
    }
}
