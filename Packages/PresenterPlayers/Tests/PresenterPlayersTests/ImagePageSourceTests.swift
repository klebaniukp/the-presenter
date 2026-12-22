import CoreGraphics
import Foundation
import ImageIO
import PresenterCore
import Testing
import UniformTypeIdentifiers
@testable import PresenterPlayers

// MARK: Helpers

private struct FixtureError: Error {}

/// A temporary folder of generated files, removed when the test is done with it.
private struct Folder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("presenter-images-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: url) }

    subscript(name: String) -> URL { url.appendingPathComponent(name) }

    /// PNG, or JPEG for a name ending in "jpg".
    @discardableResult
    func image(_ name: String, _ picture: CGImage?, orientation: Int? = nil) throws -> URL {
        let file = self[name]
        let type = file.pathExtension == "jpg" ? UTType.jpeg : .png
        guard let picture,
              let destination = CGImageDestinationCreateWithURL(file as CFURL, type.identifier as CFString, 1, nil)
        else { throw FixtureError() }
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 1.0]
        properties[kCGImagePropertyOrientation] = orientation
        CGImageDestinationAddImage(destination, picture, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw FixtureError() }
        return file
    }

    @discardableResult
    func solid(_ name: String, _ pixel: Pixel, width: Int = 16, height: Int = 9) throws -> URL {
        try image(name, TestImages.solid(pixel, width: width, height: height))
    }

    @discardableResult
    func text(_ name: String, _ content: String = "not an image") throws -> URL {
        let file = self[name]
        try Data(content.utf8).write(to: file)
        return file
    }
}

private let stage = PixelSize(width: 160, height: 90)

/// The colour in the middle of every slide, in order.
private func colours(_ source: ImagePageSource, count: Int) async throws -> [Pixel] {
    var colours: [Pixel] = []
    for page in 1...count {
        let pixels = try #require(PixelReader(try await source.render(page, fitting: stage)))
        colours.append(pixels[pixels.width / 2, pixels.height / 2])
    }
    return colours
}

private func expect(_ actual: [Pixel], _ expected: [Pixel], sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(actual.count == expected.count && zip(actual, expected).allSatisfy { $0.isClose(to: $1) },
            "\(actual) is not \(expected)", sourceLocation: sourceLocation)
}

@MainActor private func waitUntil(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let limit = ContinuousClock.now + .seconds(5)
    while !condition() {
        try #require(ContinuousClock.now < limit, "timed out", sourceLocation: sourceLocation)
        try await Task.sleep(for: .milliseconds(1))
    }
}

// MARK: Tests

struct ImagePageSourceTests {
    @Test func numbersInNamesAreOrderedAsNumbers() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        try folder.solid("10.png", .blue)
        try folder.solid("2.png", .green)
        try folder.solid("1.png", .red)

        let source = ImagePageSource(url: folder.url)
        let count = try await source.open()
        #expect(count == 3)
        expect(try await colours(source, count: count), [.red, .green, .blue])
        #expect(await source.notes(for: 1) == nil)
    }

    @Test func hiddenFilesOtherFilesAndSubfoldersAreSkipped() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        try folder.solid("b.png", .green)
        try folder.image("a.jpg", TestImages.solid(.red, width: 16, height: 9))
        try folder.solid(".hidden.png", .blue)
        try folder.solid("._a.png", .blue)
        try folder.text("notes.txt")
        try folder.text("handout.pdf")
        try folder.text("README")
        try FileManager.default.createDirectory(at: folder["sub"], withIntermediateDirectories: false)
        try folder.solid("sub/c.png", .white)
        try FileManager.default.createDirectory(at: folder["folder.png"], withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: folder["link.png"], withDestinationURL: folder["sub/c.png"])

        let source = ImagePageSource(url: folder.url)
        let count = try await source.open()
        #expect(count == 2)
        let shown = try await colours(source, count: 2)
        #expect(shown[0].isClose(to: .red, tolerance: 8), "\(shown)")
        #expect(shown[1].isClose(to: .green), "\(shown)")
    }

    @Test func theListedFilesAreTheSlidesInTheirOrder() throws {
        let folder = try Folder()
        defer { folder.remove() }
        try folder.solid("10.png", .blue)
        try folder.solid("2.png", .green)
        try folder.solid("1.png", .red)
        try folder.solid(".hidden.png", .white)
        try folder.text("3.txt")
        try FileManager.default.createSymbolicLink(at: folder["4.png"], withDestinationURL: folder["1.png"])

        let files = try PagedPlayer.imageFiles(in: folder.url)
        #expect(files.map(\.lastPathComponent) == ["1.png", "2.png", "10.png"])
    }

    @Test func exifOrientationIsHonoured() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        // Orientation 6: the stored picture is shown turned a quarter clockwise.
        let file = try folder.image("turned.jpg", TestImages.fourColours(width: 320, height: 160), orientation: 6)

        let source = ImagePageSource(url: file)
        _ = try await source.open()
        let image = try await source.render(1, fitting: PixelSize(width: 100, height: 100))
        try #require(image.width == 50 && image.height == 100)
        let pixels = try #require(PixelReader(image))
        let corners = [(12, 25), (37, 25), (12, 75), (37, 75)].map { pixels[$0.0, $0.1] }
        for (corner, expected) in zip(corners, [Pixel.blue, .red, .white, .green]) {
            #expect(corner.isClose(to: expected, tolerance: 8), "\(corners)")
        }
    }

    @Test func mixedSizesKeepTheirOwnProportionsAndAreNotScaledUp() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        try folder.solid("1.png", .red, width: 320, height: 180)
        try folder.solid("2.png", .red, width: 200, height: 400)
        try folder.solid("3.png", .red, width: 400, height: 300)
        try folder.solid("4.png", .red, width: 40, height: 20)

        let source = ImagePageSource(url: folder.url)
        var sizes: [String] = []
        for page in 1...(try await source.open()) {
            let image = try await source.render(page, fitting: stage)
            sizes.append("\(image.width)x\(image.height)")
        }
        #expect(sizes == ["160x90", "45x90", "120x90", "40x20"])
    }

    @Test func aLargeImageIsDecodedWithinTheOutputSize() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.solid("large.png", .green, width: 6000, height: 4000)

        let source = ImagePageSource(url: file)
        _ = try await source.open()
        let image = try await source.render(1, fitting: stage)
        #expect(image.width == 135 && image.height == 90)
    }

    @Test func aSingleFileIsOneSlide() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.solid("one.png", .blue)
        try folder.solid("neighbour.png", .red)

        let source = ImagePageSource(url: file)
        #expect(try await source.open() == 1)
        expect(try await colours(source, count: 1), [.blue])
        for page in [0, 2] {
            await #expect(throws: PlayerError.unreadable) { try await source.render(page, fitting: stage) }
        }
    }

    @Test func aMissingPathIsReported() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        await #expect(throws: PlayerError.fileMissing) { try await ImagePageSource(url: folder["absent"]).open() }
    }

    @Test func aFolderWithNothingUsableIsEmpty() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        await #expect(throws: PlayerError.empty) { try await ImagePageSource(url: folder.url).open() }
        try folder.text("notes.txt")
        try folder.solid(".hidden.png", .red)
        await #expect(throws: PlayerError.empty) { try await ImagePageSource(url: folder.url).open() }
    }

    @Test func aFolderThatCannotBeListedIsUnreadable() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let locked = folder["locked"]
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0])
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        await #expect(throws: PlayerError.unreadable) { try await ImagePageSource(url: locked).open() }
    }

    @Test func aBadImageFailsOnlyItsOwnSlide() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        try folder.solid("1.png", .red)
        try folder.text("2.png", "junk")
        try folder.solid("3.png", .blue)
        try folder.text("4.png", "")

        let source = ImagePageSource(url: folder.url)
        #expect(try await source.open() == 4)
        for page in [2, 4] {
            await #expect(throws: PlayerError.unreadable) { try await source.render(page, fitting: stage) }
        }
        _ = try await source.render(3, fitting: stage)
        try FileManager.default.removeItem(at: folder["3.png"])
        await #expect(throws: PlayerError.fileMissing) { try await source.render(3, fitting: stage) }
    }

    @Test func anImageAboveThePixelLimitIsUnreadable() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let file = try folder.solid("one.png", .red, width: 20, height: 10)

        let atLimit = ImagePageSource(url: file, maxSourcePixels: 200)
        _ = try await atLimit.open()
        _ = try await atLimit.render(1, fitting: stage)
        let above = ImagePageSource(url: file, maxSourcePixels: 199)
        _ = try await above.open()
        await #expect(throws: PlayerError.unreadable) { try await above.render(1, fitting: stage) }
    }

    @Test @MainActor func anUnreadableFirstImageFailsTheDeck() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        try folder.text("1.png")
        try folder.solid("2.png", .red)

        let preloaded = PagedPlayer.images(url: folder.url, outputSize: CGSize(width: 160, height: 90))
        await #expect(throws: PlayerError.unreadable) { try await preloaded.preload() }
        preloaded.stop()

        let player = PagedPlayer.images(url: folder.url, outputSize: CGSize(width: 160, height: 90))
        var events: [PlayerEvent] = []
        player.start(at: 1, loops: false) { events.append($0) }
        try await waitUntil { !events.isEmpty }
        #expect(events == [.failed(reason: PlayerError.unreadable.reason)])
        player.stop()
    }

    @Test @MainActor func aFolderPlaysThroughThePagedPlayer() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        try folder.solid("1.png", .red)
        try folder.text("2.png")
        try folder.solid("10.png", .blue)

        let player = PagedPlayer.images(url: folder.url, outputSize: CGSize(width: 160, height: 90))
        defer { player.stop() }
        var events: [PlayerEvent] = []
        func shows(_ pixel: Pixel) -> Bool {
            guard let frame = player.currentFrame(), let pixels = PixelReader(frame) else { return false }
            return pixels[pixels.width / 2, pixels.height / 2].isClose(to: pixel)
        }
        func slide(_ slide: Int) -> Position { Position(slide: slide, count: 3, isAtEnd: slide == 3) }

        try await player.preload()
        player.start(at: 1, loops: false) { events.append($0) }
        try await waitUntil { events.count == 1 }
        #expect(shows(.red))
        player.next() // the unreadable one: black, same numbering
        try await waitUntil { events.count == 2 }
        #expect(shows(.black))
        player.next()
        try await waitUntil { events.count == 3 }
        #expect(shows(.blue))
        player.previous()
        try await waitUntil { events.count == 4 }
        player.next()
        try await waitUntil { events.count == 5 }
        player.next()
        try await waitUntil { events.count == 6 }

        #expect(events == [.started(slide(1)), .positionChanged(slide(2)), .positionChanged(slide(3)),
                           .positionChanged(slide(2)), .positionChanged(slide(3)), .ended])
    }
}
