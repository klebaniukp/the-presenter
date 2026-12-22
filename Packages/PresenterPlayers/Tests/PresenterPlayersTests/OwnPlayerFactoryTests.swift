import CoreGraphics
import Foundation
import ImageIO
import PresenterCore
import Testing
import UniformTypeIdentifiers
@testable import PresenterPlayers

// MARK: Helpers

private struct FixtureError: Error {}

/// A library folder with room beside it for what is outside it. Both are removed together.
struct TestLibrary {
    let base: URL
    let root: URL
    let movies: TestMovie

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("presenter-library-\(UUID().uuidString)")
        root = base.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        movies = try TestMovie()
    }

    func remove() {
        movies.remove()
        try? FileManager.default.removeItem(at: base)
    }

    /// `path` counts from the library root and may lead beside it.
    func url(_ path: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return url
    }

    /// One page of one colour each, 16:9.
    func pdf(_ path: String, _ pages: [Pixel]) throws {
        let media = CGRect(x: 0, y: 0, width: 160, height: 90)
        try TestPDFs.write(try url(path), pages: pages.count, media: media) { page, context in
            context.setFillColor(TestPDFs.colour(pages[page - 1]))
            context.fill(media)
        }
    }

    /// A folder of 16:9 pictures, one colour each: an image deck, and a safe-mode folder without a manifest.
    func pictures(_ path: String, _ colours: [Pixel]) throws {
        for (index, colour) in colours.enumerated() {
            let file = try url("\(path)/\(index + 1).png")
            guard let picture = TestImages.solid(colour, width: 160, height: 90),
                  let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)
            else { throw FixtureError() }
            CGImageDestinationAddImage(destination, picture, nil)
            guard CGImageDestinationFinalize(destination) else { throw FixtureError() }
        }
    }

    func clip(_ path: String, frames: Int) async throws {
        try FileManager.default.copyItem(at: try await movies.counting(frames: frames), to: try url(path))
    }

    func link(_ path: String, to destination: String) throws {
        try FileManager.default.createSymbolicLink(atPath: try url(path).path, withDestinationPath: destination)
    }
}

func testItem(_ title: String, _ kind: ItemKind, _ path: String, safeMode: String? = nil,
              pdfNotes: PDFNotesPlacement? = nil) -> Item {
    Item(title: title, kind: kind, source: SourceFile(originalPath: title), libraryPath: path,
         safeMode: safeMode.map { SafeModeAssets(directory: $0, slideCount: 2) }, pdfNotes: pdfNotes)
}

private let size = CGSize(width: 160, height: 90)

/// The type and slide count of a player once it has its file, or what it could not do.
@MainActor private func describe(_ player: (any Player)?) async -> String {
    guard let player else { return "none" }
    player.isMuted = true
    defer { player.stop() }
    do {
        try await player.preload()
    } catch {
        return "\(type(of: player)): \(error)"
    }
    return "\(type(of: player)) \(player.slideCount ?? 0)"
}

private struct Kind: CustomTestStringConvertible, Sendable {
    let kind: ItemKind
    let path: String
    let primary: String
    var testDescription: String { "\(kind)" }
}

/// Slide counts tell which file a player took: 3 pages, 2 pictures, 1 clip, 4 safe-mode slides.
private let kinds = [
    Kind(kind: .pdf, path: "deck.pdf", primary: "PagedPlayer 3"),
    Kind(kind: .images, path: "pictures", primary: "PagedPlayer 2"),
    Kind(kind: .video, path: "clip.mov", primary: "VideoPlayer 1"),
    Kind(kind: .powerpoint, path: "talk.pptx", primary: "none"),
    Kind(kind: .keynote, path: "talk.key", primary: "none"),
    Kind(kind: .html, path: "talk.html", primary: "none"),
]

/// Paths that must give no player. Everything they point at exists, so only the path rule refuses them.
private let refused = [
    "ABSOLUTE", // replaced by the absolute path of a deck beside the library
    "../outside/deck.pdf",
    "../outside",
    "sub/../../outside/deck.pdf",
    "sub/../deck.pdf", // stays inside, and is refused all the same
    "linked.pdf", // a link to a file outside
    "linked/deck.pdf", // a file in a linked folder
    "linked", // a folder linked out
    "linked/not-there.pdf", // nothing there yet, but under a linked folder
    "dangling.pdf", // a link to a file outside that is not there yet
    "sibling.pdf", // outside, in a folder whose path starts like the library's
    "",
    ".",
    "itself", // a link to the library root
]

private func unsafeLibrary() throws -> TestLibrary {
    let library = try TestLibrary()
    try library.pdf("deck.pdf", [.red])
    try library.pdf("../outside/deck.pdf", [.green])
    try library.pdf("../library-old/deck.pdf", [.blue])
    try library.pictures("sub", [.white])
    try library.link("linked.pdf", to: "../outside/deck.pdf")
    try library.link("linked", to: library.base.appendingPathComponent("outside").path)
    try library.link("dangling.pdf", to: "../outside/later.pdf")
    try library.link("sibling.pdf", to: "../library-old/deck.pdf")
    try library.link("itself", to: ".")
    return library
}

// MARK: Tests

@MainActor @Suite(.timeLimit(.minutes(1))) struct OwnPlayerFactoryTests {
    @Test(arguments: kinds) fileprivate func kindAndModeGiveThePlayer(row: Kind) async throws {
        let library = try TestLibrary()
        defer { library.remove() }
        try library.pdf("deck.pdf", [.red, .green, .blue])
        try library.pictures("pictures", [.red, .green])
        try await library.clip("clip.mov", frames: 3)
        for path in ["talk.pptx", "talk.key", "talk.html"] { try Data("x".utf8).write(to: try library.url(path)) }
        try library.pictures("safe", [.red, .green, .blue, .white])
        let factory = OwnPlayerFactory(libraryRoot: library.root, outputPixelSize: size)

        let plain = testItem("A", row.kind, row.path)
        let copied = testItem("B", row.kind, row.path, safeMode: "safe")
        #expect(await describe(factory.makePlayer(for: plain, mode: .primary)) == row.primary)
        #expect(await describe(factory.makePlayer(for: copied, mode: .primary)) == row.primary)
        #expect(await describe(factory.makePlayer(for: copied, mode: .safeMode)) == "PagedPlayer 4")
        #expect(factory.makePlayer(for: plain, mode: .safeMode) == nil)
    }

    @Test(arguments: refused) fileprivate func aPathThatLeavesTheLibraryGivesNoPlayer(listed: String) throws {
        let library = try unsafeLibrary()
        defer { library.remove() }
        let path = listed == "ABSOLUTE" ? library.base.appendingPathComponent("outside/deck.pdf").path : listed
        let factory = OwnPlayerFactory(libraryRoot: library.root, outputPixelSize: size)

        for kind in [ItemKind.pdf, .images, .video] {
            #expect(factory.makePlayer(for: testItem("A", kind, path), mode: .primary) == nil, "\(kind)")
        }
        // The safe-mode folder is held to the same rule, whatever the item's own path says.
        let item = testItem("A", .pdf, "deck.pdf", safeMode: path)
        #expect(factory.makePlayer(for: item, mode: .safeMode) == nil)
        #expect(factory.makePlayer(for: item, mode: .primary) != nil)
    }

    @Test func linksThatStayInsideAndARootReachedThroughALinkAreFine() async throws {
        let library = try TestLibrary()
        defer { library.remove() }
        try library.pdf("decks/deck.pdf", [.red, .green])
        try library.pictures("decks/safe", [.red])
        try library.link("alias.pdf", to: "decks/deck.pdf")
        try library.link("shelf", to: library.root.appendingPathComponent("decks").path)
        try FileManager.default.createSymbolicLink(at: library.base.appendingPathComponent("door"), withDestinationURL: library.root)

        for root in [library.root, library.base.appendingPathComponent("door")] {
            let factory = OwnPlayerFactory(libraryRoot: root, outputPixelSize: size)
            for path in ["decks/deck.pdf", "alias.pdf", "shelf/deck.pdf", "./decks//deck.pdf"] {
                #expect(await describe(factory.makePlayer(for: testItem("A", .pdf, path), mode: .primary)) == "PagedPlayer 2", "\(path)")
            }
            let item = testItem("A", .pdf, "decks/deck.pdf", safeMode: "shelf/safe")
            #expect(await describe(factory.makePlayer(for: item, mode: .safeMode)) == "PagedPlayer 1")
        }
    }

    /// A missing file is the player's to report, not a path that leaves the library.
    @Test(arguments: ["gone.pdf", "no-folder/gone.pdf"]) func aMissingFileStillGetsAPlayer(path: String) async throws {
        let library = try TestLibrary()
        defer { library.remove() }
        let factory = OwnPlayerFactory(libraryRoot: library.root, outputPixelSize: size)
        #expect(await describe(factory.makePlayer(for: testItem("A", .pdf, path), mode: .primary)) == "PagedPlayer: fileMissing")
    }

    @Test(arguments: [PDFNotesPlacement.right, nil]) func pdfNotesReachThePlayer(placement: PDFNotesPlacement?) async throws {
        let library = try TestLibrary()
        defer { library.remove() }
        // Twice as wide as a slide: the slide on the left, the speaker's text on the right.
        try TestPDFs.write(try library.url("beamer.pdf"), media: CGRect(x: 0, y: 0, width: 320, height: 90)) { _, context in
            TestPDFs.drawText("remember", at: CGPoint(x: 200, y: 40), on: context)
        }
        let factory = OwnPlayerFactory(libraryRoot: library.root, outputPixelSize: size)
        let item = testItem("A", .pdf, "beamer.pdf", pdfNotes: placement)
        let player = try #require(factory.makePlayer(for: item, mode: .primary) as? PagedPlayer)
        player.isMuted = true
        defer { player.stop() }
        try await player.preload()
        player.start(at: 1, loops: false) { _ in }

        let picture = try #require(player.currentFrame())
        #expect((picture.width, picture.height) == (placement == nil ? (160, 45) : (160, 90)))
        #expect(await player.notes(for: 1) == (placement == nil ? nil : "remember"))
    }

    @Test func theOutputSizeReachesPlayersMadeAfterwards() async throws {
        let library = try TestLibrary()
        defer { library.remove() }
        try library.pdf("deck.pdf", [.red])
        let factory = OwnPlayerFactory(libraryRoot: library.root, outputPixelSize: size)
        for wanted in [size, CGSize(width: 320, height: 180)] {
            factory.outputPixelSize = wanted
            let player = try #require(factory.makePlayer(for: testItem("A", .pdf, "deck.pdf"), mode: .primary) as? PagedPlayer)
            player.isMuted = true
            defer { player.stop() }
            try await player.preload()
            player.start(at: 1, loops: false) { _ in }
            let picture = try #require(player.currentFrame())
            #expect(CGSize(width: picture.width, height: picture.height) == wanted)
        }
    }

    /// The factory does not take the flag: the coordinator hands it to the player it got here. One page shows it,
    /// at its end as a queued deck and not as a loop.
    @Test func theLoopFlagReachesThePlayer() async throws {
        let library = try TestLibrary()
        defer { library.remove() }
        try library.pdf("loop.pdf", [.red])
        try library.pdf("deck.pdf", [.green])
        let show = ShowRig(library, Show(loop: testItem("loop", .pdf, "loop.pdf"), queue: [testItem("deck", .pdf, "deck.pdf")]))
        defer { show.stop() }

        try await show.command(.goLoop, expecting: "loop: started 1/1 red")
        try await show.command(.goNextInQueue, expecting: "deck: started 1/1 end green")
        #expect(show.output.reported == ["loop: started 1/1 red", "deck: started 1/1 end green"])
    }
}
