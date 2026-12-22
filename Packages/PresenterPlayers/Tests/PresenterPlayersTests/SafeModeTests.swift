import AppKit
import AVFoundation
import Foundation
import ImageIO
import PresenterCore
import Testing
import UniformTypeIdentifiers
import VideoToolbox
@testable import PresenterPlayers

// MARK: Helpers

private struct FixtureError: Error {}
private struct TimedOut: Error { let what: String }

/// A safe-mode folder `deck`, with room beside it for files that are outside it. Both are removed together.
private struct Fixture {
    let root: URL
    let deck: URL
    private let movies: TestMovie

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("presenter-safemode-\(UUID().uuidString)")
        deck = root.appendingPathComponent("deck")
        try FileManager.default.createDirectory(at: deck.appendingPathComponent("media"), withIntermediateDirectories: true)
        movies = try TestMovie()
    }

    func remove() {
        movies.remove()
        try? FileManager.default.removeItem(at: root)
    }

    /// A PNG of one colour. `name` counts from the deck folder.
    @discardableResult
    func image(_ name: String, _ pixel: Pixel = .red, width: Int = 160, height: Int = 90) throws -> URL {
        let file = deck.appendingPathComponent(name)
        guard let picture = TestImages.solid(pixel, width: width, height: height),
              let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw FixtureError() }
        CGImageDestinationAddImage(destination, picture, nil)
        guard CGImageDestinationFinalize(destination) else { throw FixtureError() }
        return file
    }

    @discardableResult
    func garbage(_ name: String) throws -> URL {
        let file = deck.appendingPathComponent(name)
        try Data("not what the name says".utf8).write(to: file)
        return file
    }

    /// A clip whose frames can be told apart.
    @discardableResult
    func clip(_ name: String, frames: Int = 15) async throws -> URL {
        let file = deck.appendingPathComponent(name)
        try FileManager.default.copyItem(at: try await movies.counting(frames: frames), to: file)
        return file
    }

    /// Opens, but never gives a frame.
    func clipWithoutFrames(_ name: String) async throws {
        let whole = try await movies.counting(frames: 15, layout: .indexFirst)
        try FileManager.default.copyItem(at: try movies.truncatedBeforeTheFirstFrame(whole), to: deck.appendingPathComponent(name))
    }

    func audio(_ name: String) throws {
        try FileManager.default.copyItem(at: try movies.audioOnly(), to: deck.appendingPathComponent(name))
    }

    func manifest(_ slides: [String], version: Int = 1) throws {
        try manifest(text: #"{"version": \#(version), "slides": [\#(slides.joined(separator: ", "))]}"#)
    }

    func manifest(text: String) throws {
        try Data(text.utf8).write(to: deck.appendingPathComponent("manifest.json"))
    }
}

private func slide(_ image: String, _ overlays: [String] = [], notes: String? = nil) -> String {
    let notes = notes.map { #", "notes": "\#($0)""# } ?? ""
    return #"{"image": "\#(image)"\#(notes), "overlays": [\#(overlays.joined(separator: ", "))]}"#
}

private func video(_ name: String, x: Double = 0.1, y: Double = 0.2, width: Double = 0.5, height: Double = 0.4,
                   loops: Bool? = nil) -> String {
    let loops = loops.map { #", "loops": \#($0)"# } ?? ""
    return #"{"video": "\#(name)", "x": \#(x), "y": \#(y), "width": \#(width), "height": \#(height)\#(loops)}"#
}

/// An opened source and what it told about videos.
@MainActor private final class Opened {
    var overlays: [Int: [SafeModeOverlay]] = [:]
    let source: SafeModePageSource
    var count = 0

    init(_ folder: URL) async throws {
        let box = Box()
        source = SafeModePageSource(folder: folder) { box.overlays = $0 }
        count = try await source.open()
        overlays = box.overlays
    }

    @MainActor private final class Box { var overlays: [Int: [SafeModeOverlay]] = [:] }

    /// The colour of each slide; nil for one that cannot be read.
    func colours() async -> [Pixel?] {
        var colours: [Pixel?] = []
        for page in 1...count {
            let image = try? await source.render(page, fitting: PixelSize(width: 160, height: 90))
            colours.append(image.flatMap { PixelReader($0) }.map { $0[$0.width / 2, $0.height / 2] })
        }
        return colours
    }
}

private func expect(_ actual: [Pixel?], _ expected: [Pixel?], sourceLocation: SourceLocation = #_sourceLocation) {
    let same = actual.count == expected.count && zip(actual, expected).allSatisfy {
        if let a = $0, let b = $1 { a.isClose(to: b) } else { $0 == nil && $1 == nil }
    }
    #expect(same, "\(actual) is not \(expected)", sourceLocation: sourceLocation)
}

/// A muted safe-mode player in a 200 x 100 view.
@MainActor private final class Screen {
    let player: PagedPlayer
    var events: [String] = []

    init(_ folder: URL) {
        player = PagedPlayer.safeMode(url: folder, outputSize: CGSize(width: 200, height: 100))
        player.isMuted = true
        player.view.setFrameSize(NSSize(width: 200, height: 100))
    }

    var videos: [AVPlayerLayer] { layers(of: player.view) }

    func start(at slide: Int = 1) {
        player.start(at: slide, loops: false) { [unowned self] in events.append(Self.text($0)) }
    }

    func started(at slide: Int = 1) async throws {
        start(at: slide)
        try await until("started") { !events.isEmpty && !player.isBusy }
    }

    /// Sends a command and waits for its answer and for the neighbours to be prepared.
    func move(_ command: (PagedPlayer) -> Void) async throws {
        let count = events.count
        command(player)
        try await until("an answer") { events.count > count && !player.isBusy }
    }

    /// A pixel of the slide as the view draws it, origin top left. Video layers draw no picture into a bitmap.
    func pixel(_ x: Int, _ y: Int) -> Pixel? { player.view.layer.flatMap { PixelReader(layer: $0) }?[x, y] }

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

@MainActor private func layers(of view: NSView) -> [AVPlayerLayer] {
    view.layer?.sublayers?.compactMap { $0 as? AVPlayerLayer } ?? []
}

/// The frame number a video layer has to show now.
@MainActor private func frame(of layer: AVPlayerLayer) -> Int? {
    guard let item = layer.player?.currentItem,
          let output = item.outputs.lazy.compactMap({ $0 as? AVPlayerItemVideoOutput }).first,
          let buffer = output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil) else { return nil }
    var image: CGImage?
    VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
    return image.flatMap(TestMovie.frame)
}

@MainActor private func until(_ what: String, _ condition: () -> Bool) async throws {
    let limit = ContinuousClock.now + .seconds(60) // generous: a loaded machine is slow
    while !condition() {
        guard ContinuousClock.now < limit else { throw TimedOut(what: what) }
        try await Task.sleep(for: .milliseconds(1))
    }
}

@MainActor private func withFixture(_ body: (Fixture) async throws -> Void) async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    try await body(fixture)
}

private func close(_ a: CGRect, _ b: CGRect) -> Bool {
    zip([a.minX, a.minY, a.width, a.height], [b.minX, b.minY, b.width, b.height]).allSatisfy { abs($0 - $1) < 0.001 }
}

private enum BadManifest: String, CaseIterable {
    case notJSON, wrongType, slideWithoutImage, overlayWithoutSize, noSlides, emptySlides, newerVersion, olderVersion, newerShape, aFolder
}

private enum NoImage: String, CaseIterable { case allListedMissing, emptyFolder, onlyGarbage, noFolder, notAFolder }

private enum Outside: String, CaseIterable {
    case parent, parentInside, absoluteInside, absoluteOutside, link, linkedFolder, empty, folder
}

private enum Size: CaseIterable { case narrower, wider }

// MARK: Tests

@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct SafeModeTests {
    // MARK: Manifest

    /// Version 1 as it is on disk, keys sorted. Changing this text changes the format.
    private static let versionOneJSON = #"{"slides":[{"image":"0001.jpg","notes":"say hello","overlays":[{"height":0.5,"loops":true,"video":"clip.mov","width":0.25,"x":0.125,"y":0.75},{"height":1,"video":"clip.mov","width":1,"x":0,"y":0}]},{"image":"0002.jpg"}],"version":1}"#

    private static let versionOne = SafeModeManifest(slides: [
        .init(image: "0001.jpg", notes: "say hello", overlays: [
            .init(video: "clip.mov", x: 0.125, y: 0.75, width: 0.25, height: 0.5, loops: true),
            .init(video: "clip.mov", x: 0, y: 0, width: 1, height: 1),
        ]),
        .init(image: "0002.jpg"),
    ])

    private static func encoded(_ manifest: SafeModeManifest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(manifest)
    }

    @Test func versionOneJSONIsReadAndWrittenAsItWas() throws {
        let decoded = try JSONDecoder().decode(SafeModeManifest.self, from: Data(Self.versionOneJSON.utf8))
        #expect(decoded == Self.versionOne)
        #expect(String(decoding: try Self.encoded(Self.versionOne), as: UTF8.self) == Self.versionOneJSON)
    }

    @Test func anEncodedManifestDecodesToTheSameValue() throws {
        let decoded = try JSONDecoder().decode(SafeModeManifest.self, from: try Self.encoded(Self.versionOne))
        #expect(decoded == Self.versionOne)
    }

    @Test func anEncodedManifestIsReadBackAndPlayed() async throws {
        try await withFixture { fixture in
            try fixture.image("a.png", .red)
            try fixture.image("b.png", .green)
            try await fixture.clip("media/clip.mov")
            let manifest = SafeModeManifest(slides: [
                .init(image: "b.png", notes: "say hello"),
                .init(image: "a.png", overlays: [.init(video: "media/clip.mov", x: 0.1, y: 0.2, width: 0.5, height: 0.4,
                                                       loops: true)]),
            ])
            try Self.encoded(manifest).write(to: fixture.deck.appendingPathComponent(SafeModeManifest.fileName))
            #expect(SafeModeManifest.read(in: fixture.deck) == manifest)
            let opened = try await Opened(fixture.deck)
            #expect(opened.count == 2)
            expect(await opened.colours(), [.green, .red])
            #expect(await opened.source.notes(for: 1) == "say hello")
            #expect(opened.overlays.keys.sorted() == [2])
            #expect(opened.overlays[2]?.map(\.loops) == [true])
        }
    }

    @Test func withoutAManifestTheSlidesAreTheImagesInFolderOrder() async throws {
        try await withFixture { fixture in
            try fixture.image("10.png", .blue)
            try fixture.image("2.png", .green)
            try fixture.image("1.png", .red)
            try await fixture.clip("media/clip.mov")
            let opened = try await Opened(fixture.deck)
            #expect(opened.count == 3 && opened.overlays.isEmpty)
            expect(await opened.colours(), [.red, .green, .blue])
            #expect(await opened.source.notes(for: 1) == nil)
        }
    }

    @Test func theManifestSetsTheOrderTheNotesAndTheVideos() async throws {
        try await withFixture { fixture in
            try fixture.image("a.png", .red)
            try fixture.image("b.png", .green)
            try fixture.image("unlisted.png", .blue)
            try await fixture.clip("media/clip.mov")
            try fixture.manifest([
                slide("b.png", notes: "say hello"),
                slide("a.png", [video("media/clip.mov", loops: true), video("media/clip.mov")], notes: ""),
                #"{"image": "a.png"}"#,
            ])
            let opened = try await Opened(fixture.deck)
            #expect(opened.count == 3)
            expect(await opened.colours(), [.green, .red, .red])
            #expect(await opened.source.notes(for: 1) == "say hello")
            for page in [0, 2, 3, 4] { #expect(await opened.source.notes(for: page) == nil) }
            #expect(opened.overlays.keys.sorted() == [2])
            #expect(opened.overlays[2]?.map(\.loops) == [true, false])
            #expect(opened.overlays[2]?.first?.rect == CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.4))
        }
    }

    @Test(arguments: BadManifest.allCases) private func aManifestThatCannotBeUsedLeavesTheFolderOrder(_ bad: BadManifest) async throws {
        try await withFixture { fixture in
            try fixture.image("1.png", .red)
            try fixture.image("2.png", .green)
            try await fixture.clip("media/clip.mov")
            // Read, each of these would turn the order round and put a video on a slide.
            let slides = [slide("2.png", [video("media/clip.mov")], notes: "no"), slide("1.png")]
            let list = slides.joined(separator: ", ")
            switch bad {
            case .notJSON: try fixture.manifest(text: #"{"version": 1, "slides": [\#(list)"#)
            case .wrongType: try fixture.manifest(text: #"{"version": "1", "slides": [\#(list)]}"#)
            case .slideWithoutImage: try fixture.manifest(slides + [#"{"notes": "x"}"#])
            case .overlayWithoutSize: try fixture.manifest(slides + [slide("1.png", [#"{"video": "v.mov", "x": 0, "y": 0}"#])])
            case .noSlides: try fixture.manifest(text: #"{"version": 1}"#)
            case .emptySlides: try fixture.manifest([])
            case .newerVersion: try fixture.manifest(slides, version: 2)
            case .olderVersion: try fixture.manifest(slides, version: 0)
            case .newerShape: try fixture.manifest(text: #"{"version": 2, "pages": []}"#)
            case .aFolder:
                try FileManager.default.createDirectory(at: fixture.deck.appendingPathComponent("manifest.json"),
                                                        withIntermediateDirectories: false)
            }
            let opened = try await Opened(fixture.deck)
            #expect(opened.count == 2 && opened.overlays.isEmpty)
            expect(await opened.colours(), [.red, .green])
            #expect(await opened.source.notes(for: 1) == nil)
        }
    }

    @Test(arguments: Outside.allCases) private func aNameThatLeadsOutOfTheFolderIsIgnored(_ outside: Outside) async throws {
        try await withFixture { fixture in
            let files = FileManager.default
            // Real files at every place the names point to, so only the check keeps them out.
            try fixture.image("in.png", .green)
            try await fixture.clip("in.mov")
            try fixture.image("../outside.png", .blue)
            try await fixture.clip("../outside.mov")
            let names: (image: String, video: String)
            switch outside {
            case .parent: names = ("../outside.png", "../outside.mov")
            case .parentInside: names = ("media/../in.png", "media/../in.mov")
            case .absoluteInside:
                names = (fixture.deck.appendingPathComponent("in.png").path, fixture.deck.appendingPathComponent("in.mov").path)
            case .absoluteOutside:
                names = (fixture.root.appendingPathComponent("outside.png").path, fixture.root.appendingPathComponent("outside.mov").path)
            case .link:
                for (link, target) in [("link.png", "outside.png"), ("link.mov", "outside.mov")] {
                    try files.createSymbolicLink(at: fixture.deck.appendingPathComponent(link),
                                                 withDestinationURL: fixture.root.appendingPathComponent(target))
                }
                names = ("link.png", "link.mov")
            case .linkedFolder:
                try files.createSymbolicLink(at: fixture.deck.appendingPathComponent("up"), withDestinationURL: fixture.root)
                names = ("up/outside.png", "up/outside.mov")
            case .empty: names = ("", "")
            case .folder: names = ("media", "media")
            }
            #expect(SafeModeManifest.file(names.image, in: fixture.deck) == nil)
            #expect(SafeModeManifest.file(names.video, in: fixture.deck) == nil)
            try fixture.manifest([slide(names.image), slide("in.png", [video(names.video)])])
            let opened = try await Opened(fixture.deck)
            #expect(opened.count == 2 && opened.overlays.isEmpty)
            expect(await opened.colours(), [nil, .green])
        }
    }

    @Test func aNameThatStaysInTheFolderIsFollowed() async throws {
        try await withFixture { fixture in
            try fixture.image("media/in.png")
            try FileManager.default.createSymbolicLink(at: fixture.deck.appendingPathComponent("link.png"),
                                                       withDestinationURL: fixture.deck.appendingPathComponent("media/in.png"))
            // The deck folder itself may be reached through a link.
            let alias = fixture.root.appendingPathComponent("alias")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.deck)
            for folder in [fixture.deck, alias] {
                for name in ["media/in.png", "./media/in.png", "link.png"] {
                    #expect(SafeModeManifest.file(name, in: folder) != nil, "\(name)")
                }
            }
        }
    }

    @Test(arguments: [(0.0, 0.5), (0.5, 0.0), (-0.5, 0.5), (1e300, 0.5), (0.5, 11.0)])
    func aRectangleWithoutSenseIsSkipped(width: Double, height: Double) async throws {
        try await withFixture { fixture in
            try fixture.image("1.png")
            try await fixture.clip("media/clip.mov")
            try fixture.manifest([slide("1.png", [video("media/clip.mov", width: width, height: height)])])
            let opened = try await Opened(fixture.deck)
            #expect(opened.count == 1 && opened.overlays.isEmpty)
        }
    }

    // MARK: Missing files

    @Test func aMissingOrDamagedSlideImageIsBlackAndTheDeckGoesOn() async throws {
        try await withFixture { fixture in
            try fixture.image("red.png", .red)
            try fixture.image("green.png", .green)
            try fixture.garbage("damaged.png")
            try await fixture.clip("media/clip.mov")
            try fixture.manifest([slide("gone.png", [video("media/clip.mov")]), slide("red.png"), slide("damaged.png"),
                                  slide("green.png")])
            let screen = Screen(fixture.deck)
            try await screen.started()
            #expect(screen.pixel(100, 50) == .black)
            // The video still plays; with no picture to go by, its rectangle is taken from the whole view.
            let layer = try #require(screen.videos.first)
            #expect(close(layer.frame, CGRect(x: 20, y: 40, width: 100, height: 40)), "\(layer.frame)")
            for _ in 1...4 { try await screen.move { $0.next() } }
            #expect(screen.events == ["started 1/4", "at 2/4", "at 3/4", "at 4/4 end", "ended"])
            #expect(screen.pixel(100, 50)?.isClose(to: .green) == true)

            let again = Screen(fixture.deck)
            try await again.started(at: 3)
            #expect(again.pixel(100, 50) == .black)
            #expect(await again.player.image(for: 1, maxPixelSize: 16) == nil)
            #expect(await again.player.image(for: 2, maxPixelSize: 16) != nil)
            again.player.stop()
        }
    }

    @Test(arguments: NoImage.allCases) private func theDeckFailsOnlyWhenNoImageCanBeRead(_ none: NoImage) async throws {
        try await withFixture { fixture in
            var folder = fixture.deck
            let error: PlayerError
            switch none {
            case .allListedMissing:
                try fixture.image("unlisted.png")
                try fixture.manifest([slide("a.png"), slide("b.png")])
                error = .unreadable
            case .emptyFolder: error = .empty
            case .onlyGarbage:
                try fixture.garbage("1.png")
                try fixture.garbage("2.png")
                error = .unreadable
            case .noFolder: (folder, error) = (fixture.deck.appendingPathComponent("none"), .fileMissing)
            case .notAFolder: (folder, error) = (try fixture.image("1.png"), .unreadable)
            }
            let screen = Screen(folder)
            screen.start()
            try await until("failed") { !screen.events.isEmpty }
            #expect(screen.events == ["failed: \(error.reason)"])
        }
    }

    @Test func oneReadableImageIsEnough() async throws {
        try await withFixture { fixture in
            try fixture.image("last.png", .blue)
            try fixture.manifest([slide("a.png"), slide("b.png"), slide("last.png")])
            let opened = try await Opened(fixture.deck)
            expect(await opened.colours(), [nil, nil, .blue])
        }
    }

    @Test func aVideoThatCannotBePlayedIsSkippedAndTheSlideStays() async throws {
        try await withFixture { fixture in
            try fixture.image("1.png", .green, width: 200, height: 100)
            try await fixture.clip("media/good.mov")
            try fixture.garbage("media/garbage.mov")
            try fixture.audio("media/audio.wav")
            try fixture.manifest([slide("1.png", ["media/gone.mov", "media/garbage.mov", "media/audio.wav", "media/good.mov"]
                .map { video($0, loops: true) })])
            let screen = Screen(fixture.deck)
            try await screen.started()
            try await until("the bad ones gone") { screen.videos.count == 1 && screen.videos[0].isReadyForDisplay }
            #expect((screen.videos[0].player as? AVQueuePlayer)?.rate == 1)
            #expect(screen.events == ["started 1/1 end"])
            #expect(screen.pixel(150, 90)?.isClose(to: .green) == true)
            screen.player.stop()
        }
    }

    // MARK: Place

    @Test(arguments: Size.allCases) private func theVideoRectangleFollowsThePicture(_ size: Size) async throws {
        try await withFixture { fixture in
            // In the 200 x 100 view the narrow picture is 50 x 100 at x 75, the wide one 200 x 50 at y 25.
            let (width, height, expected): (Int, Int, CGRect) = switch size {
            case .narrower: (100, 200, CGRect(x: 80, y: 40, width: 25, height: 40))
            case .wider: (400, 100, CGRect(x: 20, y: 45, width: 100, height: 20))
            }
            try fixture.image("1.png", .green, width: width, height: height)
            try await fixture.clip("media/clip.mov")
            try fixture.manifest([slide("1.png", [video("media/clip.mov", loops: true)])])
            let screen = Screen(fixture.deck)
            try await screen.started()
            let layer = try #require(screen.videos.first)
            #expect(close(layer.frame, expected), "\(layer.frame)")

            // As drawn, rows counted from the top: the rectangle starts 20 % down the picture.
            layer.backgroundColor = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
            let left = Int(expected.minX) + 2
            let top = size == .narrower ? 20 : 35, bottom = size == .narrower ? 60 : 55
            #expect(screen.pixel(left, top + 2)?.isClose(to: .red) == true)
            #expect(screen.pixel(left, bottom - 2)?.isClose(to: .red) == true)
            #expect(screen.pixel(left, top - 2)?.isClose(to: .red) == false)
            #expect(screen.pixel(left, bottom + 2)?.isClose(to: .red) == false)

            screen.player.view.setFrameSize(NSSize(width: 400, height: 200))
            let doubled = CGRect(x: expected.minX * 2, y: expected.minY * 2, width: expected.width * 2, height: expected.height * 2)
            #expect(close(layer.frame, doubled), "\(layer.frame)")
            #expect(layer.animationKeys() == nil)
            screen.player.stop()
        }
    }

    // MARK: Life of a video

    @Test func aVideoStopsWhenItsSlideIsLeftAndStartsAgainOnTheWayBack() async throws {
        try await withFixture { fixture in
            try fixture.image("1.png")
            try fixture.image("2.png")
            try await fixture.clip("media/clip.mov")
            try fixture.manifest([slide("1.png", [video("media/clip.mov", loops: true)]), slide("2.png")])
            let screen = Screen(fixture.deck)
            try await screen.started()
            try await until("playing") { screen.videos.first?.player?.rate == 1 }
            let first = try #require(screen.videos.first?.player)

            try await screen.move { $0.next() }
            #expect(screen.videos.isEmpty)
            #expect(first.rate == 0)

            try await screen.move { $0.previous() }
            #expect(screen.videos.count == 1)
            try await until("playing again") { screen.videos.first?.player?.rate == 1 }
            let second = try #require(screen.videos.first?.player)
            #expect(second !== first && first.rate == 0)

            // The same slide again is not a new visit.
            try await screen.move { $0.goTo(slide: 1) }
            #expect(screen.videos.first?.player === second && second.rate == 1)

            screen.player.stop()
            #expect(second.rate == 0)
            #expect(screen.videos.count == 1) // the last picture stays, as the slide does
        }
    }

    @Test func aSlideStartsItsVideosOneByOneUpToALimit() async throws {
        try await withFixture { fixture in
            try await fixture.clip("media/clip.mov")
            try fixture.image("1.png")
            let clip = video("media/clip.mov", loops: true)
            let limit = VideoOverlays.limit
            try fixture.manifest([slide("1.png", Array(repeating: clip, count: limit + 3)), slide("1.png", Array(repeating: clip, count: limit))])
            let overlays = VideoOverlays(), root = CALayer()
            overlays.slides = try await Opened(fixture.deck).overlays
            overlays.setMuted(true)
            func playing() -> Int { (root.sublayers ?? []).count { ($0 as? AVPlayerLayer)?.player?.rate == 1 } }

            for (page, leftOut) in [(1, 3), (2, 0)] {
                overlays.show(page: page, on: root, imageRect: CGRect(x: 0, y: 0, width: 200, height: 100))
                #expect(overlays.leftOut == leftOut)
                #expect(root.sublayers?.count == 1) // the call itself starts only one
                // The next one waits for the one before, but for no longer than 250 ms: on a loaded machine a video
                // can take longer to start, and then the next one comes all the same.
                var seen = 1, lastLooked = ContinuousClock.now
                var notYet = [lastLooked] // by layer: the last look before it was there
                try await until("all that may play") {
                    let shown = root.sublayers ?? [], now = ContinuousClock.now
                    while seen < shown.count {
                        let before = (shown[seen - 1] as? AVPlayerLayer)?.player
                        #expect(before?.rate == 1 || now - notYet[seen - 1] >= .milliseconds(250))
                        notYet.append(lastLooked)
                        seen += 1
                    }
                    lastLooked = now
                    return playing() == limit
                }
                // Time for one too many to be added: another slide's first video starts meanwhile.
                let meanwhile = VideoOverlays(), other = CALayer()
                meanwhile.slides = overlays.slides
                meanwhile.setMuted(true)
                meanwhile.show(page: 2, on: other, imageRect: .zero)
                try await until("another slide's second video") { other.sublayers?.count == 2 }
                meanwhile.stop()
                #expect(root.sublayers?.count == limit)
            }

            // Leaving a slide while its videos are still being started: none comes later.
            overlays.show(page: 1, on: root, imageRect: .zero)
            overlays.show(page: 3, on: root, imageRect: .zero)
            #expect(root.sublayers?.isEmpty != false && overlays.leftOut == 0)
            let other = CALayer()
            let more = VideoOverlays()
            more.slides = overlays.slides
            more.setMuted(true)
            more.show(page: 2, on: other, imageRect: .zero)
            try await until("another slide's videos") { other.sublayers?.count == limit }
            #expect(root.sublayers?.isEmpty != false)
            more.stop()
        }
    }

    @Test func aSilentVideoDoesNotHoldTheOthersBack() async throws {
        try await withFixture { fixture in
            try fixture.image("1.png")
            try await fixture.clip("media/clip.mov")
            try await fixture.clipWithoutFrames("media/silent.mov")
            try fixture.manifest([slide("1.png", [video("media/silent.mov"), video("media/clip.mov", loops: true)])])
            let screen = Screen(fixture.deck)
            try await screen.started()
            try await until("the second") { screen.videos.last?.player?.rate == 1 }
            #expect(screen.videos.count == 2 && screen.videos.first?.player == nil) // still waiting for the first
            screen.player.stop()
        }
    }

    @Test func leavingASlideBeforeItsVideoHasStartedLeavesNothing() async throws {
        try await withFixture { fixture in
            try fixture.image("1.png")
            try fixture.image("2.png")
            try await fixture.clip("media/clip.mov")
            try fixture.manifest([slide("1.png", [video("media/clip.mov", loops: true)]), slide("2.png")])
            let screen = Screen(fixture.deck)
            try await screen.player.preload()
            screen.start()
            let layer = try #require(screen.videos.first)
            screen.player.next() // in the same turn: the file is not even open
            #expect(screen.videos.isEmpty)
            // Time for the video to have started, had it not been stopped: another one does so meanwhile.
            try await screen.move { $0.previous() }
            try await until("the new video") { screen.videos.first?.player?.rate == 1 }
            #expect(layer.player == nil && layer.superlayer == nil)
            screen.player.stop()
        }
    }

    @Test(arguments: [false, true]) func releasingThePlayerStopsItsVideos(stopped: Bool) async throws {
        try await withFixture { fixture in
            try fixture.image("1.png")
            try await fixture.clip("media/clip.mov")
            try fixture.manifest([slide("1.png", [video("media/clip.mov", loops: true)])])
            var screen: Screen? = Screen(fixture.deck)
            try await screen?.started()
            try await until("playing") { screen?.videos.first?.player?.rate == 1 }
            let view = try #require(screen?.player.view) // the output window may keep it
            weak let player = screen?.player
            weak let queue = screen?.videos.first?.player
            if stopped { screen?.player.stop() }
            screen = nil
            try await until("released") { player == nil && queue == nil && layers(of: view).isEmpty }
        }
    }

    @Test func videosAreMutedWithThePlayer() async throws {
        try await withFixture { fixture in
            try fixture.image("1.png")
            try fixture.image("2.png")
            try await fixture.clip("media/clip.mov") // it has no sound track
            let clip = video("media/clip.mov", loops: true)
            try fixture.manifest([slide("1.png", [clip, clip]), slide("2.png", [clip])])
            let screen = Screen(fixture.deck)
            @MainActor func muted() -> [Bool] { screen.videos.compactMap { $0.player?.isMuted } }
            try await screen.started()
            try await until("both") { muted().count == 2 }
            #expect(muted() == [true, true])
            screen.player.isMuted = false
            #expect(muted() == [false, false])
            screen.player.isMuted = true
            #expect(muted() == [true, true])
            try await screen.move { $0.next() } // a video that begins later takes the state over
            try await until("the next one") { muted().count == 1 }
            #expect(muted() == [true])
            screen.player.stop()
        }
    }

    @Test(arguments: [false, true]) func aVideoPlaysOnceOrLoops(loops: Bool) async throws {
        try await withFixture { fixture in
            try fixture.image("1.png")
            try await fixture.clip("media/clip.mov", frames: 12)
            try fixture.manifest([slide("1.png", [video("media/clip.mov", loops: loops ? true : nil)])])
            let screen = Screen(fixture.deck)
            try await screen.started()
            let layer = try #require(screen.videos.first)
            try await until("near the end") { (frame(of: layer) ?? 0) >= 9 }
            if loops {
                try await until("the beginning again") { (frame(of: layer) ?? 99) <= 4 }
                #expect(layer.player?.rate == 1)
            } else {
                try await until("the end") { layer.player?.rate == 0 }
                #expect(frame(of: layer) == 11 && layer.superlayer != nil)
            }
            #expect(screen.events == ["started 1/1 end"]) // a video's end is not the deck's
            screen.player.stop()
        }
    }

    // MARK: A whole run

    @Test func aDeckWithAVideoRunsThroughThePagedPlayer() async throws {
        try await withFixture { fixture in
            try fixture.image("1.png", .red)
            try fixture.image("2.png", .green)
            try fixture.image("3.png", .blue)
            try await fixture.clip("media/clip.mov")
            try fixture.manifest([slide("1.png"), slide("2.png", [video("media/clip.mov")], notes: "the film"), slide("3.png")])
            let screen = Screen(fixture.deck)
            try await screen.started()
            #expect(screen.videos.isEmpty)

            screen.player.next() // prepared: inside the call
            #expect(screen.events == ["started 1/3", "at 2/3"])
            let layer = try #require(screen.videos.first)
            try await until("a picture") { layer.isReadyForDisplay && (frame(of: layer) ?? 0) >= 3 }
            #expect(screen.pixel(180, 90)?.isClose(to: .green) == true)
            #expect(await screen.player.notes(for: 2) == "the film")

            try await screen.move { $0.previous() }
            #expect(screen.videos.isEmpty)
            try await screen.move { $0.next() }
            try await screen.move { $0.next() }
            #expect(screen.videos.isEmpty)
            try await screen.move { $0.next() }
            #expect(screen.events == ["started 1/3", "at 2/3", "at 1/3", "at 2/3", "at 3/3 end", "ended"])
            screen.player.stop()
        }
    }
}

/// To `String.split` a "prepend" character and the "/" after it are one `Character`: the ".." behind it must be seen.
@Test func aManifestNameWithAParentStepBehindAMarkIsRefused() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("safe-mode-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let deck = folder.appendingPathComponent("deck", isDirectory: true)
    try FileManager.default.createDirectory(at: deck.appendingPathComponent("x\u{600}"),
                                            withIntermediateDirectories: true)
    try Data("x".utf8).write(to: deck.appendingPathComponent("in.png"))
    try Data("x".utf8).write(to: folder.appendingPathComponent("\u{301}out.png"))
    #expect(SafeModeManifest.file("in.png", in: deck) != nil)
    for name in ["x\u{600}/../in.png", "../\u{301}out.png", "/\u{301}out.png"] {
        #expect(SafeModeManifest.file(name, in: deck) == nil, "\(name)")
    }
}
