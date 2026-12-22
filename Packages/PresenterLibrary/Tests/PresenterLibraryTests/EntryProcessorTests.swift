import Foundation
import PresenterCore
import Testing
@testable import PresenterLibrary

private let damagedText = "The file is damaged or is not what its name says."
private let keynoteText = "Keynote decks can only be checked by Keynote."

private func entryProcessor() -> EntryProcessor { EntryProcessor(abandoned: AbandonedWork()) }

private func entryJob(_ kind: ItemKind, _ content: URL, _ bench: Bench) -> ProcessingJob {
    ProcessingJob(kind: kind, content: content, work: bench.work, pdfNotes: nil, progress: { _ in })
}

/// A file of this kind that nothing is wrong with, as the library would hold it.
private func goodContent(_ kind: ItemKind, in bench: Bench) async throws -> URL {
    switch kind {
    case .pdf:
        return try bench.pdf { _, context in context.fill(CGRect(x: 20, y: 20, width: 80, height: 60)) }
    case .images:
        return try bench.images([(try TestPictures.file(.png), "png")])
    case .video:
        return try await TestMovie(folder: bench.source).clip()
    case .powerpoint, .keynote, .html:
        let url = bench.source.appendingPathComponent(kind == .keynote ? "deck.key" : "deck.pptx")
        let data = kind == .keynote ? TestZip([.init("Index/Document.iwa", Data("slides".utf8))]).data : deck().archive()
        try data.write(to: url)
        return url
    }
}

enum KeynoteContent: CaseIterable {
    case zipFile, package, otherBytes, shortFile, emptyFile, emptyPackage, missing

    var isDeck: Bool { self == .zipFile || self == .package }

    fileprivate func make(at url: URL) throws {
        let zip = TestZip([.init("Index/Document.iwa", Data("slides".utf8))]).data
        switch self {
        case .zipFile: try zip.write(to: url)
        case .package:
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            try zip.write(to: url.appendingPathComponent("Index.zip"))
        case .otherBytes: try Data("This is no Keynote deck.".utf8).write(to: url)
        case .shortFile: try zip.prefix(3).write(to: url)
        case .emptyFile: try Data().write(to: url)
        case .emptyPackage: try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        case .missing: break
        }
    }
}

/// Which kind goes where. Serialized: the first tests draw through real players, on the main actor.
@Suite(.serialized, .timeLimit(.minutes(3))) struct EntryProcessorTests {
    @Test(arguments: [(ItemKind.pdf, SafePlacement.folder), (.images, .content), (.video, .folder)])
    func pagesAndVideosGetTheirAssets(kind: ItemKind, safe: SafePlacement) async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let content = try await goodContent(kind, in: bench)

        let outcome = try await entryProcessor().process(entryJob(kind, content, bench))

        #expect(outcome.report.issues == [])
        #expect(outcome.report.result.status == .green)
        #expect(outcome.safe == safe)
        #expect((outcome.slideCount, outcome.safeSlideCount, outcome.thumbnailCount) == (1, 1, 1))
        #expect(try bench.tree().contains("thumbs/0001.jpg"))
        #expect(try bench.tree().contains("safe/manifest.json") == (safe == .folder))
    }

    @Test func aPowerPointDeckIsCheckedAndGetsNoCopy() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = bench.source.appendingPathComponent("deck.pptx")
        try deck([.init("slide1.xml"), .init("slide2.xml")]).archive().write(to: url)

        let outcome = try await entryProcessor().process(entryJob(.powerpoint, url, bench))

        // Not even `assets.missing`: nothing has failed, the copy comes with the engine.
        #expect(outcome.report.issues == [])
        #expect(outcome.report.result.status == .green)
        #expect(outcome.slideCount == 2)
        #expect(outcome.safe == .none)
        #expect((outcome.safeSlideCount, outcome.thumbnailCount) == (0, 0))
        #expect(try bench.tree() == [])
    }

    @Test func aDamagedPowerPointDeckIsRed() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = bench.source.appendingPathComponent("deck.pptx")
        try Data("no archive".utf8).write(to: url)

        let outcome = try await entryProcessor().process(entryJob(.powerpoint, url, bench))

        #expect(outcome.report.result == PreflightResult(status: .red, issues: [
            "The deck is damaged or was saved in an unusual way. Open it in PowerPoint and save it again."]))
        #expect(outcome.report.issues.map(\.id) == ["file.damaged"])
        #expect(outcome.safe == .none && outcome.thumbnailCount == 0 && outcome.slideCount == nil)
    }

    @Test(arguments: KeynoteContent.allCases)
    func aKeynoteDeckIsOnlyLookedAt(content: KeynoteContent) async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let url = bench.source.appendingPathComponent("deck.key")
        try content.make(at: url)

        let outcome = try await entryProcessor().process(entryJob(.keynote, url, bench))

        #expect(outcome.report.issues.map(\.id) == (content.isDeck ? [] : ["file.damaged"]) + ["keynote.unchecked"])
        #expect(outcome.report.result == PreflightResult(status: content.isDeck ? .unchecked : .red,
                                                         issues: (content.isDeck ? [] : [damagedText]) + [keynoteText]))
        #expect(!outcome.report.isComplete)
        #expect(outcome.safe == .none && outcome.thumbnailCount == 0 && outcome.slideCount == nil)
        #expect(try bench.tree() == [])
    }

    @Test func htmlIsNotChecked() async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let outcome = try await entryProcessor().process(entryJob(.html, bench.source, bench))
        #expect(outcome.report == PreflightReport(issues: [], isComplete: false))
        #expect(outcome.safe == .none && outcome.thumbnailCount == 0)
    }

    @Test(arguments: [ItemKind.pdf, .images, .video, .powerpoint, .keynote])
    func aCancelledCheckGivesNoOutcome(kind: ItemKind) async throws {
        let bench = try Bench()
        defer { bench.remove() }
        let job = entryJob(kind, try await goodContent(kind, in: bench), bench)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await entryProcessor().process(job)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
