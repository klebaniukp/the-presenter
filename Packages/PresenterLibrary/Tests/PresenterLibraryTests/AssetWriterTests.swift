import CoreGraphics
import CoreText
import Foundation
import ImageIO
import os
import PresenterCore
import Testing
@testable import PresenterLibrary
@testable import PresenterPlayers

// MARK: Fixtures

private struct FixtureFailed: Error {}

struct Colour: CustomStringConvertible {
    var red: Int, green: Int, blue: Int
    static let red = Colour(red: 255, green: 0, blue: 0)
    static let green = Colour(red: 0, green: 255, blue: 0)
    static let blue = Colour(red: 0, green: 0, blue: 255)
    static let white = Colour(red: 255, green: 255, blue: 255)
    static let black = Colour(red: 0, green: 0, blue: 0)
    static let magenta = Colour(red: 255, green: 0, blue: 255) // the notes half
    var description: String { "(\(red), \(green), \(blue))" }
    var cg: CGColor { CGColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1) }

    /// Wide enough for JPEG, narrow enough to tell these colours apart.
    func isClose(to other: Colour, tolerance: Int = 40) -> Bool {
        abs(red - other.red) <= tolerance && abs(green - other.green) <= tolerance && abs(blue - other.blue) <= tolerance
    }
}

/// The pixels of a picture as sRGB, origin top left.
struct Pixels: CustomReflectable {
    let width: Int, height: Int
    private let bytes: [UInt8]

    /// A failed expectation describes its values: millions of bytes would take minutes.
    var customMirror: Mirror { Mirror(self, children: ["width": width, "height": height]) }

    init(_ image: CGImage) throws {
        width = image.width
        height = image.height
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: space,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let data = try #require(context.data)
        bytes = [UInt8](UnsafeRawBufferPointer(start: data, count: width * height * 4))
    }

    subscript(x: Int, y: Int) -> Colour {
        let start = (y * width + x) * 4
        return Colour(red: Int(bytes[start]), green: Int(bytes[start + 1]), blue: Int(bytes[start + 2]))
    }

    /// Top left, top right, bottom left, bottom right, a little inside.
    var corners: [Colour] {
        let x = width / 8, y = height / 8
        return [self[x, y], self[width - 1 - x, y], self[x, height - 1 - y], self[width - 1 - x, height - 1 - y]]
    }

    var centre: Colour { self[width / 2, height / 2] }

    func contains(_ colour: Colour, tolerance: Int) -> Bool {
        stride(from: 0, to: bytes.count, by: 4).contains {
            Colour(red: Int(bytes[$0]), green: Int(bytes[$0 + 1]), blue: Int(bytes[$0 + 2]))
                .isClose(to: colour, tolerance: tolerance)
        }
    }
}

func picture(at url: URL) throws -> CGImage {
    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil), "no picture \(url.lastPathComponent)")
    return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
}

private func solid(_ colour: Colour, width: Int = 320, height: Int = 180) throws -> CGImage {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(colour.cg)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return try #require(context.makeImage())
}

/// Quarters of `rect`, in this order: top left, top right, bottom left, bottom right.
private func quarters(_ colours: [Colour], in rect: CGRect, on context: CGContext) {
    let width = rect.width / 2, height = rect.height / 2
    for (colour, x, y) in [(colours[0], 0.0, height), (colours[1], width, height), (colours[2], 0, 0), (colours[3], width, 0)] {
        context.setFillColor(colour.cg)
        context.fill(CGRect(x: rect.minX + x, y: rect.minY + y, width: width, height: height))
    }
}

private func writeText(_ text: String, at point: CGPoint, on context: CGContext) {
    let font = CTFontCreateWithName("Helvetica" as CFString, 10, nil)
    let attributes = [NSAttributedString.Key(kCTFontAttributeName as String): font]
    context.setFillColor(Colour.black.cg)
    context.textPosition = point
    CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes)), context)
}

private let slideColours: [Colour] = [.red, .green, .blue, .white]

/// A folder for one test with `source/` and `work/`, removed after it.
struct Bench {
    let root: URL
    var source: URL { root.appendingPathComponent("source", isDirectory: true) }
    var work: URL { root.appendingPathComponent("work", isDirectory: true) }
    var safe: URL { work.appendingPathComponent("safe", isDirectory: true) }
    var thumbs: URL { work.appendingPathComponent("thumbs", isDirectory: true) }

    init() throws {
        root = try temporaryFolder()
        for folder in [source, work] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    /// Everything below `folder`, as paths inside it.
    func tree(_ folder: URL? = nil) throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: (folder ?? work).path(percentEncoded: false)).sorted()
    }

    func mode(_ path: String) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: work.appendingPathComponent(path).path)
        return try #require(attributes[.posixPermissions] as? Int)
    }

    func manifest() throws -> SafeModeManifest { try #require(SafeModeManifest.read(in: safe)) }

    // MARK: Decks

    func pdf(_ name: String = "deck.pdf", pages: Int = 1, size: CGSize = CGSize(width: 320, height: 180),
             password: String? = nil, draw: (Int, CGContext) -> Void = { _, _ in }) throws -> URL {
        let url = source.appendingPathComponent(name)
        var box = CGRect(origin: .zero, size: size)
        var info: [CFString: Any] = [:]
        if let password {
            info[kCGPDFContextUserPassword] = password
            info[kCGPDFContextOwnerPassword] = password
        }
        guard let context = CGContext(url as CFURL, mediaBox: &box, info as CFDictionary) else { throw FixtureFailed() }
        for page in 1...pages {
            context.beginPDFPage(nil)
            draw(page, context)
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    /// Pages given as their dictionaries' entries, and objects after them, for what no writer makes.
    func rawPDF(_ name: String = "raw.pdf", pages: [String], objects: [String] = [],
                catalog: String = "") throws -> URL {
        let kids = pages.indices.map { "\($0 + 3) 0 R" }.joined(separator: " ")
        let all = ["<< /Type /Catalog /Pages 2 0 R \(catalog) >>", "<< /Type /Pages /Kids [\(kids)] /Count \(pages.count) >>"]
            + pages.map { "<< /Type /Page /Parent 2 0 R \($0) >>" } + objects
        var text = "%PDF-1.4\n"
        var table = "xref\n0 \(all.count + 1)\n0000000000 65535 f \n"
        for (index, object) in all.enumerated() {
            table += String(format: "%010d 00000 n \n", text.utf8.count)
            text += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let start = text.utf8.count
        text += table + "trailer\n<< /Size \(all.count + 1) /Root 1 0 R >>\nstartxref\n\(start)\n%%EOF\n"
        let url = source.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// A folder of images as the importer stores it: 0001.<ext>, 0002.<ext> ...
    func images(_ files: [(Data, String)]) throws -> URL {
        let folder = source.appendingPathComponent("deck-images", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for (index, (data, ext)) in files.enumerated() {
            try data.write(to: folder.appendingPathComponent(String(format: "%04d.%@", index + 1, ext)))
        }
        return folder
    }

    fileprivate func png(_ colour: Colour) throws -> (Data, String) { (try TestPictures.file(.png, pictures: [solid(colour)]), "png") }
}

/// The memory of the process at this moment: its footprint, which also counts what macOS has compressed. The resident
/// size does not, and text packs well.
private func memoryFootprint() -> Int64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let port = task_self_trap()
    defer { mach_port_deallocate(port, port) }
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(port, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    #expect(result == KERN_SUCCESS)
    return Int64(info.phys_footprint)
}

extension PDFPageSource {
    /// Of the thread this actor runs on.
    fileprivate func drawingThreadQoS() -> qos_class_t { qos_class_self() }
}

private let goodPage = "/MediaBox [0 0 320 180]"
private let brokenPage = "/MediaBox [0 0 0 0]" // PDFKit opens it and has nothing to draw

// MARK: Players

/// A player as the writer sees it: a real one behind it, or none, with delays and hangs put in.
@MainActor private final class ProbePlayer: DrawingPlayer {
    let real: (any DrawingPlayer)?
    var fakeSlides = 3
    var fakeError: PlayerError?
    var delays: [Int: Double] = [:]
    var hangs: Set<Int> = [] // slide numbers; 0: preload
    var hangingNotes: Set<Int> = [] // slide numbers
    private(set) var stops = 0
    private(set) var wasMutedAtPreload = false
    private(set) var drawn: [Int] = []
    private var held: [CheckedContinuation<Void, Never>] = []

    var isMuted = false { didSet { real?.isMuted = isMuted } }
    var slideCount: Int? { real.map(\.slideCount) ?? (fakeError == nil ? fakeSlides : nil) }

    init(real: (any DrawingPlayer)?) { self.real = real }

    private func hang() async { await withCheckedContinuation { held.append($0) } }

    func preload() async throws(PlayerError) {
        wasMutedAtPreload = isMuted && (real?.isMuted ?? true)
        if hangs.contains(0) { await hang() }
        if let real { try await real.preload() } else if let fakeError { throw fakeError }
    }

    func image(for slide: Int, maxPixelSize: Int) async -> CGImage? {
        drawn.append(slide)
        if hangs.contains(slide) { await hang() }
        if let delay = delays[slide] { try? await Task.sleep(for: .seconds(delay)) }
        if let real { return await real.image(for: slide, maxPixelSize: maxPixelSize) }
        return try? solid(.blue)
    }

    func notes(for slide: Int) async -> String? {
        if hangingNotes.contains(slide) { await hang() }
        return await real?.notes(for: slide)
    }

    func stop() {
        stops += 1
        real?.stop()
        let waiting = held
        held = []
        for one in waiting { one.resume() }
    }
}

@MainActor private final class Players {
    private(set) var made: [ProbePlayer] = []
    var isFake = false
    var prepare: (ProbePlayer) -> Void = { _ in }

    func make(kind: ItemKind, url: URL, notes: PDFNotesPlacement?, limits: LibraryLimits) -> any DrawingPlayer {
        let player = ProbePlayer(real: isFake ? nil : AssetWriter.player(kind: kind, url: url, notes: notes, limits: limits))
        prepare(player)
        made.append(player)
        return player
    }

    var stops: [Int] { made.map { $0.stops } }
    var drawn: [Int] { made.first?.drawn ?? [] }

    func hasReached(_ hang: Int) -> Bool { !made.isEmpty && (hang == 0 || drawn.contains(hang)) }

    /// Each player that was made was stopped, once, and was muted when it began.
    var wereAllStopped: Bool { !made.isEmpty && made.allSatisfy { $0.stops == 1 && $0.wasMutedAtPreload } }
}

private func writer(_ players: Players? = nil, limits: LibraryLimits = LibraryLimits()) -> AssetWriter {
    var writer = AssetWriter(limits: limits, abandoned: AbandonedWork())
    if let players { writer.makePlayer = { players.make(kind: $0, url: $1, notes: $2, limits: $3) } }
    return writer
}

private final class Progress: Sendable {
    private let values = OSAllocatedUnfairLock(initialState: [Double]())
    var all: [Double] { values.withLock { $0 } }
    func add(_ value: Double) { values.withLock { $0.append(value) } }
}

private func job(_ kind: ItemKind, _ content: URL, _ bench: Bench, notes: PDFNotesPlacement? = nil,
                 progress: @escaping @Sendable (Double) -> Void = { _ in }) -> ProcessingJob {
    ProcessingJob(kind: kind, content: content, work: bench.work, pdfNotes: notes, progress: progress)
}

private func summary(_ outcome: ProcessingOutcome) -> [String] {
    outcome.report.issues.map { "\($0.id) \($0.severity) \($0.slides)" }
}

// MARK: Tests

/// Serialized: the players of these tests use the main actor, which the last one measures.
@Suite(.serialized, .timeLimit(.minutes(3))) struct AssetWriterTests {
    @Test(arguments: PDFNotesPlacement.allCases)
    func theNotesHalfIsInNoPictureAndItsTextIsInTheManifest(side: PDFNotesPlacement) async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let beside = side == .left || side == .right
        let size = beside ? CGSize(width: 640, height: 180) : CGSize(width: 320, height: 360)
        let whole = CGRect(origin: .zero, size: size)
        // Origin bottom left: "top" is the upper half.
        let edge: CGRectEdge = switch side {
        case .right: .maxXEdge
        case .left: .minXEdge
        case .top: .maxYEdge
        case .bottom: .minYEdge
        }
        let halves = whole.divided(atDistance: (beside ? size.width : size.height) / 2, from: edge)
        let url = try bench.pdf(size: size) { _, context in
            context.setFillColor(Colour.magenta.cg)
            context.fill(halves.slice)
            writeText("secret remark", at: CGPoint(x: halves.slice.minX + 20, y: halves.slice.midY), on: context)
            quarters(slideColours, in: halves.remainder, on: context)
        }

        let outcome = try await writer().process(job(.pdf, url, bench, notes: side))

        #expect(summary(outcome) == [])
        #expect(outcome.safe == .folder)
        for (folder, longest) in [(bench.safe, 3840), (bench.thumbs, 480)] {
            let pixels = try Pixels(picture(at: folder.appendingPathComponent("0001.jpg")))
            #expect((pixels.width, pixels.height) == (longest, longest * 9 / 16))
            #expect(!pixels.contains(.magenta, tolerance: 120))
            #expect(zip(pixels.corners, slideColours).allSatisfy { $0.isClose(to: $1) }, "\(pixels.corners)")
        }
        #expect(try bench.manifest().slides.map(\.notes) == ["secret remark"])
    }

    @Test func theSafeFolderPlaysAndShowsTheSamePictures() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let pages: [[Colour]] = [slideColours, [.blue, .red, .white, .green], [.white, .blue, .green, .red]]
        let url = try bench.pdf(pages: 3) { page, context in
            quarters(pages[page - 1], in: CGRect(x: 0, y: 0, width: 320, height: 180), on: context)
        }
        let progress = Progress()

        let outcome = try await writer().process(job(.pdf, url, bench) { progress.add($0) })

        #expect(summary(outcome) == [])
        #expect(outcome.report.isComplete && outcome.report.result.status == .green)
        #expect(outcome.safe == .folder)
        #expect((outcome.slideCount, outcome.safeSlideCount, outcome.thumbnailCount) == (3, 3, 3))
        #expect(progress.all == [1.0 / 3, 2.0 / 3, 1])
        #expect(try bench.tree() == ["safe", "safe/0001.jpg", "safe/0002.jpg", "safe/0003.jpg", "safe/manifest.json",
                                     "thumbs", "thumbs/0001.jpg", "thumbs/0002.jpg", "thumbs/0003.jpg"])
        for path in try bench.tree() {
            #expect(try bench.mode(path) == (path.contains(".") ? 0o600 : 0o700), "\(path)")
        }
        let manifest = try bench.manifest()
        #expect(manifest.version == 1)
        #expect(manifest.slides.map(\.image) == ["0001.jpg", "0002.jpg", "0003.jpg"])

        let player = await PagedPlayer.safeMode(url: bench.safe, outputSize: CGSize(width: 320, height: 180))
        try await player.preload()
        #expect(await player.slideCount == 3)
        for page in 1...3 {
            let image = try #require(await player.image(for: page, maxPixelSize: 320))
            let shown = try Pixels(image).corners
            #expect(zip(shown, pages[page - 1]).allSatisfy { $0.isClose(to: $1) }, "page \(page): \(shown)")
        }
        await player.stop()
    }

    @Test func nothingIsWrittenOutsideTheWorkFolder() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.pdf(pages: 2)
        let before = try bench.tree(bench.root)
        _ = try await writer().process(job(.pdf, url, bench))
        let added = Set(try bench.tree(bench.root)).subtracting(before)
        #expect(!added.isEmpty && added.allSatisfy { $0.hasPrefix("work/") })
        #expect(Set(before).isSubset(of: try bench.tree(bench.root)))
    }

    @Test(arguments: [1, 3]) func imagesGetThumbnailsAndNoCopy(count: Int) async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let colours = Array([Colour.red, .green, .blue].prefix(count))
        let content = try bench.images(colours.map { try bench.png($0) })
        let players = await Players()

        let outcome = try await writer(players).process(job(.images, content, bench))

        #expect(summary(outcome) == [])
        #expect(outcome.report.isComplete)
        #expect(outcome.safe == .content)
        #expect((outcome.slideCount, outcome.safeSlideCount, outcome.thumbnailCount) == (count, count, count))
        #expect(try bench.tree() == ["thumbs"] + (1...count).map { "thumbs/000\($0).jpg" })
        for (index, colour) in colours.enumerated() {
            let thumbnail = try Pixels(picture(at: bench.thumbs.appendingPathComponent("000\(index + 1).jpg")))
            #expect((thumbnail.width, thumbnail.height) == (320, 180)) // never enlarged
            #expect(thumbnail.centre.isClose(to: colour))
        }
        #expect(await players.wereAllStopped)
    }

    @Test func aVideoGetsOneStillOfItsFirstFrame() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        // The first frame comes half a second in: a still of the start of the file would be black.
        let url = try await TestMovie(folder: bench.source).clip(lead: 0.5)
        let players = await Players()
        let progress = Progress()

        let outcome = try await writer(players).process(job(.video, url, bench) { progress.add($0) })

        #expect(summary(outcome) == [])
        #expect(outcome.report.isComplete)
        #expect(outcome.safe == .folder)
        #expect((outcome.slideCount, outcome.safeSlideCount, outcome.thumbnailCount) == (1, 1, 1))
        #expect(progress.all == [1])
        #expect(try bench.tree() == ["safe", "safe/0001.jpg", "safe/manifest.json", "thumbs", "thumbs/0001.jpg"])
        #expect(try bench.manifest() == SafeModeManifest(slides: [.init(image: "0001.jpg")]))
        for folder in [bench.safe, bench.thumbs] {
            let still = try Pixels(picture(at: folder.appendingPathComponent("0001.jpg")))
            #expect((still.width, still.height) == (64, 64))
            // The first frame is a dark grey, 40 of 255 as written.
            #expect(still.centre.isClose(to: Colour(red: 40, green: 40, blue: 40), tolerance: 20), "\(still.centre)")
        }
        #expect(await players.wereAllStopped)
    }

    // MARK: Files that cannot be shown

    @Test func aPDFWithAPasswordIsRefused() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.pdf(password: "open sesame")
        let players = await Players()

        let outcome = try await writer(players).process(job(.pdf, url, bench))

        #expect(summary(outcome) == ["file.password red []"])
        #expect(outcome.report.isComplete && outcome.slideCount == nil)
        #expect((outcome.safe, outcome.thumbnailCount) == (.none, 0))
        #expect(try bench.tree() == [])
        #expect(await players.wereAllStopped)
    }

    @Test(arguments: [ItemKind.pdf, .images, .video]) func aDamagedFileIsRed(kind: ItemKind) async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let noise = Data("this is not what its name says".utf8)
        let url: URL
        if kind == .images {
            url = try bench.images([(noise, "png"), (noise, "png")])
        } else {
            url = bench.source.appendingPathComponent(kind == .pdf ? "deck.pdf" : "deck.mov")
            try noise.write(to: url)
        }
        let players = await Players()

        let outcome = try await writer(players).process(job(kind, url, bench))

        let expected: [ItemKind: [String]] = [.pdf: ["file.damaged red []"], .images: ["page.unreadable red [1, 2]"],
                                              .video: ["video.unplayable red []"]]
        #expect(summary(outcome) == expected[kind])
        #expect(outcome.report.isComplete)
        #expect(outcome.safe == (kind == .images ? .content : SafePlacement.none))
        #expect(!(try bench.tree()).contains { $0.hasPrefix("safe") })
        #expect(await players.wereAllStopped)
    }

    @Test(arguments: [1, 2]) func anUnreadablePageIsBlackAndTheRestIsKept(broken: Int) async throws {
        let bench = try Bench()
        defer { bench.remove() }
        // Page 1 is the start page: the player's preload fails, but the file opened.
        let url = try bench.rawPDF(pages: (1...3).map { $0 == broken ? brokenPage : goodPage })

        let outcome = try await writer().process(job(.pdf, url, bench))

        // The good pages have nothing on them.
        #expect(summary(outcome) == ["page.unreadable amber [\(broken)]"])
        #expect(outcome.report.isComplete)
        #expect(outcome.safe == .folder)
        #expect((outcome.slideCount, outcome.safeSlideCount, outcome.thumbnailCount) == (3, 3, 3))
        for folder in [bench.safe, bench.thumbs] {
            #expect(try Pixels(picture(at: folder.appendingPathComponent("000\(broken).jpg"))).centre.isClose(to: .black))
            #expect(try Pixels(picture(at: folder.appendingPathComponent("0003.jpg"))).centre.isClose(to: .white))
        }
    }

    @Test func aPDFWithNoReadablePageHasNoCopy() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.rawPDF(pages: [brokenPage, brokenPage])

        let outcome = try await writer().process(job(.pdf, url, bench))

        #expect(summary(outcome) == ["page.unreadable red [1, 2]", "assets.missing amber []"])
        #expect((outcome.safe, outcome.safeSlideCount, outcome.thumbnailCount) == (.none, 0, 2))
        #expect(!(try bench.tree()).contains { $0.hasPrefix("safe") })
    }

    // MARK: PDF rows

    @Test func widePagesAreReportedUntilTheNotesSideIsChosen() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.pdf(pages: 2, size: CGSize(width: 460, height: 200)) { _, context in
            quarters(slideColours, in: CGRect(x: 0, y: 0, width: 460, height: 200), on: context)
        }
        let outcome = try await writer().process(job(.pdf, url, bench))
        #expect(summary(outcome) == ["pdf.wide amber []"])
        #expect(outcome.safe == .folder)
    }

    @Test func whitePagesAreBlankAndOneMarkIsNot() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let blank = try bench.pdf("blank.pdf", pages: 2)
        #expect(summary(try await writer().process(job(.pdf, blank, bench))) == ["pdf.blank amber []"])

        let other = try Bench()
        defer { other.remove() }
        let marked = try other.pdf("marked.pdf", pages: 2) { page, context in
            if page == 2 { writeText(".", at: CGPoint(x: 100, y: 100), on: context) }
        }
        #expect(summary(try await writer().process(job(.pdf, marked, other))) == [])
    }

    @Test func commentsAreANoteAndBecomeSpeakerNotes() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.rawPDF(pages: [goodPage, goodPage + " /Annots [5 0 R]"], objects: [
            "<< /Type /Annot /Subtype /Text /Rect [10 10 30 30] /Contents (say hello) >>",
        ])

        let outcome = try await writer().process(job(.pdf, url, bench))

        #expect(summary(outcome).contains("pdf.comments note [2]"))
        #expect(try bench.manifest().slides.map(\.notes) == [nil, "say hello"])
    }

    // MARK: Speaker notes

    /// `pages` pages that all list one comment.
    private func commented(_ bench: Bench, pages: Int, text: String) throws -> URL {
        try bench.rawPDF(pages: Array(repeating: goodPage + " /Annots [\(pages + 3) 0 R]", count: pages), objects: [
            "<< /Type /Annot /Subtype /Text /Rect [10 10 30 30] /Contents (\(text)) >>",
        ])
    }

    /// 100 pages with one comment of 4 MB: without the limits the writer holds half a gigabyte. Measured in a process of
    /// its own: memory that other tests have freed is used again and would hide the growth.
    @Test func aLargeCommentSharedByManyPagesIsCutAndNotHeld() async {
        await #expect(processExitsWith: .success) { try await AssetWriterTests.writeSharedComment() }
    }

    private static func writeSharedComment() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try AssetWriterTests().commented(bench, pages: 100, text: String(repeating: "note ", count: 800_000))
        var limits = LibraryLimits()
        limits.safeSide = 480 // the pictures are not what is measured
        let before = memoryFootprint()
        let most = OSAllocatedUnfairLock(initialState: before)

        let outcome = try await writer(limits: limits).process(job(.pdf, url, bench) { _ in
            let now = memoryFootprint()
            most.withLock { $0 = max($0, now) }
        })

        let growth = most.withLock { $0 } - before
        print("100 pages sharing a 4 MB comment: memory grew by \(growth / 1_000_000) MB")
        #expect(growth < 250_000_000)
        let all = Array(1...100)
        #expect(summary(outcome) == ["pdf.blank amber []", "pdf.notes-shortened amber \(all)",
                                     "pdf.comments note \(all)"])
        #expect(outcome.safe == .folder && outcome.safeSlideCount == 100)
        let notes = try bench.manifest().slides.map { $0.notes?.utf8.count }
        #expect(notes == Array(repeating: limits.slideNoteBytes, count: 100))
        let manifest = try Data(contentsOf: bench.safe.appendingPathComponent(SafeModeManifest.fileName))
        #expect(manifest.count < 2_100_000)
    }

    @Test func notesAreCutAtTheLimitOfASlideAndOfTheDeck() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try commented(bench, pages: 3, text: "abcdefghij")
        var limits = LibraryLimits()
        limits.slideNoteBytes = 8
        limits.deckNoteBytes = 12

        let outcome = try await writer(limits: limits).process(job(.pdf, url, bench))

        #expect(try bench.manifest().slides.map(\.notes) == ["abcdefgh", "abcd", nil])
        // A slide whose note found no room still counts as one with a comment.
        #expect(summary(outcome) == ["pdf.blank amber []", "pdf.notes-shortened amber [1, 2, 3]",
                                     "pdf.comments note [1, 2, 3]"])
        #expect(outcome.safe == .folder)

        let other = try Bench()
        defer { other.remove() }
        let whole = try await writer().process(job(.pdf, try commented(other, pages: 2, text: "abcdefghij"), other))
        #expect(summary(whole) == ["pdf.blank amber []", "pdf.comments note [1, 2]"])
        #expect(try other.manifest().slides.map(\.notes) == ["abcdefghij", "abcdefghij"])
    }

    // MARK: The deck's time

    @Test(arguments: [ItemKind.pdf, .images]) func aDeckOverItsTimeIsOnlyPartlyPrepared(kind: ItemKind) async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = kind == .pdf
            ? try bench.pdf(pages: 6) { _, context in writeText("x", at: CGPoint(x: 100, y: 100), on: context) }
            : try bench.images((0..<6).map { _ in try bench.png(.red) })
        var limits = LibraryLimits()
        limits.deckSeconds = 5
        let players = await Players()
        await MainActor.run { players.prepare = { $0.delays = [3: 5.5] } } // the third slide uses up the time

        let outcome = try await writer(players, limits: limits).process(job(kind, url, bench))

        #expect(summary(outcome) == ["page.slow amber [3]", "deck.partly-checked amber []"]
            + (kind == .pdf ? ["assets.missing amber []"] : []))
        #expect(!outcome.report.isComplete)
        #expect(outcome.safe == (kind == .images ? .content : SafePlacement.none))
        #expect((outcome.slideCount, outcome.thumbnailCount) == (6, 3))
        #expect(try bench.tree() == ["thumbs", "thumbs/0001.jpg", "thumbs/0002.jpg", "thumbs/0003.jpg"])
        #expect(await players.drawn == [1, 2, 3])
        #expect(await players.wereAllStopped)
    }

    // MARK: Priority

    @Test @MainActor func theLibraryDrawsPDFPagesBelowTheShow() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let player = AssetWriter.player(kind: .pdf, url: try bench.pdf(), notes: nil, limits: LibraryLimits())
        defer { player.stop() }
        let source = try #require(Mirror(reflecting: player).descendant("source") as? PDFPageSource)

        #expect(source.queue.qos == .utility)
        // As the thread that draws has it, from a task of the priority the library's jobs have. Awaiting the task's
        // value would raise its priority to the test's.
        let running = await withCheckedContinuation { answer in
            _ = Task.detached(priority: .utility) { answer.resume(returning: await source.drawingThreadQoS()) }
        }
        #expect(running == QOS_CLASS_UTILITY)
    }

    // MARK: Image rows

    @Test func imageProblemsNameTheirSlides() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let photo = try TestPictures.file(.jpeg, pictures: [solid(.green)])
        let animated = try TestPictures.file(.gif, pictures: [solid(.red), solid(.blue)])
        let content = try bench.images([
            (photo, "jpg"),
            (Data("not a picture".utf8), "png"),
            (photo.dropLast(2), "jpg"), // the end marker is gone
            (animated, "gif"),
            (try TestPictures.file(.png, pictures: [solid(.blue, width: 400, height: 300)]), "png"),
        ])
        var limits = LibraryLimits()
        limits.imageHugePixels = 100_000

        let outcome = try await writer(limits: limits).process(job(.images, content, bench))

        #expect(summary(outcome) == ["page.unreadable amber [2]", "image.truncated amber [3]", "image.huge amber [5]",
                                     "image.animated amber [4]"])
        #expect(outcome.safe == .content)
        #expect(outcome.thumbnailCount == 5)
        #expect(try Pixels(picture(at: bench.thumbs.appendingPathComponent("0002.jpg"))).centre.isClose(to: .black))
    }

    // MARK: Time

    @Test func aSlowPageIsReported() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        var limits = LibraryLimits()
        limits.slowPageSeconds = 1
        let players = await Players()
        await MainActor.run {
            players.isFake = true
            players.prepare = { $0.delays = [2: 1.2] }
        }

        let outcome = try await writer(players, limits: limits).process(job(.images, bench.source, bench))

        #expect(summary(outcome) == ["page.slow amber [2]"])
        #expect(await players.wereAllStopped)
    }

    @Test(arguments: [false, true]) func aHungPageEndsTheCheck(inNotes: Bool) async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.pdf(pages: 4)
        var limits = LibraryLimits()
        limits.pageSeconds = 5 // only the hang may reach it, also on a busy Mac
        limits.slowPageSeconds = 5
        let players = await Players()
        await MainActor.run {
            players.prepare = { if inNotes { $0.hangingNotes = [3] } else { $0.hangs = [3] } }
        }

        let outcome = try await writer(players, limits: limits).process(job(.pdf, url, bench))

        #expect(summary(outcome) == ["check.timeout red []", "assets.missing amber []"])
        #expect(!outcome.report.isComplete)
        #expect((outcome.slideCount, outcome.safe, outcome.safeSlideCount, outcome.thumbnailCount) == (4, .none, 0, 2))
        #expect(try bench.tree() == ["thumbs", "thumbs/0001.jpg", "thumbs/0002.jpg"])
        #expect(await players.wereAllStopped)
        #expect(await players.drawn == [1, 2, 3])
    }

    @Test(arguments: [ItemKind.pdf, .video]) func aHungOpenEndsTheCheck(kind: ItemKind) async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = kind == .pdf ? try bench.pdf() : try await TestMovie(folder: bench.source).clip()
        var limits = LibraryLimits()
        limits.openSeconds = 1
        let players = await Players()
        await MainActor.run { players.prepare = { $0.hangs = [0] } }

        let outcome = try await writer(players, limits: limits).process(job(kind, url, bench))

        #expect(summary(outcome) == ["check.timeout red []"])
        #expect(!outcome.report.isComplete && outcome.safe == .none)
        #expect(try bench.tree() == [])
        #expect(await players.wereAllStopped)
    }

    @Test(arguments: [(PlayerError.unsupported, "video.unplayable red []", true),
                      (PlayerError.tooSlow, "check.timeout red []", false)])
    func aPlayerThatRefusesAGoodLookingVideoIsReported(error: PlayerError, issue: String,
                                                       isComplete: Bool) async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try await TestMovie(folder: bench.source).clip()
        let players = await Players()
        await MainActor.run {
            players.isFake = true
            players.prepare = { $0.fakeError = error }
        }

        let outcome = try await writer(players).process(job(.video, url, bench))

        #expect(summary(outcome) == [issue])
        #expect(outcome.report.isComplete == isComplete)
        #expect(try bench.tree() == [])
        #expect(await players.stops == [1])
    }

    // MARK: Limits

    @Test func overThePageLimitThereIsNoCopyAndThumbnailsStop() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.pdf(pages: 3) { _, context in writeText("x", at: CGPoint(x: 100, y: 100), on: context) }
        var limits = LibraryLimits()
        limits.slides = 2
        let players = await Players()

        let outcome = try await writer(players, limits: limits).process(job(.pdf, url, bench))

        #expect(summary(outcome) == ["assets.missing amber []"])
        #expect(!outcome.report.isComplete)
        #expect((outcome.slideCount, outcome.safe, outcome.safeSlideCount, outcome.thumbnailCount) == (3, .none, 0, 2))
        #expect(try bench.tree() == ["thumbs", "thumbs/0001.jpg", "thumbs/0002.jpg"])
        #expect(await players.wereAllStopped)
    }

    @Test(arguments: [ItemKind.pdf, .video, .images]) func aFullDiskLeavesNoAssets(kind: ItemKind) async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url: URL = switch kind {
        case .pdf: try bench.pdf { _, context in writeText("x", at: CGPoint(x: 100, y: 100), on: context) }
        case .video: try await TestMovie(folder: bench.source).clip()
        default: try bench.images([try bench.png(.red)])
        }
        var full = writer()
        full.freeSpace = { [limits = full.limits] _ in limits.freeBytes } // nothing to spare

        let outcome = try await full.process(job(kind, url, bench))

        #expect(summary(outcome) == (kind == .images ? [] : ["assets.missing amber []"]))
        #expect(outcome.report.isComplete)
        #expect(outcome.safe == (kind == .images ? .content : SafePlacement.none))
        #expect(outcome.thumbnailCount == 0)
        #expect(try bench.tree() == [])
    }

    @Test func theLimitOfAnEntryEndsTheCopyAndKeepsWhatIsWhole() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.pdf(pages: 3) { _, context in
            quarters(slideColours, in: CGRect(x: 0, y: 0, width: 320, height: 180), on: context)
        }
        var limits = LibraryLimits()
        limits.assetBytes = 250_000 // a 4K page of four colours is about 130 kB

        let outcome = try await writer(limits: limits).process(job(.pdf, url, bench))

        #expect(summary(outcome) == ["assets.missing amber []"])
        #expect(outcome.safe == .none)
        #expect(!(try bench.tree()).contains { $0.hasPrefix("safe") })
        // Each page was looked at, so each has its thumbnail, though the copy ran out of room.
        #expect(outcome.thumbnailCount == 3)
        #expect(try bench.tree() == ["thumbs", "thumbs/0001.jpg", "thumbs/0002.jpg", "thumbs/0003.jpg"])
    }

    // MARK: Cancellation

    @Test(arguments: [ItemKind.pdf, .images]) func aCancelledRunLeavesNoSet(kind: ItemKind) async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = kind == .pdf ? try bench.pdf(pages: 5) : try bench.images((0..<5).map { _ in try bench.png(.red) })
        let players = await Players()
        let progress = Progress()
        let cancelling = job(kind, url, bench) { value in
            progress.add(value)
            if value >= 0.4 { withUnsafeCurrentTask { $0?.cancel() } } // after the second slide
        }

        let task = Task { try await writer(players).process(cancelling) }

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(progress.all == [0.2, 0.4])
        #expect(try bench.tree() == [])
        #expect(await players.wereAllStopped)
        #expect(await players.drawn == [1, 2])
    }

    @Test(arguments: [0, 2]) func aRunCancelledWhileThePlayerIsBusyStopsIt(hang: Int) async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.pdf(pages: 3)
        let players = await Players()
        await MainActor.run { players.prepare = { $0.hangs = [hang] } }
        let task = Task { try await writer(players).process(job(.pdf, url, bench)) }
        let end = ContinuousClock.now + .seconds(20)
        while await !players.hasReached(hang), ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(5))
        }

        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try bench.tree() == [])
        #expect(await players.stops == [1])
    }

    @Test func aCancelledVideoLeavesNothing() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try await TestMovie(folder: bench.source).clip()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await writer().process(job(.video, url, bench))
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try bench.tree() == [])
    }

    // MARK: What production gets

    @Test func byDefaultHeldThreadsAreCountedForTheWholeApp() {
        let writer = AssetWriter()
        #expect(writer.abandoned === AbandonedWork.shared)
        #expect(String(describing: writer.limits) == String(describing: LibraryLimits()))
    }

    // MARK: Folders in the way

    @Test func aCopyThatCannotBeStartedIsReportedMissing() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.pdf(pages: 2) { _, context in writeText("x", at: CGPoint(x: 100, y: 100), on: context) }
        try FileManager.default.createDirectory(at: bench.work.appendingPathComponent("safe.partial"),
                                                withIntermediateDirectories: false)

        let outcome = try await writer().process(job(.pdf, url, bench))

        #expect(summary(outcome) == ["assets.missing amber []"])
        #expect((outcome.safe, outcome.safeSlideCount, outcome.thumbnailCount) == (.none, 0, 2))
        #expect(try bench.tree() == ["thumbs", "thumbs/0001.jpg", "thumbs/0002.jpg"])
    }

    @Test func thumbnailsThatCannotBeNamedAreNotCounted() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.pdf(pages: 2) { _, context in writeText("x", at: CGPoint(x: 100, y: 100), on: context) }
        try FileManager.default.createDirectory(at: bench.thumbs, withIntermediateDirectories: false)
        try Data("old".utf8).write(to: bench.thumbs.appendingPathComponent("old.txt"))

        let outcome = try await writer().process(job(.pdf, url, bench))

        #expect(summary(outcome) == [])
        #expect((outcome.safe, outcome.thumbnailCount) == (.folder, 0))
        #expect(try bench.tree() == ["safe", "safe/0001.jpg", "safe/0002.jpg", "safe/manifest.json",
                                     "thumbs", "thumbs/old.txt"])
        #expect(try Data(contentsOf: bench.thumbs.appendingPathComponent("old.txt")) == Data("old".utf8))
    }

    @Test func aDiskThatFillsDuringPreparationLeavesNoPartialPicture() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.pdf(pages: 2) { _, context in writeText("x", at: CGPoint(x: 100, y: 100), on: context) }
        let writes = OSAllocatedUnfairLock(initialState: 0)
        var filling = writer()
        // The first slide's two files fit; from then on each write stops half way.
        filling.writeAsset = { handle, data in
            let number = writes.withLock {
                $0 += 1
                return $0
            }
            guard number > 2 else { return try handle.write(contentsOf: data) }
            try handle.write(contentsOf: data.prefix(data.count / 2))
            throw POSIXError(.ENOSPC)
        }

        let outcome = try await filling.process(job(.pdf, url, bench))

        #expect(summary(outcome) == ["assets.missing amber []"])
        #expect((outcome.safe, outcome.safeSlideCount, outcome.thumbnailCount) == (.none, 0, 1))
        #expect(try bench.tree() == ["thumbs", "thumbs/0001.jpg"])
    }

    // MARK: Nothing to draw

    @Test func aDeckOfAnEngineIsNotLookedAtHere() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let players = await Players()

        let outcome = try await writer(players).process(job(.powerpoint, bench.source, bench))

        #expect(summary(outcome) == [])
        #expect(!outcome.report.isComplete && outcome.safe == .none)
        #expect(await players.made.isEmpty)
        #expect(try bench.tree() == [])
    }

    // MARK: Video deadlines

    @Test func aVideoCheckOverItsTimeMakesNoPlayer() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try await TestMovie(folder: bench.source).clip()
        var limits = LibraryLimits()
        limits.openSeconds = 0
        let players = await Players()

        let outcome = try await writer(players, limits: limits).process(job(.video, url, bench))

        #expect(summary(outcome) == ["check.timeout red []"])
        #expect(!outcome.report.isComplete)
        #expect(await players.made.isEmpty)
        #expect(try bench.tree() == [])
    }

    @Test func aHungStillOfAVideoEndsTheCheck() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try await TestMovie(folder: bench.source).clip()
        var limits = LibraryLimits()
        limits.pageSeconds = 0.2 // the fake player never answers
        let players = await Players()
        await MainActor.run {
            players.isFake = true
            players.prepare = { $0.hangs = [1] }
        }

        let outcome = try await writer(players, limits: limits).process(job(.video, url, bench))

        #expect(summary(outcome) == ["check.timeout red []", "assets.missing amber []"])
        #expect(!outcome.report.isComplete)
        #expect((outcome.slideCount, outcome.safe, outcome.thumbnailCount) == (1, .none, 0))
        #expect(await players.drawn == [1])
        #expect(await players.stops == [1])
        #expect(try bench.tree() == [])
    }

    // MARK: Stalled image files

    @Test func aFolderThatIsNeverListedEndsTheCheck() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let gate = Gate()
        defer { gate.open() }
        var limits = LibraryLimits()
        limits.pageSeconds = 1
        let players = await Players()
        await MainActor.run { players.isFake = true }
        var stuck = writer(players, limits: limits)
        stuck.listImages = { _ in
            gate.wait()
            return []
        }

        let outcome = try await stuck.process(job(.images, bench.source, bench))

        #expect(summary(outcome) == ["check.timeout red []"])
        #expect(!outcome.report.isComplete && outcome.slideCount == nil && outcome.safe == .none)
        #expect(await players.drawn == [])
        #expect(await players.stops == [1])
        #expect(try bench.tree() == [])
    }

    @Test func anImageThatIsNeverReadEndsTheCheck() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let gate = Gate()
        defer { gate.open() }
        var limits = LibraryLimits()
        limits.pageSeconds = 1
        let players = await Players()
        await MainActor.run { players.isFake = true }
        var stuck = writer(players, limits: limits)
        stuck.listImages = { [$0.appendingPathComponent("0001.png")] }
        stuck.inspectImage = { _, _ in
            gate.wait()
            return []
        }

        let outcome = try await stuck.process(job(.images, bench.source, bench))

        #expect(summary(outcome) == ["check.timeout red []"])
        #expect(!outcome.report.isComplete)
        #expect((outcome.slideCount, outcome.safe, outcome.thumbnailCount) == (3, .content, 0))
        #expect(await players.drawn == [])
        #expect(await players.stops == [1])
        #expect(try bench.tree() == [])
    }

    @Test func aRunCancelledWhileAnImageIsReadLeavesNothing() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let gate = Gate()
        defer { gate.open() }
        let players = await Players()
        await MainActor.run { players.isFake = true }
        var stuck = writer(players) // with an `AbandonedWork` of its own
        stuck.listImages = { [$0.appendingPathComponent("0001.png")] }
        stuck.inspectImage = { _, _ in
            gate.wait()
            return []
        }
        let task = Task { [stuck] in try await stuck.process(job(.images, bench.source, bench)) }
        try await gate.waitUntilEntered()

        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
        // The gate gives up by itself, and a later check would then throw the same error. A read that is still held
        // shows that the cancel ended the wait.
        #expect(stuck.abandoned.count == 1)
        #expect(try bench.tree() == [])
        #expect(await players.stops == [1])
    }

    // MARK: Main actor

    @Test func aHundredPagesNeverHoldTheMainActor() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.pdf(pages: 100) { page, context in
            quarters(slideColours, in: CGRect(x: 0, y: 0, width: 320, height: 180), on: context)
            writeText("page \(page)", at: CGPoint(x: 100, y: 100), on: context)
        }
        var watched = writer()
        let onMain = OSAllocatedUnfairLock(initialState: (writes: 0, onMain: 0))
        watched.freeSpace = { folder in // asked before every file, by whoever writes it
            let isMain = Thread.isMainThread
            onMain.withLock { $0 = ($0.writes + 1, $0.onMain + (isMain ? 1 : 0)) }
            return try FileCopier.freeSpace(at: folder)
        }
        let beat = Task { @MainActor in
            var longest = Duration.zero
            var last = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(2))
                longest = max(longest, ContinuousClock.now - last)
                last = ContinuousClock.now
            }
            return longest
        }

        let began = ContinuousClock.now
        let outcome = try await watched.process(job(.pdf, url, bench))
        let took = ContinuousClock.now - began
        beat.cancel()
        let longest = await beat.value

        print("100 pages took \(took), longest wait of the main actor \(longest)")
        #expect(outcome.safeSlideCount == 100 && outcome.thumbnailCount == 100)
        #expect(onMain.withLock { $0 } == (201, 0))
        // Only catches a hang, so that a busy Mac passes; on a quiet one the printed figure should stay under 50 ms.
        #expect(longest < .milliseconds(250))
    }
}
