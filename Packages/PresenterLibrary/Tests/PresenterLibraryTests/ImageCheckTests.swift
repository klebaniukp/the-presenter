import CoreGraphics
import Foundation
import PresenterPlayers
import Testing
import UniformTypeIdentifiers
@testable import PresenterLibrary

/// The image and video rows of the spec's issue catalogue, and the two shared rows these checks give.
@Test(arguments: [
    (PreflightIssue.fileDamaged, "file.damaged", IssueSeverity.red, "The file is damaged or is not what its name says."),
    (.checkTimeout, "check.timeout", .red, "Checking this file took too long. Test it before the show."),
    (.imageTruncated, "image.truncated", .amber, "An image is incomplete and may be partly grey."),
    (.imageHuge, "image.huge", .amber, "An image is very large and may appear late."),
    (.imageAnimated, "image.animated", .amber, "Only the first picture of an animated image is shown."),
    (.videoUnplayable, "video.unplayable", .red, "This video cannot be played. Convert it to H.264 (MP4)."),
    (.videoReference, "video.reference", .red, "This video is only a link to another file. Ask for the full video."),
    (.videoProtected, "video.protected", .red, "This video is copy-protected and cannot be shown."),
    (.videoTruncated, "video.truncated", .red, "The video is incomplete and will stop early."),
    (.videoSoundFirst, "video.sound-first", .amber,
     "The sound starts before the picture; that part will not be heard."),
    (.videoHeavy, "video.heavy", .amber, "This Mac may not play this video smoothly."),
    (.videoHEVC, "video.hevc", .note, "The video uses HEVC. It plays here but may not on other computers."),
])
func catalogue(issue: PreflightIssue, id: String, severity: IssueSeverity, text: String) {
    #expect(issue == PreflightIssue(id: id, severity: severity, text: text, slides: []))
}

/// A format by its name in the test, and how to make a good file of it.
enum PictureFormat: String, CaseIterable {
    case png, jpeg, heic, bmp, tiff, gif, webp

    func data() throws -> Data {
        switch self {
        case .png: try TestPictures.file(.png)
        case .jpeg: try TestPictures.file(.jpeg)
        case .heic: try TestPictures.file(.heic)
        case .bmp: try TestPictures.file(.bmp)
        case .tiff: try TestPictures.file(.tiff)
        case .gif: try TestPictures.file(.gif)
        case .webp: try TestPictures.webP()
        }
    }
}

private func issues(of data: Data, limits: LibraryLimits = LibraryLimits()) throws -> [PreflightIssue] {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    return checkImage(try file(data, in: folder), limits: limits)
}

@Test(arguments: PictureFormat.allCases)
func aGoodImageGivesNoIssue(format: PictureFormat) throws {
    #expect(try issues(of: format.data()) == [])
}

/// The catalogue has no row for these: they play, drawn with 8 bits in RGB.
@Test func unusualDepthAndColourGiveNoIssue() throws {
    let deep = try TestPictures.picture(bits: 16, space: CGColorSpace.displayP3, alpha: .noneSkipLast)
    #expect(try issues(of: TestPictures.file(.png, pictures: [deep])) == [])
    let cmyk = try TestPictures.picture(space: CGColorSpace.genericCMYK, alpha: .none)
    #expect(try issues(of: TestPictures.file(.jpeg, pictures: [cmyk])) == [])
    let grey = try TestPictures.picture(space: CGColorSpace.genericGrayGamma2_2, alpha: .none)
    #expect(try issues(of: TestPictures.file(.png, pictures: [grey])) == [])
}

/// Formats of which ImageIO still draws a picture when they are cut: the file's layout tells.
@Test(arguments: [PictureFormat.png, .jpeg, .heic, .bmp, .webp])
func aCutImageIsTruncated(format: PictureFormat) throws {
    let whole = try format.data()
    for count in [whole.count - 1, whole.count - 2, whole.count * 9 / 10] {
        let found = try issues(of: whole.prefix(count))
        // A picture that cannot be drawn at all is damaged instead.
        let expected: [[PreflightIssue]] = format == .webp ? [[.imageTruncated], [.fileDamaged]] : [[.imageTruncated]]
        #expect(expected.contains(found), "\(format) cut to \(count) of \(whole.count) bytes: \(found.map(\.id))")
    }
}

@Test(arguments: PictureFormat.allCases)
func anImageCutAnywhereIsNeverCalledGood(format: PictureFormat) throws {
    let whole = try format.data()
    let cuts = [0, 1, 4, 7, 8, 12, 20, 33, 100, whole.count / 4, whole.count / 2, whole.count * 3 / 4]
    for count in cuts where count < whole.count {
        let found = try issues(of: whole.prefix(count))
        #expect(found == [.imageTruncated] || found == [.fileDamaged],
                "\(format) cut to \(count) of \(whole.count) bytes: \(found.map(\.id))")
    }
}

@Test(arguments: [PictureFormat.jpeg, .png, .bmp, .webp, .heic])
func dataAfterTheEndOfAnImageIsNotACut(format: PictureFormat) throws {
    var numbers = SeededNumbers(state: 3)
    let noise = Data((0..<5_000).map { _ in UInt8.random(in: .min ... .max, using: &numbers) })
    // A second start of an image, without its end, as an appended preview or motion photo has.
    let other = Data([0xFF, 0xD8, 0xFF, 0xDA, 0x00, 0x04, 0x01, 0x02, 0x55])
    for tail in [Data(count: 3), Data(count: 4_096), other] + (format == .heic ? [] : [noise]) {
        #expect(try issues(of: format.data() + tail) == [])
    }
}

@Test func theEndOfAPreviewInsideAJPEGDoesNotCount() throws {
    let whole = try TestPictures.file(.jpeg)
    // An APP1 segment that holds a whole small JPEG, end marker and all.
    let preview: [UInt8] = [0xFF, 0xD8, 0xFF, 0xDA, 0x00, 0x02, 0x00, 0xFF, 0xD9]
    let segment = Data([0xFF, 0xE1, 0x00, UInt8(preview.count + 2)] + preview)
    let withPreview = whole.prefix(2) + segment + whole.dropFirst(2)
    #expect(try issues(of: withPreview) == [])
    #expect(try issues(of: withPreview.prefix(withPreview.count - 2)) == [.imageTruncated])
}

@Test func whatIsNoImageIsDamaged() throws {
    var numbers = SeededNumbers(state: 11)
    let noise = Data((0..<20_000).map { _ in UInt8.random(in: .min ... .max, using: &numbers) })
    #expect(try issues(of: noise) == [.fileDamaged])
    #expect(try issues(of: Data("not a picture".utf8)) == [.fileDamaged])
    #expect(try issues(of: Data()) == [.fileDamaged])

    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    #expect(checkImage(folder) == [.fileDamaged])
    #expect(checkImage(folder.appendingPathComponent("gone.png")) == [.fileDamaged])
    // A FIFO with no writer must not hang the check.
    let fifo = folder.appendingPathComponent("pipe.png")
    try #require(fifo.withUnsafeFileSystemRepresentation { $0.map { mkfifo($0, 0o600) } ?? -1 } == 0)
    #expect(checkImage(fifo) == [.fileDamaged])
}

@Test func aPNGWithoutEndOrWithEndlessPartsIsFoundOut() throws {
    let whole = try TestPictures.file(.png)
    // All chunks whole, only `IEND` is missing.
    #expect(try issues(of: whole.prefix(whole.count - 12)) == [.imageTruncated])

    var limits = LibraryLimits()
    limits.structureParts = 1
    #expect(try issues(of: whole, limits: limits) == [.fileDamaged])
}

@Test func aHugeImageIsFoundByItsHeader() throws {
    #expect(try issues(of: TestPictures.pngClaiming(width: 12_000, height: 9_000)) == [.imageHuge])
    // Sizes that overflow when multiplied.
    let absurd = try issues(of: TestPictures.pngClaiming(width: .max, height: .max))
    #expect(absurd == [.fileDamaged] || absurd == [.imageHuge], "\(absurd.map(\.id))")
}

@Test func hugeBeginsAboveTheLimit() throws {
    let data = try TestPictures.file(.png, pictures: [TestPictures.picture(width: 200, height: 100)])
    var limits = LibraryLimits()
    #expect(limits.imageHugePixels == 100_000_000)
    limits.imageHugePixels = 20_000
    #expect(try issues(of: data, limits: limits) == [])
    limits.imageHugePixels = 19_999
    #expect(try issues(of: data, limits: limits) == [.imageHuge])
}

/// A red picture and then a green one, drawn by the player as on the stage.
@Test @MainActor func onlyTheFirstOfSeveralPicturesIsShown() async throws {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    func context(_ side: Int) throws -> CGContext {
        try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                               bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    }
    let pictures = try [(1.0, 0.0), (0, 1)].map { red, green in
        let canvas = try context(32)
        canvas.setFillColor(CGColor(srgbRed: red, green: green, blue: 0, alpha: 1))
        canvas.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        return try #require(canvas.makeImage())
    }
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }

    for (type, ext) in [(UTType.gif, "gif"), (.tiff, "tiff")] {
        let url = try file(TestPictures.file(type, pictures: pictures), in: folder, as: ext)
        #expect(checkImage(url) == [.imageAnimated])

        let player = PagedPlayer.images(url: url, outputSize: CGSize(width: 32, height: 32))
        defer { player.stop() }
        try await player.preload()
        #expect(player.slideCount == 1)
        let shown = try context(1)
        shown.draw(try #require(await player.image(for: 1, maxPixelSize: 32)),
                   in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let pixel = try #require(shown.data).assumingMemoryBound(to: UInt8.self)
        #expect(pixel[0] > 200 && pixel[1] < 60, "\(ext): red \(pixel[0]), green \(pixel[1])")
    }
}

@Test(.timeLimit(.minutes(1)))
func mutatedPNGsNeverTrap() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let whole = try TestPictures.file(.png, pictures: [TestPictures.picture(width: 32, height: 32)])
    var numbers = SeededNumbers(state: 500)
    let url = folder.appendingPathComponent("mutated.png")
    let limits = LibraryLimits()
    let began = ContinuousClock.now
    for _ in 0..<500 {
        try mutated(whole, using: &numbers).write(to: url)
        let found = checkImage(url)
        #expect(found.allSatisfy { [.fileDamaged, .imageTruncated, .imageHuge, .imageAnimated].contains($0) })
    }
    #expect(ContinuousClock.now - began < .seconds(limits.openSeconds))
}
