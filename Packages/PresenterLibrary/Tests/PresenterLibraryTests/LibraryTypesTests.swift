import Foundation
import PresenterCore
import PresenterPlayers
import Testing
@testable import PresenterLibrary

struct Badge: Sendable {
    var issues: [PreflightIssue]
    var isComplete = true
    var status: PreflightStatus
    var texts: [String] = []
}

@Test(arguments: [
    Badge(issues: [], status: .green),
    Badge(issues: [], isComplete: false, status: .unchecked),
    Badge(issues: [issue(.note, "N")], status: .green, texts: ["N"]),
    Badge(issues: [issue(.note, "N")], isComplete: false, status: .unchecked, texts: ["N"]),
    Badge(issues: [issue(.amber, "A")], status: .amber, texts: ["A"]),
    Badge(issues: [issue(.amber, "A")], isComplete: false, status: .amber, texts: ["A"]),
    Badge(issues: [issue(.red, "R")], status: .red, texts: ["R"]),
    Badge(issues: [issue(.red, "R")], isComplete: false, status: .red, texts: ["R"]),
    Badge(issues: [issue(.note, "N"), issue(.amber, "A1"), issue(.red, "R1"), issue(.amber, "A2"), issue(.red, "R2")],
          status: .red, texts: ["R1", "R2", "A1", "A2", "N"]),
    Badge(issues: [issue(.amber, "A", slides: [3])], status: .amber, texts: ["A (slide 3)"]),
    Badge(issues: [issue(.amber, "A", slides: [5, 2])], status: .amber, texts: ["A (slides 2, 5)"]),
    Badge(issues: [issue(.red, "R", slides: Array(1...10))], status: .red,
          texts: ["R (slides 1, 2, 3, 4, 5, 6, 7, 8, 9, 10)"]),
    Badge(issues: [issue(.red, "R", slides: Array(1...2000))], status: .red,
          texts: ["R (slides 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 and 1990 more)"]),
])
func badge(_ badge: Badge) {
    let report = PreflightReport(issues: badge.issues, isComplete: badge.isComplete)
    #expect(report.result == PreflightResult(status: badge.status, issues: badge.texts))
}

@Test func makeItemGivesANewItemEachTime() {
    let entry = record().entry
    let first = entry.makeItem()
    let second = entry.makeItem()

    #expect(first.id != second.id)
    #expect(first.title == "Talk")
    #expect(first.kind == .pdf)
    #expect(first.source == entry.source)
    #expect(first.libraryPath == "items/1A2B3C4D-0000-4000-8000-000000000001/deck-1A2B3C4D.pdf")
    #expect(first.safeMode == SafeModeAssets(directory: "items/1A2B3C4D-0000-4000-8000-000000000001/assets-1/safe",
                                             slideCount: 2))
    #expect(first.preflight == PreflightResult(status: .amber,
                                               issues: ["Some slides take over 2 seconds to draw. (slide 2)"]))
    #expect(first.pdfNotes == .right)
    #expect(first.endPolicy == nil)
}

@Test func theRecordBecomesTheEntry() {
    var stored = record(kind: .images, content: "deck-1A2B3C4D", safe: .content)
    #expect(stored.entry.safeMode == SafeModeAssets(directory: stored.entry.libraryPath, slideCount: 2))
    #expect(stored.entry.thumbnailCount == 2)
    #expect(stored.entry.processing == .done)

    stored.assets?.safe = .none
    #expect(stored.entry.safeMode == nil)
    stored.assets = nil
    stored.processing = .waiting
    #expect(stored.entry.safeMode == nil)
    #expect(stored.entry.thumbnailCount == 0)
    #expect(stored.entry.processing == .waiting)
    stored.processing = .interrupted
    #expect(stored.entry.processing == .interrupted)
}

@MainActor @Test(arguments: [
    (ItemKind.pdf, String?.some("pdf"), SafePlacement.folder), (.images, nil, .content), (.video, "MOV", .folder),
    (.powerpoint, "pptx", .folder), (.keynote, "key", .folder),
])
func itemPathsPassThePlayerFactory(kind: ItemKind, fileExtension: String?, safe: SafePlacement) throws {
    let base = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: base) }
    let paths = LibraryPaths(root: base.appendingPathComponent("library"))
    let content = LibraryPaths.deckName(fixtureID, fileExtension: fileExtension)
    let entry = record(kind: kind, content: content, safe: safe).entry
    try FileManager.default.createDirectory(at: paths.itemFolder(fixtureID).appendingPathComponent("assets-1/safe"),
                                            withIntermediateDirectories: true)
    let copy = paths.root.appendingPathComponent(entry.libraryPath)
    if kind == .images {
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: false)
    } else {
        try Data().write(to: copy)
    }

    let factory = OwnPlayerFactory(libraryRoot: paths.root, outputPixelSize: CGSize(width: 1920, height: 1080))
    let item = entry.makeItem()
    _ = try factory.makePlayer(for: item, mode: .safeMode)
    if kind == .pdf || kind == .images || kind == .video {
        _ = try factory.makePlayer(for: item, mode: .primary)
    }
}

@Test func refreshSetsOnlyWhatTheLibraryLearns() throws {
    var stored = record()
    stored.assets = nil
    stored.pdfNotes = nil
    stored.report = PreflightReport(issues: [], isComplete: false)
    var item = stored.entry.makeItem()
    item.title = "Renamed in the show"
    item.endPolicy = .hold

    let later = record().entry
    let refreshed = try #require(later.refresh(item))

    var expected = item
    expected.safeMode = later.safeMode
    expected.preflight = later.report.result
    expected.pdfNotes = .right
    #expect(refreshed == expected)
    #expect(refreshed != item)
    // And back: what the library has taken away is taken from the item too.
    #expect(stored.entry.refresh(refreshed) == item)
}

@Test func refreshOfAnotherEntrysItemIsNil() {
    let other = record(id: LibraryID()).entry
    #expect(record().entry.refresh(other.makeItem()) == nil)
}

@Test func importReasonsNameSizesAndNoPaths() {
    #expect(ImportError.tooLarge(limit: 4_000_000_000).reason == "This is larger than the limit of 4 GB.")
    #expect(ImportError.notEnoughSpace(needed: 2_000_000_001).reason == "There is not enough free space: 2.1 GB is needed.")
    #expect(ImportError.tooLarge(limit: .max).reason.hasSuffix(" GB."))
    #expect(ImportError.unsupportedType(advice: nil).reason == "This type of file cannot be imported.")
    #expect(ImportError.unsupportedType(advice: "Convert it to MP4.").reason
            == "This type of file cannot be imported. Convert it to MP4.")
}
