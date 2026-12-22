import AppKit
import AVFoundation
import Foundation
import Metal
import PresenterCore
import QuartzCore
import Testing
@testable import PresenterPlayers

// MARK: Helpers

/// A muted player that keeps what it reports.
@MainActor private final class Screen {
    let player: VideoPlayer
    var events: [String] = []
    /// What `currentFrame()` showed when each event arrived.
    var frames: [Int?] = []

    convenience init(_ url: URL) { self.init(VideoPlayer(url: url)) }

    init(_ player: VideoPlayer) {
        self.player = player
        player.isMuted = true
    }

    func start(at slide: Int = 1, loops: Bool = false) {
        player.start(at: slide, loops: loops) { [unowned self] in
            events.append(Self.text($0))
            frames.append(frame)
        }
    }

    var frame: Int? { player.currentFrame().flatMap(TestMovie.frame) }

    func until(_ what: String, _ condition: () -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(8)
        while !condition() {
            guard ContinuousClock.now < limit else { throw TimedOut(what: what, events: events) }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    func untilStarted() async throws { try await until("started") { !events.isEmpty } }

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

/// What Core Animation really draws in the middle of a view's layer; bitmaps of a layer leave videos out.
@MainActor private final class Camera {
    private let renderer: CARenderer
    private let texture: any MTLTexture
    private let queue: any MTLCommandQueue

    /// Nil on a machine without Metal.
    init?(_ view: NSView) {
        let size = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 64, height: 64, mipmapped: false)
        size.usage = [.renderTarget, .shaderRead]
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let texture = device.makeTexture(descriptor: size) else { return nil }
        (self.queue, self.texture) = (queue, texture)
        renderer = CARenderer(mtlTexture: texture, options: [kCARendererMetalCommandQueue: queue])
        view.setFrameSize(NSSize(width: 64, height: 64))
        renderer.layer = view.layer
        renderer.bounds = CGRect(x: 0, y: 0, width: 64, height: 64)
        CATransaction.flush()
    }

    var frame: Int? {
        CATransaction.flush() // opening the curtain would go to the screen together with what the player just changed
        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
        let commands = queue.makeCommandBuffer()
        commands?.commit()
        commands?.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: 4)
        texture.getBytes(&bytes, bytesPerRow: 64 * 4, from: MTLRegionMake2D(32, 32, 1, 1), mipmapLevel: 0)
        return TestMovie.frame(of: Pixel(red: bytes[2], green: bytes[1], blue: bytes[0]))
    }
}

private struct TimedOut: Error { let what: String; let events: [String] }

private enum BadFile: String, CaseIterable { case missing, garbage, empty, truncated, audioOnly }

@MainActor private func withMovies(_ body: (TestMovie) async throws -> Void) async throws {
    let movies = try TestMovie()
    defer { movies.remove() }
    try await body(movies)
}

/// Gives anything that is still on its way time to arrive: a second player opens the same file, starts and ends.
@MainActor private func playThrough(_ url: URL) async throws {
    let other = Screen(url)
    other.start()
    try await other.until("the other player ended") { other.events.last == "ended" }
    other.player.stop()
}

@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct VideoPlayerTests {
    // MARK: Once

    @Test func startsOnceWithARealFirstFrameAndEndsOnceOnTheLast() async throws {
        try await withMovies { movies in
            let screen = Screen(try await movies.counting(frames: 12))
            #expect(screen.player.currentFrame() == nil)
            #expect(screen.player.slideCount == nil)
            #expect(screen.player.mediaTime == nil)
            screen.start(at: 7)
            #expect(screen.events.isEmpty)
            try await screen.untilStarted()
            #expect(screen.events == ["started 1/1 end"])
            #expect(screen.frames == [0])
            #expect(screen.player.slideCount == 1)
            #expect(abs((screen.player.mediaTime?.duration ?? 0) - 0.4) < 0.01)
            #expect(await screen.player.notes(for: 1) == nil)

            try await screen.until("ended") { screen.events.count > 1 }
            #expect(screen.events == ["started 1/1 end", "ended"])
            #expect(screen.frames.last == 11)
            #expect(abs((screen.player.mediaTime?.elapsed ?? 0) - 0.4) < 0.05)

            // Nothing follows `ended`, and the last frame stays, after `stop` too.
            screen.player.next()
            screen.player.previous()
            screen.player.goTo(slide: 1)
            try await playThrough(try await movies.counting(frames: 3))
            #expect(screen.events.count == 2)
            #expect(screen.frame == 11)
            screen.player.stop()
            #expect(screen.frame == 11)
        }
    }

    @Test func nextLeavesTheVideo() async throws {
        try await withMovies { movies in
            let url = try await movies.counting(frames: 20)
            let screen = Screen(url)
            screen.start()
            try await screen.untilStarted()
            screen.player.next()
            screen.player.next()
            #expect(screen.events == ["started 1/1 end", "ended"])
            #expect(screen.player.player.rate == 0)
            try await playThrough(url)
            #expect(screen.events.count == 2)
        }
    }

    @Test func previousAndGoToReplayFromTheStart() async throws {
        try await withMovies { movies in
            let screen = Screen(try await movies.counting(frames: 24))
            screen.start()
            let commands: [(VideoPlayer) -> Void] = [{ $0.previous() }, { $0.goTo(slide: 9) }]
            for (index, command) in commands.enumerated() {
                try await screen.until("the middle") { (screen.frame ?? 0) >= 10 }
                command(screen.player)
                command(screen.player) // answered together with the first
                screen.player.next() // ignored: the beginning is not back yet
                try await screen.until("the answer") { screen.events.count > index + 1 }
                #expect(screen.frames.last == 0)
            }
            try await screen.until("ended") { screen.events.last == "ended" }
            #expect(screen.events == ["started 1/1 end", "at 1/1 end", "at 1/1 end", "ended"])
            #expect(screen.frame == 23)
        }
    }

    @Test func aRestartThatTakesTooLongFails() async throws {
        try await withMovies { movies in
            let screen = Screen(try await movies.counting(frames: 24))
            screen.start(loops: true)
            try await screen.untilStarted()
            screen.player.frameDeadline = 0.2
            screen.player.previous()
            screen.player.player.removeAllItems() // so the first frame never comes
            try await screen.until("failed") { screen.events.count > 1 }
            #expect(screen.events == ["started 1/1", "failed: slide not ready in time"])
        }
    }

    // MARK: Late first frame

    /// The last clip has sound from its beginning. All of them start at their first picture.
    @Test(arguments: [(0.02, false), (0.1, false), (0.5, false), (0.3, true)], [false, true])
    func aVideoWhosePictureStartsLateStartsWithIt(clip: (lead: Double, sound: Bool), loops: Bool) async throws {
        try await withMovies { movies in
            let screen = Screen(try await movies.counting(frames: 6, lead: clip.lead, sound: clip.sound))
            try await screen.player.preload()
            #expect(screen.player.currentFrame() == nil)
            screen.start(loops: loops)
            try await screen.untilStarted()
            #expect(screen.events == [loops ? "started 1/1" : "started 1/1 end"])
            #expect(screen.frames == [0])
            #expect((screen.player.mediaTime?.elapsed ?? 0) >= clip.lead - 0.001)
            let thumbnail = await screen.player.image(for: 1, maxPixelSize: 32)
            #expect(thumbnail.flatMap(TestMovie.frame) == 0)

            screen.player.previous()
            try await screen.until("the answer") { screen.events.count > 1 }
            #expect(screen.frames.last == 0)
            guard loops else {
                try await screen.until("ended") { screen.events.last == "ended" }
                return #expect(screen.frame == 5)
            }
            for _ in 1...2 {
                try await screen.until("the end of the clip") { (screen.frame ?? 0) >= 4 }
                try await screen.until("the beginning again") { (screen.frame ?? 99) <= 2 }
                // The blank beginning is not part of the loop.
                #expect((screen.player.mediaTime?.elapsed ?? 0) >= clip.lead - 0.001)
            }
            #expect(screen.events == ["started 1/1", "at 1/1"])
            screen.player.stop()
        }
    }

    /// `started` and `positionChanged` may open the curtain, so by then the view itself must draw the first frame.
    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil), arguments: [false, true])
    func theViewDrawsTheFirstFrameWhenThePlayerSaysSo(preloaded: Bool) async throws {
        try await withMovies { movies in
            let url = try await movies.counting(frames: 15, lead: preloaded ? 0.1 : 0, sound: !preloaded) // with sound the layer lags more
            for _ in 1...4 {
                let player = VideoPlayer(url: url)
                player.isMuted = true
                let camera = try #require(Camera(player.view))
                let screen = Screen(player)
                var drawn: [Int?] = []
                if preloaded { try await player.preload() }
                player.start(at: 1, loops: true) { _ in drawn.append(camera.frame) }
                try await screen.until("started") { drawn.count == 1 }
                try await screen.until("a later picture") { (camera.frame ?? 0) >= 2 }
                player.previous()
                // Until the new picture is there the old one stays: never black.
                try await screen.until("the answer") {
                    #expect(camera.frame != nil)
                    #expect(player.currentFrame() != nil)
                    return drawn.count == 2
                }
                #expect(drawn == [0, 0], "\(drawn)")
                player.stop()
            }
        }
    }

    // MARK: Loop

    @Test func theLoopPassesItsLoopPointsWithoutEnding() async throws {
        try await withMovies { movies in
            let screen = Screen(try await movies.counting(frames: 15))
            screen.start(loops: true)
            try await screen.untilStarted()
            #expect(screen.frames == [0])

            var last = 0, changed = ContinuousClock.now
            var inside: [Duration] = [], atLoopPoints: [Duration] = []
            try await screen.until("three loop points") {
                if let frame = screen.frame, frame != last {
                    let now = ContinuousClock.now
                    if frame < last { atLoopPoints.append(now - changed) } else { inside.append(now - changed) }
                    (last, changed) = (frame, now)
                }
                return atLoopPoints.count == 3 && last >= 5
            }
            #expect(screen.events == ["started 1/1"])
            func text(_ gaps: [Duration]) -> String {
                gaps.map { String(format: "%.0f", $0 / .milliseconds(1)) }.joined(separator: ", ")
            }
            print("loop gap: \(text(atLoopPoints)) ms between frames at the loop points; inside the clip at most",
                  text([inside.dropFirst().max() ?? .zero]), "ms (one frame is 33 ms)")

            // Next wraps to the beginning, and the loop goes on.
            screen.player.next()
            try await screen.until("the answer") { screen.events.count > 1 }
            #expect(screen.frames.last == 0)
            try await screen.until("the end of the clip") { (screen.frame ?? 0) >= 12 }
            try await screen.until("the beginning again") { (screen.frame ?? 99) <= 5 }
            #expect(screen.events == ["started 1/1", "at 1/1"])
            screen.player.stop()
        }
    }

    // MARK: Sound

    @Test func muteHoldsBeforeAndDuringPlayback() async throws {
        try await withMovies { movies in
            let screen = Screen(try await movies.counting(frames: 15)) // the clip has no sound track
            #expect(screen.player.isMuted)
            screen.start(loops: true)
            try await screen.untilStarted()
            #expect(screen.player.isMuted && screen.player.player.isMuted)
            screen.player.isMuted = false
            #expect(!screen.player.player.isMuted)
            screen.player.isMuted = true
            #expect(screen.player.player.isMuted)
            try await screen.until("the next round") { (screen.player.mediaTime?.elapsed ?? 0) > 0.3 }
            try await screen.until("the next round") { (screen.player.mediaTime?.elapsed ?? 1) < 0.2 }
            #expect(screen.player.isMuted && screen.player.player.isMuted)
            screen.player.stop()
        }
    }

    // MARK: Failures

    @Test(arguments: BadFile.allCases) private func aBadFileFailsOnce(_ file: BadFile) async throws {
        try await withMovies { movies in
            let url: URL, error: PlayerError
            switch file {
            case .missing: (url, error) = (movies.folder.appendingPathComponent("none.mov"), .fileMissing)
            case .garbage: (url, error) = (try movies.garbage(), .unreadable)
            case .empty:
                (url, error) = (movies.folder.appendingPathComponent("empty.mov"), .unreadable)
                try Data().write(to: url)
            case .truncated: (url, error) = (try movies.truncated(try await movies.counting(frames: 20), share: 0.6), .unreadable)
            case .audioOnly: (url, error) = (try movies.audioOnly(), .empty)
            }
            let screen = Screen(url)
            screen.start(loops: file == .garbage)
            try await screen.untilStarted()
            #expect(screen.events == ["failed: \(error.reason)"])
            #expect(screen.player.currentFrame() == nil)
            #expect(await screen.player.image(for: 1, maxPixelSize: 32) == nil)

            let preloaded = Screen(url)
            await #expect(throws: error) { try await preloaded.player.preload() }
            preloaded.start()
            #expect(preloaded.events == ["failed: \(error.reason)"])
            screen.player.next()
            #expect(screen.events.count == 1)
        }
    }

    /// The index is at the front, so the file opens although its frames are missing.
    @Test(arguments: [false, true]) func aFileCutOffAmongItsFramesFails(loops: Bool) async throws {
        try await withMovies { movies in
            let url = try await movies.counting(frames: 24, layout: .indexFirst)
            let screen = Screen(try movies.truncated(url, share: 0.8))
            screen.start(loops: loops)
            try await screen.until("failed") { screen.events.count > 1 }
            #expect(screen.events == [loops ? "started 1/1" : "started 1/1 end", "failed: file cannot be read"])
            #expect(screen.frames.first == 0)

            let noFrame = Screen(try movies.truncatedBeforeTheFirstFrame(url))
            noFrame.player.frameDeadline = 0.2
            noFrame.start(loops: loops)
            try await noFrame.untilStarted()
            #expect(noFrame.events == ["failed: slide not ready in time"])
            await #expect(throws: PlayerError.tooSlow) { try await noFrame.player.preload() }
        }
    }

    @Test func aMovieThatOnlyPointsAtAnotherFileIsRefusedAtOnce() async throws {
        try await withMovies { movies in
            let url = try await movies.reference(to: try await movies.counting(frames: 15))
            // Left to its defaults, AVFoundation plays it.
            let asset = AVURLAsset(url: url)
            let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
            #expect(try await asset.load(.isPlayable))
            #expect(try await !track.load(.isSelfContained))
            _ = try await AVAssetImageGenerator(asset: asset).image(at: .zero)

            let screen = Screen(url)
            #expect(await screen.player.image(for: 1, maxPixelSize: 32) == nil)
            screen.player.frameDeadline = 60 // waiting for a frame would run into the test's own limit
            screen.start()
            try await screen.untilStarted()
            #expect(screen.events == ["failed: video is only a link to another file"])
        }
    }

    @Test(arguments: [false, true]) func aFragmentedFilePlays(loops: Bool) async throws {
        try await withMovies { movies in
            let url = try await movies.counting(frames: 15, layout: .fragmentedMP4)
            #expect(try Data(contentsOf: url).range(of: Data("moof".utf8)) != nil)
            let screen = Screen(url)
            screen.start(loops: loops)
            try await screen.untilStarted()
            #expect(screen.frames == [0])
            if loops {
                try await screen.until("the end of the clip") { (screen.frame ?? 0) >= 12 }
                try await screen.until("the beginning again") { (screen.frame ?? 99) <= 5 }
                #expect(screen.events == ["started 1/1"])
            } else {
                try await screen.until("ended") { screen.events.last == "ended" }
                #expect(screen.frame == 14)
            }
            screen.player.stop()
        }
    }

    // MARK: Preload and stop

    @Test func aPreloadedVideoStartsInsideTheCall() async throws {
        try await withMovies { movies in
            let url = try await movies.counting(frames: 15)
            let screen = Screen(url)
            async let second: Void = screen.player.preload()
            try await screen.player.preload()
            try await second
            #expect(screen.player.currentFrame() == nil)
            screen.start()
            #expect(screen.events == ["started 1/1 end"])
            #expect(screen.frames == [0])
            screen.player.stop()

            // Preloading does not know yet that the item will loop.
            let looping = Screen(url)
            try await looping.player.preload()
            looping.start(loops: true)
            try await looping.untilStarted()
            try await looping.until("the end of the clip") { (looping.frame ?? 0) >= 12 }
            try await looping.until("the beginning again") { (looping.frame ?? 99) <= 5 }
            #expect(looping.events == ["started 1/1"])
            looping.player.stop()
        }
    }

    @Test func aLatePreloadIsHarmless() async throws {
        try await withMovies { movies in
            let url = try await movies.counting(frames: 20)
            let screen = Screen(url)
            screen.start()
            try await screen.player.preload()
            #expect(screen.events == ["started 1/1 end"])
            try await screen.until("some frames") { (screen.frame ?? 0) >= 5 }
            try await screen.player.preload()
            #expect((screen.frame ?? 0) >= 5)
            #expect(screen.player.player.rate == 1)
            try await screen.until("ended") { screen.events.count > 1 }
            #expect(screen.events == ["started 1/1 end", "ended"])
            screen.player.stop()
            await #expect(throws: PlayerError.stopped) { try await screen.player.preload() }

            let unused = Screen(url)
            unused.player.stop()
            await #expect(throws: PlayerError.stopped) { try await unused.player.preload() }
            #expect(unused.player.slideCount == nil)
        }
    }

    @Test func stopIsSilentInEveryState() async throws {
        try await withMovies { movies in
            let url = try await movies.counting(frames: 10)
            let opening = Screen(url), preparing = Screen(url), playing = Screen(url), restarting = Screen(url), bad = Screen(try movies.garbage())

            opening.start()
            let waiting = Task { () async -> PlayerError? in
                do throws(PlayerError) { try await opening.player.preload(); return nil } catch { return error }
            }
            await Task.yield()
            opening.player.stop()
            #expect(await waiting.value == .stopped)

            bad.start()
            bad.player.stop()

            preparing.start()
            try await preparing.until("the file is open") { preparing.player.slideCount != nil }
            #expect(preparing.events.isEmpty)
            preparing.player.stop()

            playing.start(loops: true)
            try await playing.untilStarted()
            playing.player.stop()
            #expect(playing.player.player.rate == 0)

            restarting.start()
            try await restarting.untilStarted()
            restarting.player.previous()
            restarting.player.stop()

            for screen in [opening, bad, preparing, playing, restarting] {
                screen.player.stop()
                screen.player.next()
                screen.player.previous()
                screen.start()
            }
            try await playThrough(url)
            #expect(opening.events.isEmpty && bad.events.isEmpty && preparing.events.isEmpty)
            #expect(playing.events == ["started 1/1"])
            #expect(restarting.events == ["started 1/1 end"])
            #expect(restarting.player.player.rate == 0)
        }
    }

    @Test(arguments: [false, true]) func aPlayerIsReleasedAfterUse(loops: Bool) async throws {
        try await withMovies { movies in
            var screen: Screen? = Screen(try await movies.counting(frames: 10))
            weak let player = screen?.player
            weak let queue = screen?.player.player
            screen?.start(loops: loops)
            try await screen?.untilStarted()
            screen?.player.stop()
            let watch = Screen(movies.folder) // only for its time limit
            screen = nil
            try await watch.until("released") { player == nil && queue == nil }
        }
    }

    // MARK: Picture

    @Test func aRotatedVideoIsUpright() async throws {
        try await withMovies { movies in
            // A quarter turn clockwise, as a phone held upright writes it.
            let url = try await movies.fourColours(frames: 6, transform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 32, ty: 0))
            let screen = Screen(url)
            screen.start()
            try await screen.untilStarted()
            let frame = try #require(screen.player.currentFrame())
            let thumbnail = try #require(await screen.player.image(for: 1, maxPixelSize: 32))
            #expect(frame.width == 32 && frame.height == 64)
            #expect(thumbnail.width == 16 && thumbnail.height == 32)
            for image in [frame, thumbnail] {
                let pixels = try #require(PixelReader(image))
                let (right, bottom) = (image.width - 4, image.height - 4)
                let corners = [pixels[3, 3], pixels[right, 3], pixels[3, bottom], pixels[right, bottom]]
                for (corner, colour) in zip(corners, [Pixel.blue, .red, .white, .green]) {
                    #expect(corner.isClose(to: colour, tolerance: 75), "\(corners)")
                }
            }
            #expect(await screen.player.image(for: 2, maxPixelSize: 32) == nil)
            screen.player.stop()
        }
    }

    /// 64 x 64 frames whose header asks for a picture up to 16000 pixels wide.
    @Test(arguments: [(250.0, 250.0, 4096, 4096), (250, 1, 4096, 16), (1, 250, 16, 4096)])
    func aStillIsNeverHuge(x: Double, y: Double, width: Int, height: Int) async throws {
        try await withMovies { movies in
            let screen = Screen(try await movies.counting(frames: 6, transform: CGAffineTransform(scaleX: x, y: y)))
            screen.start()
            try await screen.until("started") { screen.player.position != nil }
            screen.player.stop()
            let still = try #require(screen.player.currentFrame())
            #expect(still.width == width && still.height == height, "\(still.width) x \(still.height)")
            #expect(TestMovie.frame(in: still) != nil)
        }
    }

    @Test func theVideoFillsTheViewAtAnySize() {
        let view = VideoView()
        view.prepare(AVPlayer())
        view.showPrepared()
        view.setFrameSize(NSSize(width: 160, height: 90))
        #expect(view.playerLayer?.frame == CGRect(x: 0, y: 0, width: 160, height: 90))
        #expect(view.playerLayer?.videoGravity == .resizeAspect)
        #expect(view.playerLayer?.animationKeys() == nil)
    }
}
