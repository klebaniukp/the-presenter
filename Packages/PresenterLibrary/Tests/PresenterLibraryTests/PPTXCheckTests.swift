import Foundation
import os
import PresenterCore
import Testing
@testable import PresenterLibrary

private typealias Deck = TestPPTX
private typealias Slide = TestPPTX.Slide
private typealias Relationship = TestPPTX.Relationship

/// The fonts of macOS alone, read once for all tests.
private let macFonts = FontCatalogue(folders: [])

private let cannotBePlayed = "This video cannot be played. Convert it to H.264 (MP4)."

/// A deck in which every font is one that macOS has, with these slides.
func deck(_ slides: [TestPPTX.Slide] = [.init("slide1.xml")], presentation: String = "") -> TestPPTX {
    var deck = Deck(slides, presentation: presentation)
    deck["ppt/theme/theme1.xml"] = deck.theme(major: "Helvetica", minor: "Arial")
    return deck
}

/// A slide with one embedded video, `media` in `ppt/media`.
private func videoSlide(_ file: String, _ media: String, shapes: String = "") -> Slide {
    Slide(file, shapes: Deck.video() + shapes, relationships: Deck.videoRelationships("../media/\(media)"))
}

/// A deck with one video slide for each name, the parts holding `content`.
private func videoDeck(_ names: [String], content: Data = Data("no video".utf8)) -> Deck {
    var made = deck(names.enumerated().map { videoSlide("slide\($0.offset + 1).xml", $0.element) })
    for name in names { made.parts["ppt/media/\(name)"] = content }
    return made
}

private func checker(_ limits: LibraryLimits = LibraryLimits(), fonts: FontCatalogue = macFonts) -> PPTXCheck {
    PPTXCheck(limits: limits, fonts: fonts, abandoned: AbandonedWork(), freeSpace: { _ in .max })
}

/// Stands in for the video checks and notes what it was given.
private final class VideoCalls: Sendable {
    struct Call {
        let file: URL
        let content: Data?
        let seconds: TimeInterval
    }

    private let state = OSAllocatedUnfairLock(initialState: [Call]())
    var calls: [Call] { state.withLock { $0 } }

    func check(answering issues: [PreflightIssue] = []) -> PPTXCheck.VideoCheck {
        { [state] file, limits, _ in
            let call = Call(file: file, content: try? Data(contentsOf: file), seconds: limits.openSeconds)
            state.withLock { $0.append(call) }
            return issues
        }
    }
}

private struct Checked {
    let report: PreflightReport
    let slideCount: Int?
    let left: [String] // in the work folder, afterwards

    var ids: [String] { report.issues.map(\.id) }
    var texts: [String] { report.issues.map(\.text) }
    func issue(_ id: String) -> PreflightIssue? { report.issues.first { $0.id == id } }
}

/// A folder with a deck and an empty work folder, removed after `body`.
private func inCheckFolder<Result>(_ data: Data, as name: String = "deck.pptx",
                                   _ body: (ProcessingJob) async throws -> Result) async throws -> Result {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let content = folder.appendingPathComponent(name)
    let work = folder.appendingPathComponent("work", isDirectory: true)
    try data.write(to: content)
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
    return try await body(ProcessingJob(kind: .powerpoint, content: content, work: work, pdfNotes: nil,
                                        progress: { _ in }))
}

private func checked(_ data: Data, as name: String = "deck.pptx", with check: PPTXCheck = checker()) async throws
    -> Checked {
    try await inCheckFolder(data, as: name) { job in
        let result = try await check.check(job)
        return Checked(report: result.report, slideCount: result.slideCount,
                       left: try FileManager.default.contentsOfDirectory(atPath: job.work.path))
    }
}

private func checked(_ deck: Deck, with check: PPTXCheck = checker()) async throws -> Checked {
    try await checked(deck.archive(), with: check)
}

/// The check works at utility priority, so on a loaded Mac it can take seconds to get anywhere: the limit here only
/// catches a hang.
private func untilTheCheckIsThere(_ isThere: () -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(60)
    while !isThere() {
        try #require(ContinuousClock.now < end, "the check did not get there in 60 s")
        try await Task.sleep(for: .milliseconds(5))
    }
}

struct PPTXErrorCase: Sendable, CustomTestStringConvertible {
    let error: any Error & Sendable
    let id: String
    var testDescription: String { "\(type(of: error)).\(error)" }

    static let all: [Self] = [
        (ZipError.unreadable, "file.damaged"), (.damaged, "file.damaged"), (.wrongChecksum, "file.damaged"),
        (.lessThanDeclared, "file.damaged"), (.entryTooLarge, "pptx.partly-checked"),
        (.notWritable, "pptx.partly-checked"), (.severalDisks, "pptx.suspicious"), (.tooManyEntries, "pptx.suspicious"),
        (.directoryTooLarge, "pptx.suspicious"), (.unpacksTooLarge, "pptx.suspicious"),
        (.outsideFile, "pptx.suspicious"), (.unsafeName, "pptx.suspicious"), (.sameName, "pptx.suspicious"),
        (.link, "pptx.suspicious"), (.encrypted, "pptx.suspicious"), (.unsupportedMethod, "pptx.suspicious"),
        (.headerMismatch, "pptx.suspicious"), (.moreThanDeclared, "pptx.suspicious"),
    ].map { Self(error: $0.0, id: $0.1) } + [
        (XMLScanError.partTooLarge, "pptx.partly-checked"), (.totalTooLarge, "pptx.partly-checked"),
        (.tooManyElements, "pptx.partly-checked"), (.documentType, "pptx.suspicious"), (.encoding, "pptx.suspicious"),
        (.malformed, "pptx.suspicious"), (.tooDeep, "pptx.suspicious"), (.tooManyAttributes, "pptx.suspicious"),
        (.tooManyNamespaces, "pptx.suspicious"), (.attributeTooLarge, "pptx.suspicious"),
    ].map { Self(error: $0.0, id: $0.1) } + [
        (PPTXError.notPresentation, "file.damaged"), (.missingPart, "file.damaged"), (.wrongPart, "pptx.suspicious"),
        (.repeatedSlide, "pptx.suspicious"), (.unsafeTarget, "pptx.suspicious"),
        (.tooManyRelationships, "pptx.suspicious"),
    ].map { Self(error: $0.0, id: $0.1) } + [
        Self(error: BlockingError.stalled, id: "check.timeout"),
        Self(error: BlockingError.timedOut, id: "check.timeout"),
        Self(error: CocoaError(.fileReadUnknown), id: "pptx.suspicious"), // of no kind that is expected
    ]
}

@Suite(.timeLimit(.minutes(2)))
struct PPTXCheckTests {
    // MARK: The catalogue

    @Test func theTextsAreThoseOfTheCatalogue() {
        let rows: [(PreflightIssue, String, IssueSeverity, String)] = [
            (PPTXCheck.damaged, "file.damaged", .red,
             "The deck is damaged or was saved in an unusual way. Open it in PowerPoint and save it again."),
            (PPTXCheck.lockedOrOld, "pptx.locked-or-old", .red,
             "The deck has a password or is an old file with a new name. Ask for an unlocked .pptx."),
            (PPTXCheck.oldFormat, "pptx.old-format", .amber, "Old .ppt files cannot be checked. Save it as .pptx."),
            (PPTXCheck.suspicious, "pptx.suspicious", .red,
             "The deck is built in an unusual way and was not checked. Open it in PowerPoint and save it again."),
            (PPTXCheck.partlyChecked, "pptx.partly-checked", .amber,
             "The deck is too large to be checked fully. Test it before the show."),
            (PPTXCheck.videosLeft, "pptx.partly-checked", .amber,
             "A video in this deck could not be checked in time, so the videos after it were not checked."),
            (PPTXCheck.empty, "pptx.empty", .red, "The deck has no visible slides."),
            (PPTXCheck.fontMissing(["B", "a"]), "pptx.font-missing", .amber,
             "These fonts are missing and text may shift: a, B."),
            (PPTXCheck.fontEmbedded(["A"]), "pptx.font-embedded", .note, "These fonts come from the deck itself: A."),
            (PPTXCheck.mediaLinked, "pptx.media-linked", .amber,
             "Some media are not in the file and will not play. Ask for the deck with media included."),
            (PPTXCheck.mediaMissing, "pptx.media-linked", .amber,
             "Some sounds or pictures are missing from the file. Ask for the deck with media included."),
            (PPTXCheck.videoUnchecked(on: [2]), "pptx.video-unchecked", .amber,
             "On slide 2: this video's format cannot be checked here and may not play; convert it to MP4."),
            (PPTXCheck.linked, "pptx.links", .amber,
             "The deck is linked to other files and PowerPoint may ask to update them."),
            (PPTXCheck.macros, "pptx.macros", .amber, "The deck contains macros and PowerPoint may ask about them."),
            (PPTXCheck.videoFormat, "pptx.video-format", .red,
             "A video or sound in the deck does not play on a Mac. Ask for MP4 (H.264, AAC)."),
            (PPTXCheck.manyVideos, "pptx.many-videos", .amber, "In safe mode only 8 videos on a slide are played."),
            (PPTXCheck.hiddenSlides(1), "pptx.hidden", .note, "1 hidden slide is skipped."),
            (PPTXCheck.hiddenSlides(3), "pptx.hidden", .note, "3 hidden slides are skipped."),
        ]
        for (issue, id, severity, text) in rows {
            #expect(issue == PreflightIssue(id: id, severity: severity, text: text, slides: []))
        }
    }

    @Test(arguments: PPTXErrorCase.all)
    func everyErrorHasItsIssue(of mapped: PPTXErrorCase) {
        #expect(PPTXCheck.issue(for: mapped.error).id == mapped.id)
    }

    @Test func theCheckOfTheAppCountsHeldThreadsWithAllOthers() {
        let check = PPTXCheck(fonts: macFonts) // the shared catalogue would look at the user's font folder
        #expect(check.abandoned === AbandonedWork.shared)
        #expect("\(check.limits)" == "\(LibraryLimits())")
    }

    // MARK: Whole decks

    @Test func aCleanDeckIsGreen() async throws {
        let progress = OSAllocatedUnfairLock(initialState: [Double]())
        let data = deck([Slide("slide1.xml", shapes: Deck.text("<a:latin typeface=\"Courier\"/>")),
                         Slide("slide2.xml")]).archive()
        try await inCheckFolder(data) { job in
            let watched = ProcessingJob(kind: job.kind, content: job.content, work: job.work, pdfNotes: nil,
                                        progress: { value in progress.withLock { $0.append(value) } })
            let result = try await checker().check(watched)
            #expect(result.report == PreflightReport(issues: [], isComplete: true))
            #expect(result.report.result.status == .green)
            #expect(result.slideCount == 2)
        }
        #expect(progress.withLock { $0 } == [0.5, 1])
    }

    @Test(arguments: [("deck.pptx", "pptx.locked-or-old"), ("deck.ppsx", "pptx.locked-or-old"),
                      ("deck.pptm", "pptx.locked-or-old"), ("deck.ppt", "pptx.old-format"),
                      ("deck.PPS", "pptx.old-format")])
    func aDeckThatBeginsAsAnOLEFileIsNotOpened(name: String, id: String) async throws {
        let data = Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) + Data(count: 512)
        let found = try await checked(data, as: name)
        #expect(found.ids == [id])
        #expect(!found.report.isComplete)
        #expect(found.slideCount == nil)
    }

    @Test func damagedDecksAreRed() async throws {
        var noTypes = deck()
        noTypes.parts["[Content_Types].xml"] = nil
        var noSlide = deck()
        noSlide.parts["ppt/slides/slide1.xml"] = nil
        var zip = TestZip(deck().parts.sorted { $0.key < $1.key }.map { TestZip.Entry($0.key, $0.value) })
        zip.entries[0].checksum ^= 1

        for data in [Data("not a zip".utf8), Data(), noTypes.archive(), noSlide.archive(), zip.data] {
            let found = try await checked(data)
            #expect(found.report.issues == [PPTXCheck.damaged])
            #expect(!found.report.isComplete)
            #expect(found.slideCount == nil)
        }
    }

    @Test func unusualDecksAreRed() async throws {
        var typed = deck()
        typed["ppt/slides/slide1.xml"] = typed["ppt/slides/slide1.xml"]
            .replacingOccurrences(of: "?>", with: "?><!DOCTYPE x>")
        let leaving = deck([Slide("slide1.xml", relationships: [Relationship("rId5", "image", "../../../a.png")])])

        for made in [typed, leaving] {
            let found = try await checked(made)
            #expect(found.report.issues == [PPTXCheck.suspicious])
            #expect(found.report.result.status == .red)
        }
    }

    @Test(arguments: [\LibraryLimits.xmlTotalBytes, \.xmlPartBytes])
    func aDeckWithTooMuchXMLIsPartlyChecked(limit: WritableKeyPath<LibraryLimits, Int64> & Sendable) async throws {
        var limits = LibraryLimits()
        limits[keyPath: limit] = 300
        let found = try await checked(deck(), with: checker(limits))
        #expect(found.report.issues == [PPTXCheck.partlyChecked])
        #expect(!found.report.isComplete)
        #expect(found.report.result.status == .amber)
    }

    @Test func aDeckWithTooManyElementsOrSlidesIsPartlyChecked() async throws {
        var limits = LibraryLimits()
        limits.xmlElements = 3
        #expect(try await checked(deck(), with: checker(limits)).ids == ["pptx.partly-checked"])

        // The slides that are not read may be visible ones, so the deck is not called empty.
        limits = LibraryLimits()
        limits.slides = 1
        let found = try await checked(deck([Slide("slide1.xml", attributes: "show=\"0\""), Slide("slide2.xml")]),
                                      with: checker(limits))
        #expect(found.ids == ["pptx.partly-checked", "pptx.hidden"])
        #expect(!found.report.isComplete)
        #expect(found.slideCount == 2)
    }

    @Test func theChecksEndAtTheirDeadline() async throws {
        var limits = LibraryLimits()
        limits.pptxSeconds = 0
        let abandoned = AbandonedWork()
        var check = checker(limits)
        check.abandoned = abandoned
        let found = try await checked(deck(), with: check)
        #expect(found.report.issues == [.checkTimeout])
        #expect(!found.report.isComplete)
        #expect(abandoned.count == 0) // it ended by itself
    }

    @Test func decksWithoutAVisibleSlideAreEmpty() async throws {
        let none = try await checked(deck([]))
        #expect(none.ids == ["pptx.empty"])
        #expect(none.slideCount == 0)

        let hidden = try await checked(deck([Slide("slide1.xml", attributes: "show=\"0\""),
                                             Slide("slide2.xml", attributes: "show=\"0\"")]))
        #expect(hidden.ids == ["pptx.empty", "pptx.hidden"])
        #expect(hidden.report.isComplete)
        #expect(hidden.slideCount == 2)
    }

    @Test func hiddenSlidesAreCountedAndNamed() async throws {
        let slides = [Slide("slide1.xml"), Slide("slide2.xml", attributes: "show=\"0\""), Slide("slide3.xml")]
        let found = try await checked(deck(slides))
        var hidden = PPTXCheck.hiddenSlides(1)
        hidden.slides = [2]
        #expect(found.report.issues == [hidden])
        #expect(found.report.result.status == .green)
        #expect(found.slideCount == 3)
    }

    // MARK: Links, media, macros

    @Test(arguments: [("video", IssueSeverity.red), ("audio", .red), ("media", .red), ("image", .amber)])
    func linkedMediaAreNotInTheFile(type: String, severity: IssueSeverity) async throws {
        let found = try await checked(deck([Slide("slide1.xml"),
                                            Slide("slide2.xml", relationships: [.external("rId5", type)])]))
        var expected = PPTXCheck.mediaLinked
        expected.severity = severity
        expected.slides = [2]
        #expect(found.report.issues == [expected])
    }

    @Test func linkedAndBrokenMediaMakeOneRedIssue() async throws {
        let found = try await checked(deck([
            Slide("slide1.xml", relationships: [.external("rId5", "image")]),
            Slide("slide2.xml", shapes: Deck.video(media: "gone", link: nil)),
            Slide("slide3.xml", relationships: [.external("rId5", "video")]),
        ]))
        var expected = PPTXCheck.mediaLinked
        expected.severity = .red
        expected.slides = [1, 2, 3]
        #expect(found.report.issues == [expected])

        // A video that is neither in the file nor linked, alone.
        let broken = try await checked(deck([Slide("slide1.xml", shapes: Deck.video(media: "gone", link: nil))]))
        #expect(broken.issue("pptx.media-linked")?.severity == .red)
        #expect(broken.ids == ["pptx.media-linked"])
    }

    @Test func otherLinksAreAmberAndHyperlinksAreNothing() async throws {
        let linked = try await checked(deck([Slide("slide1.xml", relationships: [.external("rId5", "oleObject")])]))
        var expected = PPTXCheck.linked
        expected.slides = [1]
        #expect(linked.report.issues == [expected])

        let web = try await checked(deck([Slide("slide1.xml", relationships: [.external("rId5", "hyperlink")])]))
        #expect(web.report.issues == [])
    }

    @Test func macrosAreReported() async throws {
        var made = deck()
        made["ppt/vbaProject.bin"] = "code"
        #expect(try await checked(made).report.issues == [PPTXCheck.macros])
    }

    // MARK: Fonts

    private func fontDeck(_ names: [String], embedded: [String] = []) -> Deck {
        let runs = names.map { Deck.text("<a:latin typeface=\"\($0)\"/>") }.joined()
        let list = embedded.map { "<p:embeddedFont><p:font typeface=\"\($0)\"/></p:embeddedFont>" }.joined()
        return deck([Slide("slide1.xml", shapes: runs)], presentation: "<p:embeddedFontLst>\(list)</p:embeddedFontLst>")
    }

    @Test func missingFontsAreNamedOnce() async throws {
        let found = try await checked(fontDeck(["Zeta Absent", "arial", "helvetica neue light", "Absent Sans"]))
        #expect(found.report.issues.count == 1)
        #expect(found.issue("pptx.font-missing")?.severity == .amber)
        #expect(found.texts == ["These fonts are missing and text may shift: Absent Sans, Zeta Absent."])
        #expect(found.report.isComplete)
    }

    @Test func fontsThatPowerPointBringsAreThere() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try TestFontFile.write(family: "Presenter Test Face", style: "Light", in: folder)
        let made = fontDeck(["PRESENTER test face", "Presenter Test Face Light"])

        let brought = FontCatalogue(folders: [folder])
        #expect(try await checked(made, with: checker(fonts: brought)).report.issues == [])

        // Without PowerPoint.
        let none = FontCatalogue(folders: [folder.appendingPathComponent("absent", isDirectory: true)])
        #expect(try await checked(made, with: checker(fonts: none)).ids == ["pptx.font-missing"])
    }

    @Test func embeddedFontsAreNotedAndNotMissing() async throws {
        let found = try await checked(fontDeck(["own face"], embedded: ["Own Face", "Arial"]))
        #expect(found.texts == ["These fonts come from the deck itself: Own Face."])
        #expect(found.issue("pptx.font-embedded")?.severity == .note)
        #expect(found.report.result.status == .green)
    }

    @Test func placeholderNamesAreNeverReported() async throws {
        let names = ["MS Shell Dlg", "ms shell dlg 2", "System Font Regular"]
        #expect(try await checked(fontDeck(names)).report.issues == [])
        #expect(try await checked(fontDeck([], embedded: names)).report.issues == [])
    }

    @Test func fontNamesAreCleaned() async throws {
        let found = try await checked(fontDeck(["Bad&#9;&#10;&#x202E;Face&#x2028;", "BadFace"]))
        #expect(found.texts == ["These fonts are missing and text may shift: BadFace."])
    }

    @Test func onlyTenFontNamesAreListed() async throws {
        let found = try await checked(fontDeck((10..<22).map { "Absent \($0)" }))
        let listed = (10..<20).map { "Absent \($0)" }.joined(separator: ", ")
        #expect(found.texts == ["These fonts are missing and text may shift: \(listed) and 2 more."])
    }

    // MARK: Videos

    @Test func aGoodVideoLeavesADeckGreenAndNothingBehind() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip = try Data(contentsOf: try await TestMovie(folder: folder).clip())
        let found = try await checked(videoDeck(["movie.mov"], content: clip))
        #expect(found.report == PreflightReport(issues: [], isComplete: true))
        #expect(found.left == [])
    }

    @Test func whatTheVideoChecksFindIsToldWithItsSlide() async throws {
        let found = try await checked(videoDeck(["movie.mp4"]))
        #expect(found.report.issues
            == [PreflightIssue(id: "pptx.video", severity: .red, text: "On slide 1: \(cannotBePlayed)", slides: [])])
        #expect(found.report.isComplete)
        #expect(found.left == [])
    }

    @Test func theSeverityIsTheOneFound() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip = try Data(contentsOf: try await TestMovie(folder: folder).clip(lead: 0.5, sound: true))
        let found = try await checked(videoDeck(["movie.mov"], content: clip))
        #expect(found.ids == ["pptx.video"])
        #expect(found.report.result.status == .amber)
        #expect(found.texts == ["On slide 1: \(PreflightIssue.videoSoundFirst.text)"])
    }

    @Test func aReferenceMovieIsReported() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let movies = TestMovie(folder: folder)
        let reference = try await movies.reference(to: try await movies.clip())
        let found = try await checked(videoDeck(["movie.mov"], content: try Data(contentsOf: reference)))
        #expect(found.texts == ["On slide 1: \(PreflightIssue.videoReference.text)"])
        #expect(found.report.result.status == .red)
        #expect(found.left == [])
    }

    @Test func aVideoOnTwoSlidesIsCheckedOnce() async throws {
        var made = deck([videoSlide("slide1.xml", "movie.mp4"), videoSlide("slide2.xml", "movie.mp4")])
        made["ppt/media/movie.mp4"] = "movie"
        let calls = VideoCalls()
        var check = checker()
        check.videoCheck = calls.check(answering: [.videoHEVC])
        let found = try await checked(made, with: check)
        #expect(calls.calls.count == 1)
        #expect(found.texts == ["On slides 1, 2: \(PreflightIssue.videoHEVC.text)"])
        #expect(found.issue("pptx.video")?.severity == .note)
    }

    @Test func theExtractedFileHasOurNameAndIsGoneAfterwards() async throws {
        let content = Data("the part's bytes".utf8)
        let calls = VideoCalls()
        try await inCheckFolder(videoDeck(["Speaker Name.MP4", "other.m4v"], content: content).archive()) { job in
            var check = checker()
            check.videoCheck = calls.check()
            _ = try await check.check(job)
            #expect(calls.calls.map(\.file.lastPathComponent) == ["pptx-video-1.mp4", "pptx-video-2.m4v"])
            #expect(calls.calls.allSatisfy {
                $0.file.deletingLastPathComponent().standardizedFileURL.path == job.work.standardizedFileURL.path
            })
            #expect(calls.calls.map(\.content) == [content, content])
            #expect(try FileManager.default.contentsOfDirectory(atPath: job.work.path) == [])
        }
    }

    @Test func aSoundIsNotCalledUnplayable() async throws {
        // A sound keeps to the extension, also with a name that a video could have.
        let sounds = ["tone.m4a", "tone.mp4"].enumerated().map { index, name in
            Slide("slide\(index + 1).xml",
                  shapes: Deck.video(media: "rIdM", link: "rIdA", element: "audioFile"),
                  relationships: [Relationship("rIdM", "media", "../media/\(name)"),
                                  Relationship("rIdA", "audio", "../media/\(name)")])
        }
        var made = deck(sounds)
        made["ppt/media/tone.m4a"] = "sound"
        made["ppt/media/tone.mp4"] = "sound"
        let calls = VideoCalls()
        var check = checker()
        check.videoCheck = calls.check(answering: [.videoUnplayable])
        let found = try await checked(made, with: check)
        #expect(found.report.issues == [])
        #expect(calls.calls.isEmpty)
    }

    @Test func windowsMediaDoNotPlay() async throws {
        let sound = Slide("slide3.xml", relationships: [Relationship("rIdM", "audio", "../media/tone.WMA")])
        var made = deck([videoSlide("slide1.xml", "movie.wmv"), videoSlide("slide2.xml", "movie.asf"), sound])
        for part in ["movie.wmv", "movie.asf", "tone.WMA"] { made["ppt/media/\(part)"] = "windows" }
        let calls = VideoCalls()
        var check = checker()
        check.videoCheck = calls.check(answering: [.videoUnplayable])
        let found = try await checked(made, with: check)
        var expected = PPTXCheck.videoFormat
        expected.slides = [1, 2, 3]
        #expect(found.report.issues == [expected])
        #expect(found.report.isComplete)
        #expect(calls.calls.isEmpty)
    }

    @Test func aWindowsVideoUnderAnotherNameIsOnlyThat() async throws {
        let header: [UInt8] = [0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11,
                               0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C]
        // With the real video checks, which would call it unplayable.
        let found = try await checked(videoDeck(["movie.mp4"], content: Data(header) + Data(count: 100)))
        var expected = PPTXCheck.videoFormat
        expected.slides = [1]
        #expect(found.report.issues == [expected])
        #expect(found.left == [])
    }

    @Test func aVideoOfAnotherFormatIsNamedWithItsSlide() async throws {
        let calls = VideoCalls()
        var check = checker()
        check.videoCheck = calls.check()
        let found = try await checked(videoDeck(["movie.webm", "movie.mp4", "movie.MKV"]), with: check)
        #expect(found.report.issues == [PreflightIssue(
            id: "pptx.video-unchecked", severity: .amber,
            text: "On slides 1, 3: this video's format cannot be checked here and may not play; convert it to MP4.",
            slides: [])])
        #expect(!found.report.isComplete)
        #expect(calls.calls.map(\.file.pathExtension) == ["mp4"])
        #expect(found.left == [])
    }

    @Test func phoneVideosAreChecked() async throws {
        let calls = VideoCalls()
        var check = checker()
        check.videoCheck = calls.check()
        let found = try await checked(videoDeck(["a.3gp", "b.3G2"]), with: check)
        #expect(found.report.issues == [])
        #expect(calls.calls.map(\.file.lastPathComponent) == ["pptx-video-1.3gp", "pptx-video-2.3g2"])
    }

    @Test func soundOfAVideoThatCannotBeDecodedIsToldWithItsSlide() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip = try await TestMovie(folder: folder).clipWithSound(unknown: 1)
        let found = try await checked(videoDeck(["movie.mov"], content: clip))
        #expect(found.texts == ["On slide 1: \(PreflightIssue.videoSoundUnplayable.text)"])
        #expect(found.report.result.status == .amber)
    }

    // MARK: Sounds and pictures that are not in the file

    @Test func aSoundOrPictureThatAShapeUsesAndTheFileLacksIsReported() async throws {
        let sound = Deck.video(media: "rIdM", link: "rIdA", element: "audioFile")
        let picture = { (id: String) in "<p:pic><p:blipFill><a:blip r:embed=\"\(id)\"/></p:blipFill></p:pic>" }
        let click = "<p:sp><p:nvSpPr><p:cNvPr id=\"7\" name=\"\"><a:hlinkClick r:id=\"\">"
            + "<a:snd r:embed=\"rIdS\"/></a:hlinkClick></p:cNvPr></p:nvSpPr></p:sp>"
        let found = try await checked(deck([
            Slide("slide1.xml", shapes: sound,
                  relationships: [Relationship("rIdM", "media", "../media/gone.m4a"),
                                  Relationship("rIdA", "audio", "../media/gone.m4a")]),
            Slide("slide2.xml", shapes: picture("rIdP"),
                  relationships: [Relationship("rIdP", "image", "../media/gone.png")]),
            Slide("slide3.xml", shapes: click, relationships: [Relationship("rIdS", "audio", "../media/gone.wav")]),
        ]))
        var expected = PPTXCheck.mediaMissing
        expected.slides = [1, 2, 3]
        #expect(found.report.issues == [expected])
        #expect(found.report.result.status == .amber)
        #expect(expected.id == "pptx.media-linked")
    }

    @Test func deadRelationshipsThatNoShapeUsesAreNothing() async throws {
        // Relationships to nothing that no shape points to, a shape that points to no relationship, and a sound
        // that is there under one of its two names.
        let shapes = "<p:pic><p:blipFill><a:blip r:embed=\"\"/></p:blipFill></p:pic>"
            + Deck.video(media: "rIdM", link: "rIdA", element: "audioFile")
        var made = deck([Slide("slide1.xml", shapes: shapes, relationships: [
            Relationship("rIdOld", "image", "../media/gone.png"), Relationship("rIdOldSound", "audio", "NULL"),
            Relationship("rIdPoster", "image", "../media/poster.png"),
            Relationship("rIdM", "media", "../media/tone.m4a"), Relationship("rIdA", "audio", "../media/gone.m4a"),
        ])])
        made["ppt/media/tone.m4a"] = "sound"
        made["ppt/media/poster.png"] = "poster"
        let found = try await checked(made)
        #expect(found.report.issues == [])
        #expect(found.report.result.status == .green)
    }

    // MARK: Hidden slides

    private static let hiddenAttribute = "show=\"0\""

    @Test func aBrokenVideoOnAHiddenSlideIsNotRed() async throws {
        var made = deck([Slide("slide1.xml"),
                         Slide("slide2.xml", shapes: Deck.video(),
                               relationships: Deck.videoRelationships("../media/movie.mp4"),
                               attributes: Self.hiddenAttribute)])
        made["ppt/media/movie.mp4"] = "no video"
        let found = try await checked(made)
        #expect(found.issue("pptx.video") == PreflightIssue(
            id: "pptx.video", severity: .amber, text: "On hidden slide 2: \(cannotBePlayed)", slides: []))
        #expect(found.ids == ["pptx.hidden", "pptx.video"])
        #expect(found.issue("pptx.hidden")?.text == "1 hidden slide is skipped.")
        #expect(found.report.result.status == .amber)

        // The same video on a visible slide as well stays red.
        var shown = deck([videoSlide("slide1.xml", "movie.mp4"),
                          Slide("slide2.xml", shapes: Deck.video(),
                                relationships: Deck.videoRelationships("../media/movie.mp4"),
                                attributes: Self.hiddenAttribute)])
        shown["ppt/media/movie.mp4"] = "no video"
        let both = try await checked(shown)
        #expect(both.issue("pptx.video")?.severity == .red)
        #expect(both.issue("pptx.video")?.text == "On slides 1, 2: \(cannotBePlayed)")
    }

    @Test func otherFaultsOfHiddenSlidesAloneAreAmberAndSayIt() async throws {
        var made = deck([
            Slide("slide1.xml"),
            Slide("slide2.xml", shapes: Deck.video(),
                  relationships: Deck.videoRelationships("../media/movie.wmv"), attributes: Self.hiddenAttribute),
            Slide("slide3.xml", relationships: [.external("rId5", "video")], attributes: Self.hiddenAttribute),
            Slide("slide4.xml", relationships: [.external("rId5", "video")], attributes: Self.hiddenAttribute),
        ])
        made["ppt/media/movie.wmv"] = "windows"
        let found = try await checked(made)
        var windows = PPTXCheck.videoFormat
        windows.severity = .amber
        windows.text += " The slide is hidden."
        windows.slides = [2]
        var linked = PPTXCheck.mediaLinked
        linked.text += " The slides are hidden."
        linked.slides = [3, 4]
        #expect(found.issue("pptx.video-format") == windows)
        #expect(found.issue("pptx.media-linked") == linked)
        #expect(found.report.result.status == .amber)
    }

    @Test(arguments: [(isVideoHidden: true, severity: IssueSeverity.amber), (false, .red)])
    func linkedMediaAreRedForAVideoOfAVisibleSlideOnly(isVideoHidden: Bool, severity: IssueSeverity) async throws {
        // The other slide has a linked picture, which is amber wherever it is.
        let found = try await checked(deck([
            Slide("slide1.xml", relationships: [.external("rId5", isVideoHidden ? "image" : "video")]),
            Slide("slide2.xml", relationships: [.external("rId5", isVideoHidden ? "video" : "image")],
                  attributes: Self.hiddenAttribute),
        ]))
        var expected = PPTXCheck.mediaLinked
        expected.severity = severity
        expected.slides = [1, 2]
        #expect(found.issue("pptx.media-linked") == expected)
    }

    // MARK: Checks that are left running

    /// Each check that misses its deadline leaves a thread behind, and three of them stop all checking.
    @Test func noFurtherVideoIsCheckedAfterOneThatTookTooLong() async throws {
        let calls = VideoCalls()
        var check = checker()
        check.videoCheck = calls.check(answering: [.checkTimeout])
        let found = try await checked(videoDeck(["a.mp4", "b.mp4", "c.mp4"]), with: check)
        #expect(calls.calls.count == 1)
        var left = PPTXCheck.videosLeft
        left.slides = [2, 3]
        // Not that the deck is too large: it is not.
        #expect(found.report.issues.first == left)
        #expect(found.ids == ["pptx.partly-checked", "pptx.video"])
        #expect(found.issue("pptx.video")?.text == "On slide 1: \(PreflightIssue.checkTimeout.text)")
        #expect(!found.report.isComplete)
        #expect(found.left == [])
    }

    @Test func noFurtherVideoIsWrittenAfterOneThatStalled() async throws {
        let asked = OSAllocatedUnfairLock(initialState: 0)
        // Read now: the first deck read does it inside the watched work, which can take seconds on a loaded Mac.
        _ = macFonts.has("Helvetica")
        var limits = LibraryLimits()
        limits.copyStallSeconds = 8
        var check = checker(limits)
        check.freeSpace = { _ in // stands in for a disk that hangs
            asked.withLock { $0 += 1 }
            Thread.sleep(forTimeInterval: 20)
            return .max
        }
        let found = try await checked(videoDeck(["a.mp4", "b.mp4", "c.mp4"]), with: check)
        #expect(asked.withLock { $0 } == 1)
        #expect(found.ids == ["check.timeout", "pptx.partly-checked"])
        #expect(found.texts.last == PPTXCheck.videosLeft.text)
        #expect(!found.report.isComplete)
        #expect(found.left == [])
    }

    @Test func onlySoManyVideosAreChecked() async throws {
        var limits = LibraryLimits()
        limits.pptxVideos = 1
        let calls = VideoCalls()
        var check = checker(limits)
        check.videoCheck = calls.check()
        let found = try await checked(videoDeck(["a.mp4", "b.mp4"]), with: check)
        #expect(found.report.issues == [PPTXCheck.partlyChecked])
        #expect(!found.report.isComplete)
        #expect(calls.calls.count == 1)

        #expect(try await checked(videoDeck(["a.mp4"]), with: check).report.issues == [])
    }

    @Test func theVideosHaveATimeAllTogether() async throws {
        var limits = LibraryLimits()
        limits.pptxVideoSeconds = 0
        let calls = VideoCalls()
        var check = checker(limits)
        check.videoCheck = calls.check()
        let found = try await checked(videoDeck(["a.mp4"]), with: check)
        #expect(found.report.issues == [PPTXCheck.partlyChecked])
        #expect(!found.report.isComplete)
        #expect(calls.calls.isEmpty)
        #expect(found.left == [])

        // The time runs out while the video is being written.
        check.limits.pptxVideoSeconds = 0.05
        check.freeSpace = { _ in
            Thread.sleep(forTimeInterval: 0.1)
            return .max
        }
        let late = try await checked(videoDeck(["a.mp4"]), with: check)
        #expect(late.report.issues == [PPTXCheck.partlyChecked])
        #expect(calls.calls.isEmpty)
        #expect(late.left == [])
    }

    @Test func oneCheckGetsNoMoreTimeThanIsLeft() async throws {
        var limits = LibraryLimits()
        limits.pptxVideoSeconds = 25 // less than one check may take
        let calls = VideoCalls()
        var check = checker(limits)
        check.videoCheck = calls.check(answering: [.checkTimeout])
        let cut = try await checked(videoDeck(["a.mp4", "b.mp4"]), with: check)
        // Cut short by the common limit: not the fault of this video.
        #expect(cut.report.issues == [PPTXCheck.partlyChecked])
        #expect(!cut.report.isComplete)
        #expect(calls.calls.count == 1)
        #expect(calls.calls.allSatisfy { $0.seconds > 0 && $0.seconds <= 25 })

        // With its whole time it is the video that is too slow.
        check.limits.pptxVideoSeconds = 300
        let slow = try await checked(videoDeck(["a.mp4"]), with: check)
        #expect(slow.texts == ["On slide 1: \(PreflightIssue.checkTimeout.text)"])
        #expect(slow.ids == ["pptx.video"])
        #expect(!slow.report.isComplete)
        #expect(calls.calls.last?.seconds == LibraryLimits().openSeconds)
        #expect(slow.left == [])
    }

    @Test func aVideoAboveTheSizeLimitIsNotExtracted() async throws {
        var limits = LibraryLimits()
        limits.embeddedVideoBytes = 4
        let found = try await checked(videoDeck(["a.mp4"]), with: checker(limits))
        #expect(found.report.issues == [PPTXCheck.partlyChecked])
        #expect(found.left == [])
    }

    @Test func aVideoIsExtractedOnlyWithRoomForIt() async throws {
        let calls = VideoCalls()
        var check = checker()
        check.videoCheck = calls.check()
        let size = Int64("no video".utf8.count)

        check.freeSpace = { [limits = check.limits] _ in limits.freeBytes + size - 1 }
        #expect(try await checked(videoDeck(["a.mp4"]), with: check).report.issues == [PPTXCheck.partlyChecked])
        check.freeSpace = { _ in throw CocoaError(.fileReadUnknown) }
        #expect(try await checked(videoDeck(["a.mp4"]), with: check).report.issues == [PPTXCheck.partlyChecked])
        #expect(calls.calls.isEmpty)

        check.freeSpace = { [limits = check.limits] _ in limits.freeBytes + size }
        #expect(try await checked(videoDeck(["a.mp4"]), with: check).report.issues == [])
        #expect(calls.calls.count == 1)
    }

    @Test func aDamagedVideoPartIsToldAndTheOthersAreChecked() async throws {
        var zip = TestZip(videoDeck(["a.mp4", "b.mp4", "c.mp4"]).parts.sorted { $0.key < $1.key }
            .map { TestZip.Entry($0.key, $0.value) })
        for index in zip.entries.indices {
            let name = String(decoding: zip.entries[index].name, as: UTF8.self)
            if name == "ppt/media/a.mp4" || name == "ppt/media/b.mp4" { zip.entries[index].checksum ^= 1 }
        }
        let calls = VideoCalls()
        var check = checker()
        check.videoCheck = calls.check()
        let found = try await checked(zip.data, with: check)
        #expect(found.report.issues == [PPTXCheck.damaged])
        #expect(!found.report.isComplete)
        #expect(calls.calls.map(\.file.lastPathComponent) == ["pptx-video-3.mp4"])
        #expect(found.left == [])
    }

    @Test func manyVideosOnASlideAreReported() async throws {
        let calls = VideoCalls()
        var check = checker()
        check.videoCheck = calls.check()
        for count in [8, 9] {
            var made = deck([Slide("slide1.xml"),
                             Slide("slide2.xml", shapes: String(repeating: Deck.video(), count: count),
                                   relationships: Deck.videoRelationships())])
            made["ppt/media/movie.mp4"] = "movie"
            let found = try await checked(made, with: check)
            var expected = PPTXCheck.manyVideos
            expected.slides = [2]
            #expect(found.report.issues == (count > 8 ? [expected] : []))
        }
        #expect(calls.calls.count == 2) // once per deck
    }

    // MARK: Cancellation

    @Test func aCheckCancelledDuringAVideoCheckDoesNotLookGreen() async throws {
        try await inCheckFolder(videoDeck(["a.mp4"]).archive()) { job in
            let gate = AsyncGate()
            var check = checker()
            // As the real checks: nothing found when cancelled.
            check.videoCheck = { _, _, _ in
                _ = try? await gate.wait()
                return []
            }
            let task = Task { [check] in try await check.check(job) }
            try await untilTheCheckIsThere { gate.entered > 0 }
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(try FileManager.default.contentsOfDirectory(atPath: job.work.path) == [])
        }
    }

    @Test func aCheckCancelledBeforeAVideoIsWrittenWritesNothing() async throws {
        try await inCheckFolder(videoDeck(["a.mp4"]).archive()) { job in
            let isAsked = OSAllocatedUnfairLock(initialState: false)
            let answer = DispatchSemaphore(value: 0)
            let calls = VideoCalls()
            var check = checker()
            check.videoCheck = calls.check()
            check.freeSpace = { _ in
                isAsked.withLock { $0 = true }
                _ = answer.wait(timeout: .now() + 60)
                return .max
            }
            let task = Task { [check] in try await check.check(job) }
            try await untilTheCheckIsThere { isAsked.withLock { $0 } }
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
            answer.signal()
            try await Task.sleep(for: .milliseconds(100)) // the work goes on by itself; it must not write
            #expect(try FileManager.default.contentsOfDirectory(atPath: job.work.path) == [])
            #expect(calls.calls.isEmpty)
        }
    }

    @Test func aCancelledCheckDoesNotStart() async throws {
        try await inCheckFolder(deck().archive()) { job in
            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await checker().check(job)
            }
            await #expect(throws: CancellationError.self) { try await task.value }
        }
    }
}
