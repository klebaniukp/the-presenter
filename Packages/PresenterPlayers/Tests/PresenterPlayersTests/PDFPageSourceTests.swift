import AppKit
import Foundation
import PDFKit
import PresenterCore
import Testing
@testable import PresenterPlayers

/// Top left, top right, bottom left, bottom right.
private func corners(_ image: CGImage, inset: Int) throws -> [Pixel] {
    let pixels = try #require(PixelReader(image))
    let right = pixels.width - 1 - inset, bottom = pixels.height - 1 - inset
    return [pixels[inset, inset], pixels[right, inset], pixels[inset, bottom], pixels[right, bottom]]
}

private func expectColours(_ found: [Pixel], _ expected: [Pixel], sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(zip(found, expected).allSatisfy { $0.isClose(to: $1) }, "found \(found)", sourceLocation: sourceLocation)
}

/// Takes a point of the page as displayed to page space, for a page that will be shown turned by `rotation`.
private func pageTransform(rotation: Int, displayed: CGSize) -> CGAffineTransform {
    switch rotation {
    case 90: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: displayed.height, ty: 0)
    case 180: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: displayed.width, ty: displayed.height)
    case 270: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: displayed.width)
    default: .identity
    }
}

private let rotations = [0, 90, 180, 270]
private let quarterColours: [Pixel] = [.red, .green, .blue, .white]

@MainActor @Suite(.timeLimit(.minutes(1))) final class PDFPageSourceTests {
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("PresenterPDFTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func file(_ name: String = "deck.pdf") -> URL { folder.appendingPathComponent(name) }

    private func opened(_ url: URL, notes: PDFNotesPlacement? = nil) async throws -> PDFPageSource {
        let source = PDFPageSource(url: url, notes: notes)
        _ = try await source.open()
        return source
    }

    /// A 200 x 100 page with these annotations, as objects 4 onwards, written without appearance streams.
    private func annotatedPage(_ name: String, _ annotations: [String]) throws -> URL {
        let references = annotations.indices.map { "\($0 + 4) 0 R" }.joined(separator: " ")
        try TestPDFs.writeRaw(file(name), objects: [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] /Annots [\(references)] >>",
        ] + annotations)
        return file(name)
    }

    // MARK: Picture

    @Test(arguments: rotations, [false, true]) func rotationAndCropBoxAreHonoured(rotation: Int, cropped: Bool) async throws {
        let media = CGRect(x: 0, y: 0, width: 200, height: 100)
        let crop = CGRect(x: 30, y: 20, width: 150, height: 60)
        let url = file()
        try TestPDFs.write(url, media: media, crop: cropped ? crop : nil) { _, context in
            context.setFillColor(TestPDFs.colour(Pixel(red: 90, green: 90, blue: 90))) // outside the crop box
            context.fill(media)
            TestPDFs.drawQuarters(in: cropped ? crop : media, on: context)
        }
        if rotation != 0 { try TestPDFs.edit(url) { $0.page(at: 0)?.rotation = rotation } }
        let image = try await opened(url).render(1, fitting: PixelSize(width: 400, height: 400))

        let long = 400, short = cropped ? 160 : 200
        #expect((image.width, image.height) == (rotation % 180 == 0 ? (long, short) : (short, long)))
        // Turned clockwise.
        let expected: [Int: [Pixel]] = [0: quarterColours, 90: [.blue, .red, .white, .green],
                                        180: [.white, .blue, .green, .red], 270: [.green, .white, .red, .blue]]
        expectColours(try corners(image, inset: 3), try #require(expected[rotation]))
    }

    @Test func anEmptyPageIsWhitePaper() async throws {
        try TestPDFs.write(file(), media: CGRect(x: 0, y: 0, width: 20, height: 10))
        let image = try await opened(file()).render(1, fitting: PixelSize(width: 40, height: 40))
        expectColours(try corners(image, inset: 0), [.white, .white, .white, .white])
    }

    @Test func otherAnnotationsAreStillDrawnBesideAComment() async throws {
        try TestPDFs.write(file(), media: CGRect(x: 0, y: 0, width: 100, height: 100))
        try TestPDFs.edit(file()) { document in
            let square = PDFAnnotation(bounds: CGRect(x: 25, y: 25, width: 50, height: 50), forType: .square, withProperties: nil)
            square.color = .blue
            square.interiorColor = .blue
            document.page(at: 0)?.addAnnotation(square)
            let comment = PDFAnnotation(bounds: CGRect(x: 2, y: 2, width: 20, height: 20), forType: .text, withProperties: nil)
            comment.contents = "a comment"
            document.page(at: 0)?.addAnnotation(comment)
        }
        let image = try await opened(file()).render(1, fitting: PixelSize(width: 100, height: 100))
        let centre = try #require(PixelReader(image))[50, 50]
        #expect(centre.blue > 200 && centre.red < 60, "found \(centre)")
    }

    /// A popup saved open paints the comment's text on the page, not only an icon.
    @Test(arguments: [false, true]) func aCommentIsNotPaintedButStaysInTheNotes(open: Bool) async throws {
        let commented = try annotatedPage("commented.pdf", [
            "<< /Type /Annot /Subtype /Text /Rect [20 40 40 60] /Contents (ask about the budget) /Popup 5 0 R /Open \(open) >>",
            "<< /Type /Annot /Subtype /Popup /Rect [80 10 190 90] /Parent 4 0 R /Open \(open) >>",
        ])
        let source = try await opened(commented)
        let size = PixelSize(width: 200, height: 100)
        let image = try #require(PixelReader(try await source.render(1, fitting: size)))
        let bare = try #require(PixelReader(try await opened(annotatedPage("bare.pdf", [])).render(1, fitting: size)))

        let differing = (0..<image.height).reduce(0) { total, y in
            total + (0..<image.width).count { image[$0, y] != bare[$0, y] }
        }
        #expect((image.width, image.height) == (bare.width, bare.height) && differing == 0, "\(differing) pixels differ")
        #expect(await source.notes(for: 1) == "ask about the budget")
    }

    @Test func aHighlightIsDrawnWithoutItsOpenPopup() async throws {
        let url = try annotatedPage("highlight.pdf", [
            "<< /Type /Annot /Subtype /Highlight /Rect [20 40 40 60] /QuadPoints [20 60 40 60 20 40 40 40] /C [1 1 0] /Contents (not for the room) /Popup 5 0 R >>",
            "<< /Type /Annot /Subtype /Popup /Rect [80 10 190 90] /Parent 4 0 R /Open true >>",
        ])
        let image = try await opened(url).render(1, fitting: PixelSize(width: 200, height: 100))
        let pixels = try #require(PixelReader(image))
        let highlight = pixels[30, 50]
        #expect(highlight.red > 200 && highlight.green > 200 && highlight.blue < 100, "found \(highlight)")
        // The popup's rectangle, counted from the top left.
        let painted = (10..<90).reduce(0) { total, y in total + (80..<190).count { pixels[$0, y] != .white } }
        #expect(painted == 0, "\(painted) pixels of the popup")
    }

    @Test func aHugePageIsRenderedAtTheOutputSize() async throws {
        let media = CGRect(x: 0, y: 0, width: 14400, height: 14400)
        try TestPDFs.write(file(), media: media) { _, context in TestPDFs.drawQuarters(in: media, on: context) }
        let image = try await opened(file()).render(1, fitting: PixelSize(width: 1920, height: 1080))
        #expect((image.width, image.height) == (1080, 1080))
        expectColours(try corners(image, inset: 3), quarterColours) // the whole page, scaled down
    }

    // MARK: Notes beside the slide

    @Test(arguments: PDFNotesPlacement.allCases, rotations)
    func theAudienceGetsOnlyTheSlideHalf(placement: PDFNotesPlacement, rotation: Int) async throws {
        let beside = placement == .left || placement == .right
        let displayed = beside ? CGSize(width: 400, height: 100) : CGSize(width: 200, height: 200)
        let slide: CGRect, notes: CGRect
        switch placement {
        case .right: (slide, notes) = (CGRect(x: 0, y: 0, width: 200, height: 100), CGRect(x: 200, y: 0, width: 200, height: 100))
        case .left: (slide, notes) = (CGRect(x: 200, y: 0, width: 200, height: 100), CGRect(x: 0, y: 0, width: 200, height: 100))
        case .top: (slide, notes) = (CGRect(x: 0, y: 0, width: 200, height: 100), CGRect(x: 0, y: 100, width: 200, height: 100))
        case .bottom: (slide, notes) = (CGRect(x: 0, y: 100, width: 200, height: 100), CGRect(x: 0, y: 0, width: 200, height: 100))
        }
        let turned = rotation % 180 != 0
        let media = CGRect(x: 0, y: 0, width: turned ? displayed.height : displayed.width,
                           height: turned ? displayed.width : displayed.height)
        try TestPDFs.write(file(), media: media) { _, context in
            context.concatenate(pageTransform(rotation: rotation, displayed: displayed))
            context.setFillColor(TestPDFs.colour(Pixel(red: 90, green: 90, blue: 90)))
            context.fill(notes)
            TestPDFs.drawQuarters(in: slide, on: context)
            TestPDFs.drawText("onthescreen", at: CGPoint(x: slide.minX + 60, y: slide.midY - 3), on: context)
            TestPDFs.drawText("forthespeaker", at: CGPoint(x: notes.minX + 60, y: notes.midY - 3), on: context)
        }
        if rotation != 0 { try TestPDFs.edit(file()) { $0.page(at: 0)?.rotation = rotation } }
        let source = try await opened(file(), notes: placement)

        // An awkward size: the pixels at the very edge still must not come from the notes half.
        let image = try await source.render(1, fitting: PixelSize(width: 333, height: 333))
        #expect((image.width, image.height) == (333, 167))
        expectColours(try corners(image, inset: 0), quarterColours)
        #expect(await source.notes(for: 1) == "forthespeaker")
    }

    @Test(arguments: PDFNotesPlacement.allCases) func anEmptyNotesHalfGivesNoNotes(placement: PDFNotesPlacement) async throws {
        try TestPDFs.write(file(), media: CGRect(x: 0, y: 0, width: 200, height: 200))
        let source = try await opened(file(), notes: placement)
        #expect(await source.notes(for: 1) == nil)
    }

    // MARK: Ordinary notes

    @Test func textAnnotationsAreTheNotes() async throws {
        try TestPDFs.write(file(), pages: 2, media: CGRect(x: 0, y: 0, width: 200, height: 100)) { _, context in
            TestPDFs.drawText("slide text", at: CGPoint(x: 20, y: 50), on: context)
        }
        try TestPDFs.edit(file()) { document in
            for (type, contents) in [(PDFAnnotationSubtype.text, "first note"), (.freeText, "on the slide"),
                                     (.text, ""), (.text, "second note")] {
                let note = PDFAnnotation(bounds: CGRect(x: 100, y: 20, width: 20, height: 20), forType: type, withProperties: nil)
                note.contents = contents
                document.page(at: 0)?.addAnnotation(note)
            }
        }
        let source = try await opened(file())
        #expect(await source.notes(for: 1) == "first note\nsecond note")
        for page in [0, 2, 3] { #expect(await source.notes(for: page) == nil) }
    }

    // MARK: Much comment text

    /// `pages` pages that each list one comment of `length` characters `times` times.
    private func commented(pages: Int, times: Int = 1, length: Int) throws -> URL {
        let kids = (0..<pages).map { "\($0 + 3) 0 R" }.joined(separator: " ")
        let references = String(repeating: "\(pages + 3) 0 R ", count: times)
        let page = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] /Annots [\(references)] >>"
        try TestPDFs.writeRaw(file(), objects: [
            "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [\(kids)] /Count \(pages) >>",
        ] + Array(repeating: page, count: pages) + [
            "<< /Type /Annot /Subtype /Text /Rect [10 10 30 30] /Contents (\(String(repeating: "n", count: length))) >>",
        ])
        return file()
    }

    @Test func aDocumentFullOfHeldTextIsOpenedAgain() async throws {
        // Three pages hold 12 million units, over the limit of 10; two hold 8.
        let source = try await opened(try commented(pages: 5, length: 4_000_000))
        let size = PixelSize(width: 100, height: 100)
        let first = await source.documentIdentity()
        for page in [1, 1, 2, 2, 3] { // a page counts once
            _ = try await source.render(page, fitting: size)
            #expect(await source.documentIdentity() == first, "page \(page)")
        }
        #expect(try await source.render(4, fitting: size).width == 100)
        #expect(await source.documentIdentity() != first)
        #expect(await source.notes(for: 5)?.utf8.count == PDFPageSource.notesLength)
    }

    @Test func littleTextKeepsTheDocument() async throws {
        let source = try await opened(try commented(pages: 5, length: 1_000))
        let first = await source.documentIdentity()
        for page in 1...5 {
            #expect(await source.notes(for: page)?.count == 1_000)
        }
        #expect(await source.documentIdentity() == first)
    }

    @Test func theJoinedCommentsOfAPageAreBounded() async throws {
        let source = try await opened(try commented(pages: 1, times: 5, length: 400_000))
        let notes = try #require(await source.notes(for: 1))
        #expect(notes.unicodeScalars.count == PDFPageSource.notesLength)
        #expect(notes.split(separator: "\n").map(\.count) == [400_000, 400_000, 199_998])
    }

    // MARK: Priority

    @Test(.timeLimit(.minutes(1))) func theShowDrawsAtItsOwnPriorityUnlessAskedForLess() async throws {
        let url = file()
        try TestPDFs.write(url, media: CGRect(x: 0, y: 0, width: 200, height: 100))
        func source(of player: PagedPlayer) throws -> PDFPageSource {
            try #require(Mirror(reflecting: player).descendant("source") as? PDFPageSource)
        }
        let size = CGSize(width: 100, height: 100)
        let show = try source(of: PagedPlayer.pdf(url: url, outputSize: size))
        let beside = try source(of: PagedPlayer.pdf(url: url, outputSize: size, qos: .utility))

        #expect(PDFPageSource(url: url).queue.qos == .userInitiated)
        #expect(show.queue.qos == .userInitiated && beside.queue.qos == .utility)
        // As the thread that draws has it, when the caller is of low priority itself. Awaiting the task's value would
        // raise its priority to the test's.
        let running = await withCheckedContinuation { answer in
            _ = Task.detached(priority: .utility) {
                answer.resume(returning: (await show.runningQoS(), await beside.runningQoS()))
            }
        }
        #expect(running == (QOS_CLASS_USER_INITIATED, QOS_CLASS_UTILITY))
    }

    // MARK: Failures

    private func expectRefused(_ url: URL, as error: PlayerError, sourceLocation: SourceLocation = #_sourceLocation) async {
        await #expect(throws: error, sourceLocation: sourceLocation) { _ = try await PDFPageSource(url: url).open() }
    }

    @Test func aMissingFileIsRefused() async {
        await expectRefused(file("nothing.pdf"), as: .fileMissing)
    }

    @Test func aDamagedFileIsRefused() async throws {
        try TestPDFs.write(file(), pages: 3, media: CGRect(x: 0, y: 0, width: 200, height: 100))
        let bytes = try Data(contentsOf: file())
        for (name, content) in [("half.pdf", bytes.prefix(bytes.count / 2)), ("start.pdf", bytes.prefix(20)),
                                ("empty.pdf", Data()), ("junk.pdf", Data("not a PDF".utf8))] {
            try content.write(to: file(name))
            await expectRefused(file(name), as: .unreadable)
        }
    }

    @Test func aFileThatNeedsAPasswordIsRefused() async throws {
        let media = CGRect(x: 0, y: 0, width: 200, height: 100)
        try TestPDFs.write(file(), media: media, info: [kCGPDFContextUserPassword: "open", kCGPDFContextOwnerPassword: "own"])
        await expectRefused(file(), as: .passwordProtected)
    }

    @Test func anOwnerPasswordAloneDoesNotLockTheFile() async throws {
        try TestPDFs.write(file(), pages: 2, media: CGRect(x: 0, y: 0, width: 200, height: 100),
                           info: [kCGPDFContextOwnerPassword: "own"])
        #expect(PDFDocument(url: file())?.isEncrypted == true)
        #expect(try await PDFPageSource(url: file()).open() == 2)
    }

    /// PDFKit refuses such a file outright, so it reads as damaged rather than empty.
    @Test func aFileWithNoPagesIsRefused() async throws {
        try TestPDFs.writeRaw(file(), objects: ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [] /Count 0 >>"])
        await expectRefused(file(), as: .unreadable)
    }

    @Test func aPageThatCannotBeDrawnThrows() async throws {
        try TestPDFs.writeRaw(file(), objects: [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 0 0] >>",
        ])
        let source = try await opened(file())
        let size = PixelSize(width: 100, height: 100)
        #expect(try await source.render(1, fitting: size).width == 100)
        for page in [0, 2, 3] {
            await #expect(throws: PlayerError.unreadable) { _ = try await source.render(page, fitting: size) }
        }
        #expect(await source.notes(for: 2) == nil)
    }

    // MARK: In the player

    @Test func aDeckPlaysInThePagedPlayer() async throws {
        let media = CGRect(x: 0, y: 0, width: 160, height: 90)
        let colours: [Pixel] = [.red, .green, .blue]
        try TestPDFs.write(file(), pages: 3, media: media) { page, context in
            context.setFillColor(TestPDFs.colour(colours[page - 1]))
            context.fill(media)
        }
        let player = PagedPlayer.pdf(url: file(), outputSize: media.size)
        defer { player.stop() }
        player.view.setFrameSize(media.size)
        let (events, sink) = AsyncStream.makeStream(of: PlayerEvent.self)
        var iterator = events.makeAsyncIterator()
        func shows(_ slide: Int) throws {
            let layer = try #require(player.view.layer)
            let pixel = try #require(PixelReader(layer: layer))[80, 45]
            #expect(pixel.isClose(to: colours[slide - 1]), "slide \(slide), found \(pixel)")
        }
        func position(_ slide: Int) -> Position { Position(slide: slide, count: 3, isAtEnd: slide == 3) }

        player.start(at: 1, loops: false) { sink.yield($0) }
        #expect(await iterator.next() == .started(position(1)))
        try shows(1)
        for (command, slide) in [(player.next, 2), (player.previous, 1), (player.next, 2), (player.next, 3)] {
            command()
            #expect(await iterator.next() == .positionChanged(position(slide)))
            try shows(slide)
        }
        player.next()
        #expect(await iterator.next() == .ended)
        try shows(3)
    }
}

private extension PDFPageSource {
    func documentIdentity() -> ObjectIdentifier? { document.map(ObjectIdentifier.init) }
    /// Of the thread this actor runs on.
    func runningQoS() -> qos_class_t { qos_class_self() }
}
