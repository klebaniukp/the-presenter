import CoreGraphics
import Foundation
import os
import PDFKit
import PresenterCore
import Testing
@testable import PresenterLibrary

// MARK: PDF text

private let activePage = "/MediaBox [0 0 320 180]"

/// The entries of a page with these annotations, each given as the entries of its dictionary.
private func activeAnnotated(_ annotations: [String]) -> String {
    let list = annotations.map { "<< /Type /Annot /Rect [0 0 10 10] \($0) >>" }.joined(separator: " ")
    return "\(activePage) /Annots [\(list)]"
}

private func activeLink(_ action: String) -> String { "/Subtype /Link /A << \(action) >>" }

private let activeScreen = "/Subtype /Screen"

/// One thing that could be in a PDF, and what the scan makes of the page that holds it.
struct ActiveCase: Sendable, CustomTestStringConvertible {
    enum Finding: Sendable { case media, scripts, nothing }

    let testDescription: String
    let page: String // entries of the page dictionary, besides its box
    let finding: Finding

    private init(_ name: String, page: String, _ finding: Finding) {
        testDescription = name
        self.page = page
        self.finding = finding
    }

    static func annotation(_ name: String, _ entries: String, _ finding: Finding) -> ActiveCase {
        ActiveCase(name, page: activeAnnotated([entries]), finding)
    }

    static func link(_ name: String, _ action: String, _ finding: Finding) -> ActiveCase {
        annotation(name, activeLink(action), finding)
    }

    static func page(_ name: String, _ entries: String, _ finding: Finding) -> ActiveCase {
        ActiveCase(name, page: "\(activePage) \(entries)", finding)
    }
}

private let activeCases: [ActiveCase] = [
    .annotation("Screen annotation", "/Subtype /Screen", .media),
    .annotation("Movie annotation", "/Subtype /Movie", .media),
    .annotation("Sound annotation", "/Subtype /Sound", .media),
    .annotation("RichMedia annotation", "/Subtype /RichMedia", .media),
    .annotation("3D annotation", "/Subtype /3D", .media),
    .annotation("hidden Screen annotation", "/Subtype /Screen /F 2", .media),
    .annotation("escaped subtype", "/Subtype /Scr#65en", .media),
    .link("Movie action", "/S /Movie", .media),
    .link("Sound action", "/S /Sound", .media),
    .link("Rendition action", "/S /Rendition /JS (x)", .media),
    .link("RichMediaExecute action", "/S /RichMediaExecute", .media),
    .link("launch of a video, by name", "/S /Launch /F (clips/Intro.MP4)", .media),
    .link("launch of a video, by specification", "/S /Launch /F << /Type /Filespec /F (a.mp4) >>", .media),
    .link("launch, Unicode name first", "/S /Launch /F << /F (a.bin) /UF (a.webm) >>", .media),
    .link("launch, Windows name", "/S /Launch /Win << /F (a.avi) >>", .media),
    .link("relative link to a video", "/S /URI /URI (run/clip.mov)", .media),
    .link("file link to sound", "/S /URI /URI (FILE:///Users/x/clip.wav)", .media),
    .link("go to a video file", "/S /GoToR /F (clip.m4v)", .media),
    .link("relative link with a time", "/S /URI /URI (a.mp4#t=10)", .media),
    .link("relative link with a query", "/S /URI /URI (clips/a.mp4?x=1)", .media),
    .link("file link with a time", "/S /URI /URI (file:///x/a.mp4#t=5)", .media),
    .link("path with a drive letter", "/S /URI /URI (C:\\\\clips\\\\a.mp4)", .media),
    .link("run link", "/S /URI /URI (run:a.mp4)", .media),
    .link("launch of a name with a number sign", "/S /Launch /F (clip#1.mp4)", .media),
    .link("go to a name with a number sign", "/S /GoToR /F (clip#1.mp4)", .media),
    .link("relative link to a page that is given a video", "/S /URI /URI (show.html?file=a.mp4)", .nothing),
    .link("web link to a video with a time", "/S /URI /URI (https://example.com/a.mp4#t=1)", .nothing),
    .annotation("video behind a mouse action", "/Subtype /Widget /AA << /U << /S /Movie >> >>", .media),

    .link("launch of a program", "/S /Launch /F (Demo.app)", .scripts),
    .link("launch without a file", "/S /Launch", .scripts),
    .link("script on a link", "/S /JavaScript /JS (app.alert\\(1\\))", .scripts),
    .link("script second in a chain", "/S /GoTo /Next << /S /JavaScript /JS (x) >>", .scripts),
    .link("script in a chain array", "/S /GoTo /Next [<< /S /GoTo >> << /S /JavaScript /JS (x) >>]", .scripts),
    .annotation("script behind a page-open action", "/Subtype /Widget /AA << /PO << /S /JavaScript /JS (x) >> >>",
                .scripts),
    .page("script when the page opens", "/AA << /O << /S /JavaScript /JS (x) >> >>", .scripts),
    .page("script when the page closes", "/AA << /C << /S /JavaScript /JS (x) >> >>", .scripts),

    .link("web link to a video", "/S /URI /URI (https://example.com/clip.mp4)", .nothing),
    .link("web link", "/S /URI /URI (https://example.com/)", .nothing),
    .link("mail link", "/S /URI /URI (mailto:a@example.mov)", .nothing),
    .link("relative link to a document", "/S /URI /URI (notes.pdf)", .nothing),
    .link("link within the file", "/S /GoTo /D [3 0 R /Fit]", .nothing),
    .link("go to another PDF", "/S /GoToR /F (other.pdf)", .nothing),
    .annotation("text comment", "/Subtype /Text /Contents (clip.mp4)", .nothing),
    .annotation("file attachment", "/Subtype /FileAttachment /FS << /Type /Filespec /F (clip.mp4) >>", .nothing),
    .annotation("field that formats", "/Subtype /Widget /AA << /F << /S /JavaScript /JS (x) >> >>", .nothing),
    .page("no annotation", "", .nothing),
    .page("annotations that are no array", "/Annots << /Subtype /Screen >>", .nothing),
    .page("entries that are no annotation", "/Annots [null 99 0 R 7 (Screen) /Screen []]", .nothing),
]

private func activeScan(_ url: URL, pages: Int, limits: LibraryLimits = LibraryLimits()) async throws
    -> PDFActiveContent {
    try await runBlocking(stall: 10, abandoned: AbandonedWork()) { probe in
        PDFActiveContent.scan(url, pages: pages, limits: limits, probe: probe)
    }
}

private func activeSummary(_ found: PDFActiveContent) -> String {
    "media \(found.media) scripts \(found.scripts) complete \(found.isComplete)"
}

/// A deck with something drawn on every page: a white one would get `pdf.blank`.
private func activeDeck(_ bench: Bench, pages: [String]) throws -> URL {
    let box = "0 0 0 rg 0 0 100 100 re f"
    return try bench.rawPDF("drawn.pdf", pages: pages.map { "\($0) /Contents \(pages.count + 3) 0 R" },
                            objects: ["<< /Length \(box.utf8.count) >>\nstream\n\(box)\nendstream"])
}

private func activeWriterOutcome(_ url: URL, _ bench: Bench, limits: LibraryLimits = LibraryLimits()) async throws
    -> ProcessingOutcome {
    let writer = AssetWriter(limits: limits, abandoned: AbandonedWork())
    return try await writer.process(ProcessingJob(kind: .pdf, content: url, work: bench.work, pdfNotes: nil,
                                                  progress: { _ in }))
}

// MARK: Tests

@Suite(.timeLimit(.minutes(1))) struct PDFActiveContentTests {
    @Test(arguments: activeCases)
    func eachThingIsFoundOnItsPageOrLeftAlone(one: ActiveCase) async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.rawPDF(pages: [activePage, one.page])

        let found = try await activeScan(url, pages: 2)

        #expect(found.media == (one.finding == .media ? [2] : []))
        #expect(found.scripts == (one.finding == .scripts ? [2] : []))
        #expect(found.isComplete)
    }

    @Test func eachPageIsNamedOnceAndCanBeInBothLists() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let both = activeAnnotated([activeScreen, activeScreen + " /A << /S /Rendition >>",
                                    activeLink("/S /JavaScript /JS (x)")])
        let url = try bench.rawPDF(pages: [both, activePage, activeAnnotated([activeScreen])])

        #expect(activeSummary(try await activeScan(url, pages: 3)) == "media [1, 3] scripts [1] complete true")
        #expect(activeSummary(try await activeScan(url, pages: 2)) == "media [1] scripts [1] complete true")
        // More pages than CoreGraphics has: they were not looked at.
        #expect(activeSummary(try await activeScan(url, pages: 4)) == "media [1, 3] scripts [1] complete false")
    }

    @Test func aPlainLinkOfCoreGraphicsIsNothing() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let link = try #require(URL(string: "https://example.com/talk.mp4"))
        let url = try bench.pdf { _, context in context.setURL(link as CFURL, for: CGRect(x: 0, y: 0, width: 50, height: 20)) }
        #expect(PDFDocument(url: url)?.page(at: 0)?.annotations.count == 1) // the fixture has its link

        #expect(activeSummary(try await activeScan(url, pages: 1)) == "media [] scripts [] complete true")
    }

    @Test func whatNamesNoPageIsNothing() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let catalog = "/OpenAction << /S /JavaScript /JS (x) >> /Names << /JavaScript << /Names [(a) << /S "
            + "/JavaScript /JS (x) >>] >> /EmbeddedFiles << /Names [(clip.mp4) << /Type /Filespec /F (clip.mp4) >>] >> >>"
        let url = try bench.rawPDF(pages: [activePage], catalog: catalog)

        #expect(activeSummary(try await activeScan(url, pages: 1)) == "media [] scripts [] complete true")
    }

    // MARK: Hostile files

    /// The stall of `activeScan` is what fails this test if the walk does not end: such a scan reports no progress.
    @Test(arguments: ["/Next 4 0 R", "/Next [4 0 R]", "/Next [4 0 R 4 0 R 4 0 R]"])
    func aChainThatLeadsBackEnds(next: String) async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.rawPDF(pages: [activeAnnotated(["/Subtype /Link /A 4 0 R", activeScreen])],
                                   objects: ["<< /S /JavaScript /JS (x) \(next) >>"])

        #expect(activeSummary(try await activeScan(url, pages: 1)) == "media [1] scripts [1] complete false")
    }

    @Test(arguments: [(16, true), (17, false)])
    func sixteenActionsOfOneEntryAreLookedAt(count: Int, isComplete: Bool) async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let others = String(repeating: "<< /S /GoTo >> ", count: count - 2)
        let url = try bench.rawPDF(pages: [
            activeAnnotated([activeLink("/S /GoTo /Next [\(others)<< /S /Movie >>]")]),
        ])

        let found = try await activeScan(url, pages: 1)

        #expect(found.media == (isComplete ? [1] : [])) // the movie is the sixteenth, then the seventeenth
        #expect(found.isComplete == isComplete)
    }

    @Test(arguments: [(4_096, true), (4_097, false), (5_000, false)])
    func aLongTargetIsNotRead(length: Int, isRead: Bool) async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let name = String(repeating: "a", count: length - 4) + ".mp4"
        let url = try bench.rawPDF(pages: [activeAnnotated([activeLink("/S /GoToR /F (\(name))")])])

        let found = try await activeScan(url, pages: 1)

        #expect(found.media == (isRead ? [1] : []))
        #expect(found.isComplete == isRead)
    }

    @Test func theLimitOnAnnotationsCountsRepeatsAndKeepsWhatWasFound() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        // One array of four entries, two of them no dictionaries, shared by three pages.
        let shared = "\(activePage) /Annots 6 0 R"
        let url = try bench.rawPDF(pages: [shared, shared, shared], objects: [
            "[<< /Subtype /Screen >> null 7 << /Subtype /Text >>]",
        ])
        var limits = LibraryLimits()

        limits.pdfAnnotations = 12
        #expect(activeSummary(try await activeScan(url, pages: 3, limits: limits))
            == "media [1, 2, 3] scripts [] complete true")
        limits.pdfAnnotations = 5
        #expect(activeSummary(try await activeScan(url, pages: 3, limits: limits))
            == "media [1, 2] scripts [] complete false")
        limits.pdfAnnotations = 4
        #expect(activeSummary(try await activeScan(url, pages: 3, limits: limits))
            == "media [1] scripts [] complete false")
    }

    @Test func theLimitOnTimeStopsTheScan() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.rawPDF(pages: [activeAnnotated([activeScreen])])
        var limits = LibraryLimits()
        limits.pdfScanSeconds = 0

        let found = try await activeScan(url, pages: 1, limits: limits)

        #expect(activeSummary(found) == "media [] scripts [] complete false")
        #expect(found.issues.map(\.id) == ["pdf.partly-checked"])
    }

    @Test func aCancelledScanStopsAtOnce() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.rawPDF(pages: [activeAnnotated([activeScreen])])
        let started = OSAllocatedUnfairLock(initialState: false)
        let result = OSAllocatedUnfairLock<String?>(initialState: nil)
        let task = Task {
            try await runBlocking(stall: nil, abandoned: AbandonedWork()) { probe in
                started.withLock { $0 = true }
                while !probe.isCancelled { usleep(1_000) }
                let found = PDFActiveContent.scan(url, pages: 1, limits: LibraryLimits(), probe: probe)
                result.withLock { $0 = activeSummary(found) }
            }
        }
        try await eventually { started.withLock { $0 } }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }

        try await eventually { result.withLock { $0 != nil } }
        #expect(result.withLock { $0 } == "media [] scripts [] complete false")
    }

    @Test(arguments: ["https://mermaid.live/edit#", "HTTP://example.com/?q=", "mailto:a@example.com?body=",
                      "data:video/mp4;base64,"])
    func aLongWebLinkIsLeftAlone(start: String) async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let link = "/S /URI /URI (\(start)\(String(repeating: "a", count: 5_000)).mp4)"
        let url = try bench.rawPDF(pages: [
            activeAnnotated([activeLink(link)]),
            activeAnnotated([activeLink("/S /GoTo /Next << \(link) >>")]),
            activeAnnotated([activeLink("/S /GoTo /Next [<< /S /GoTo >> << \(link) >>]")]),
        ])

        #expect(activeSummary(try await activeScan(url, pages: 3)) == "media [] scripts [] complete true")
    }

    @Test(arguments: ["file:///x/", "clips/", "run:", "C:/clips/"])
    func theLengthLimitHoldsForALocalAddress(start: String) async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let link = "/S /URI /URI (\(start)\(String(repeating: "a", count: 5_000)).mp4)"
        let url = try bench.rawPDF(pages: [
            activeAnnotated([activeLink(link)]),
            activeAnnotated([activeLink("/S /GoTo /Next << \(link) >>")]),
        ])

        #expect(activeSummary(try await activeScan(url, pages: 2)) == "media [] scripts [] complete false")
    }

    @Test func aDeckWithALongWebLinkStaysGreen() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let link = "https://mermaid.live/edit#" + String(repeating: "a", count: 5_000)
        let url = try activeDeck(bench, pages: [activeAnnotated([activeLink("/S /URI /URI (\(link))")])])

        let outcome = try await activeWriterOutcome(url, bench)

        #expect(outcome.report.issues == [])
        #expect(outcome.report.result.status == .green)
    }

    // MARK: Between two actions

    /// The stall watch of `runBlocking` starts again at each of these, so what was found is not thrown away while the
    /// actions of one annotation are read.
    @Test func progressIsReportedBeforeEveryAction() throws {
        let bench = try Bench()
        defer { bench.remove() }
        let others = String(repeating: "<< /S /GoTo >> ", count: 15)
        let url = try bench.rawPDF(pages: [activeAnnotated([activeLink("/S /GoTo /Next [\(others)]")])])
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let probe = BlockingProbe(isSettled: { false }, noteProgress: { calls.withLock { $0 += 1 } })

        let found = PDFActiveContent.scan(url, pages: 1, limits: LibraryLimits(), probe: probe)

        #expect(found.isComplete)
        #expect(calls.withLock { $0 } == 18) // the page, the annotation and its 16 actions
    }

    @Test func aCancelBetweenTwoActionsStopsThere() throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.rawPDF(pages: [
            activeAnnotated([activeLink("/S /Movie /Next << /S /JavaScript /JS (x) >>")]),
        ])
        // The fourth call is the one before the second action.
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let probe = BlockingProbe(isSettled: { calls.withLock { $0 >= 4 } },
                                  noteProgress: { calls.withLock { $0 += 1 } })

        let found = PDFActiveContent.scan(url, pages: 1, limits: LibraryLimits(), probe: probe)

        #expect(activeSummary(found) == "media [1] scripts [] complete false")
    }

    @Test func theTimeLimitIsLookedAtBetweenTwoActions() throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.rawPDF(pages: [
            activeAnnotated([activeLink("/S /Movie /Next << /S /JavaScript /JS (x) >>")]),
        ])
        var limits = LibraryLimits()
        limits.pdfScanSeconds = 1
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let probe = BlockingProbe(isSettled: { false }, noteProgress: {
            let call = calls.withLock { $0 += 1; return $0 }
            if call == 4 { usleep(1_100_000) } // before the second action
        })

        let found = PDFActiveContent.scan(url, pages: 1, limits: limits, probe: probe)

        #expect(activeSummary(found) == "media [1] scripts [] complete false")
    }

    // MARK: Files as they come

    @Test func aWrongCrossReferenceTableIsRebuilt() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try bench.rawPDF(pages: [activePage, "\(activePage) /Annots [5 0 R]"],
                                   objects: ["<< /Type /Annot /Subtype /Screen /Rect [0 0 10 10] >>"])
        var data = try Data(contentsOf: url)
        data.insert(contentsOf: Data("% moves every object\n".utf8), at: 9)
        try data.write(to: url)

        #expect(activeSummary(try await activeScan(url, pages: 2)) == "media [2] scripts [] complete true")
    }

    @Test func anOwnerPasswordDoesNotHideAnything() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let plain = try bench.rawPDF(pages: [activeAnnotated([activeLink("/S /Launch /F (a.mp4)")])])
        let url = bench.source.appendingPathComponent("owner.pdf")
        let document = try #require(PDFDocument(url: plain))
        #expect(document.write(to: url, withOptions: [.ownerPasswordOption: "owner"]))
        #expect(PDFDocument(url: url)?.isEncrypted == true)

        #expect(activeSummary(try await activeScan(url, pages: 1)) == "media [1] scripts [] complete true")
    }

    @Test func aUserPasswordOrACutFileIsNotChecked() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let locked = try bench.pdf("locked.pdf", password: "secret")
        let whole = try bench.rawPDF(pages: [activeAnnotated([activeScreen])])
        let cut = bench.source.appendingPathComponent("cut.pdf")
        try Data(contentsOf: whole).prefix(60).write(to: cut)
        let missing = bench.source.appendingPathComponent("missing.pdf")

        for url in [locked, cut, missing] {
            #expect(activeSummary(try await activeScan(url, pages: 1)) == "media [] scripts [] complete false",
                    "\(url.lastPathComponent)")
        }
        let outcome = try await activeWriterOutcome(locked, bench)
        #expect(outcome.report.issues.map(\.id) == ["file.password"])
    }

    // MARK: Catalogue and the entry's report

    @Test func theIssuesAreThoseOfTheCatalogue() {
        let found = PDFActiveContent(media: [2, 5], scripts: [3], isComplete: false)

        #expect(found.issues == [
            issue(.amber, "Video, sound or other media on these pages will not play. Show it as a separate item.",
                  slides: [2, 5]).withID("pdf.media"),
            issue(.note, "Buttons or animations that need a script or another program will not work.", slides: [3])
                .withID("pdf.scripts"),
            issue(.amber, "This PDF is too complex to be checked fully for video and sound. Test it before the show.")
                .withID("pdf.partly-checked"),
        ])
        #expect(PDFActiveContent().issues == [])
    }

    @Test func mediaMakesTheEntryAmber() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try activeDeck(bench, pages: [activePage, activeAnnotated([activeScreen])])

        let outcome = try await activeWriterOutcome(url, bench)

        #expect(outcome.report.issues.map(\.id) == ["pdf.media"])
        #expect(outcome.report.isComplete)
        #expect(outcome.report.result.status == .amber)
        #expect(outcome.report.result.issues.first?.hasSuffix("(slide 2)") == true)
        #expect(outcome.safe == .folder)
    }

    @Test(arguments: [activeLink("/S /URI /URI (https://example.com/a.mp4)"), activeLink("/S /JavaScript /JS (x)")])
    func linksAndScriptsLeaveTheEntryGreen(annotation: String) async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try activeDeck(bench, pages: [activeAnnotated([annotation])])

        #expect(try await activeWriterOutcome(url, bench).report.result.status == .green)
    }

    @Test func aScanThatReachesALimitLeavesTheCheckIncompleteAndTheCopyWritten() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = try activeDeck(bench, pages: [activeAnnotated([activeScreen, activeScreen])])
        var limits = LibraryLimits()
        limits.pdfAnnotations = 1

        let outcome = try await activeWriterOutcome(url, bench, limits: limits)

        #expect(outcome.report.issues.map(\.id) == ["pdf.media", "pdf.partly-checked"])
        #expect(!outcome.report.isComplete)
        #expect(outcome.safe == .folder)
        #expect(outcome.thumbnailCount == 1)
    }
}

private extension PreflightIssue {
    func withID(_ id: String) -> PreflightIssue {
        var issue = self
        issue.id = id
        return issue
    }
}
