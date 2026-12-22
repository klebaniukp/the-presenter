import CoreGraphics
import Foundation
import os
import PresenterCore
import PresenterPlayers
import Testing
@testable import PresenterLibrary

/// The library with its real checks, from the file on the stick to the player of the show.

/// What only catches a hang: the checks run at utility priority, so a loaded Mac may take long.
private let patience = 60

/// A place for the library and a folder for the sources. The library of the app itself must stay as it is.
private func withRun(_ body: (LibraryPlace, Bench) async throws -> Void) async throws {
    let appLibrary = try Library.defaultRoot().path
    let existed = FileManager.default.fileExists(atPath: appLibrary)
    let bench = try Bench()
    defer { bench.remove() }
    try await LibraryPlace.with { try await body($0, bench) }
    #expect(FileManager.default.fileExists(atPath: appLibrary) == existed, "a test made the library of the app")
}

/// A check is `done` before its work folder is removed, so this is waited for.
private func workIsCleared(_ place: LibraryPlace, in root: URL? = nil) async throws {
    try await eventually(within: patience) { (try? place.staged(in: root).isEmpty) == true }
}

private func talkPDF(_ bench: Bench, _ name: String = "Talk.pdf", pages: Int = 2) throws -> URL {
    try bench.pdf(name, pages: pages) { page, context in
        context.fill(CGRect(x: 20, y: 20, width: 40 + page % 200, height: 60))
    }
}

private func source(_ data: Data, _ name: String, in bench: Bench) throws -> URL {
    let url = bench.source.appendingPathComponent(name)
    try data.write(to: url)
    return url
}

private func twoPictures(_ bench: Bench) throws -> URL {
    let png = try TestPictures.file(.png)
    return try bench.images([(png, "png"), (png, "png")])
}

private let keynoteArchive = TestZip([.init("Index/Document.iwa", Data("slides".utf8))]).data

/// Loads and starts the item's player, muted, waits for its first event and stops it.
@MainActor private func firstPosition(_ item: Item, _ mode: PlaybackMode, from factory: OwnPlayerFactory) async throws -> Position {
    let player = try factory.makePlayer(for: item, mode: mode)
    player.isMuted = true
    defer { player.stop() }
    try await player.preload()
    var events: [PlayerEvent] = []
    player.start(at: 1, loops: false) { events.append($0) }
    let end = ContinuousClock.now + .seconds(patience)
    while events.isEmpty {
        try #require(ContinuousClock.now < end, "\(item.title): no event in \(patience) s")
        try await Task.sleep(for: .milliseconds(5))
    }
    guard case .started(let position) = events[0] else { throw TestFailure("\(events[0])", #_sourceLocation) }
    return position
}

@MainActor private func play(_ entries: [LibraryEntry], at root: URL) async throws {
    let factory = OwnPlayerFactory(libraryRoot: root, outputPixelSize: CGSize(width: 320, height: 180))
    for entry in entries {
        let item = entry.makeItem()
        switch entry.kind {
        case .pdf, .images, .video:
            for mode in [PlaybackMode.primary, .safeMode] {
                let position = try await firstPosition(item, mode, from: factory)
                #expect(position.slide == 1 && position.count == entry.slideCount, "\(entry.kind) \(mode)")
            }
        case .powerpoint, .keynote, .html:
            do {
                _ = try factory.makePlayer(for: item, mode: .primary)
                Issue.record("\(entry.kind) has a player")
            } catch {
                #expect(error.reason == "format not supported")
            }
        }
    }
}

/// `count` bytes of a video that stays good: `url` with a box of filler after it.
private func padded(_ url: URL, to count: Int, with filler: Data) throws -> Data {
    let movie = try Data(contentsOf: url)
    let size = count - movie.count
    var data = movie
    withUnsafeBytes(of: UInt32(size).bigEndian) { data.append(contentsOf: $0) }
    data.append(Data("free".utf8))
    while data.count < count { data.append(filler.prefix(count - data.count)) }
    return data
}

/// Serialized: each test keeps the Mac busy, and the players use the main actor.
@Suite(.serialized, .timeLimit(.minutes(5))) struct LibraryRunTests {
    @Test func eachKindIsImportedCheckedAndPlayed() async throws {
        try await withRun { place, bench in
            let library = try await Library.open(root: place.root)
            let sources: [(ItemKind, URL, slides: Int?, thumbnails: Int)] = [
                (.pdf, try talkPDF(bench), 2, 2),
                (.images, try twoPictures(bench), 2, 2),
                (.video, try await TestMovie(folder: bench.source).clip(), 1, 1),
                (.powerpoint, try source(deck().archive(), "Deck.pptx", in: bench), 1, 0),
                (.keynote, try source(keynoteArchive, "Deck.key", in: bench), nil, 0),
            ]
            var entries: [LibraryEntry] = []
            for (kind, url, slides, thumbnails) in sources {
                let added = try await library.added(url)
                let done = try await library.reaches(.done, added.id, within: patience)
                #expect(done.kind == kind)
                #expect(done.slideCount == slides, "\(kind)")
                #expect(done.thumbnailCount == thumbnails, "\(kind)")
                for slide in 0..<thumbnails {
                    let thumbnail = try #require(library.thumbnailURL(done, slide: slide + 1))
                    #expect(FileManager.default.fileExists(atPath: thumbnail.path), "\(kind)")
                }
                let badge = kind == .keynote
                    ? PreflightResult(status: .unchecked, issues: ["Keynote decks can only be checked by Keynote."])
                    : PreflightResult(status: .green, issues: [])
                #expect(done.report.result == badge, "\(kind)")
                let safe: String? = switch kind {
                case .pdf, .video: "items/\(done.id.log)/assets-1/safe"
                case .images: done.libraryPath
                case .powerpoint, .keynote, .html: nil
                }
                #expect(done.safeMode?.directory == safe, "\(kind)")
                entries.append(done)
            }
            try await play(entries, at: library.root)
            await library.close()
            try await workIsCleared(place)
        }
    }

    @Test func wrongFilesAreBadged() async throws {
        try await withRun { place, bench in
            let png = try TestPictures.file(.png)
            let photos = bench.source.appendingPathComponent("Photos", isDirectory: true)
            try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: false)
            try png.write(to: photos.appendingPathComponent("a.png"))
            try png.prefix(png.count / 2).write(to: photos.appendingPathComponent("b.png"))
            let cases: [(URL, PreflightResult)] = [
                (try source(Data("%PDF-1.4\nno document".utf8), "Broken.pdf", in: bench),
                 PreflightResult(status: .red, issues: ["The file is damaged or is not what its name says."])),
                (photos, PreflightResult(status: .amber,
                                         issues: ["An image is incomplete and may be partly grey. (slide 2)"])),
                (try source(png, "Photo.png", in: bench), PreflightResult(status: .green, issues: [])),
            ]
            let library = try await Library.open(root: place.root)
            var entries: [LibraryEntry] = []
            for (url, badge) in cases {
                let added = try await library.added(url)
                let done = try await library.reaches(.done, added.id, within: patience)
                #expect(done.report.result == badge, "\(done.title)")
                entries.append(done)
            }
            #expect(entries[0].safeMode == nil && entries[0].thumbnailCount == 0)
            let single = entries[2]
            #expect(single.kind == .images && single.title == "Photo")
            #expect(single.safeMode == SafeModeAssets(directory: single.libraryPath, slideCount: 1))
            #expect(try place.names(library.root.appendingPathComponent(single.libraryPath)) == ["0001.png"])
            await library.close()
        }
    }

    @Test func choosingTheNotesSideOfAWidePDFMakesANewCopy() async throws {
        try await withRun { place, bench in
            let url = try bench.pdf(size: CGSize(width: 640, height: 180)) { _, context in
                context.setFillColor(Colour.green.cg)
                context.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
                context.setFillColor(Colour.magenta.cg) // the notes half
                context.fill(CGRect(x: 320, y: 0, width: 320, height: 180))
            }
            let library = try await Library.open(root: place.root)
            let id = try await library.added(url).id
            let wide = try await library.reaches(.done, id, within: patience)
            #expect(wide.report.issues.map(\.id) == ["pdf.wide"])
            func firstSlide(_ entry: LibraryEntry) throws -> Pixels {
                let folder = library.root.appendingPathComponent(try #require(entry.safeMode).directory)
                return try Pixels(picture(at: folder.appendingPathComponent("0001.jpg")))
            }
            #expect(try firstSlide(wide).contains(.magenta, tolerance: 60))
            let item = wide.makeItem()

            try await library.setPDFNotes(.right, for: id)
            let done = try await library.reaches(.done, id, within: patience)

            #expect(done.report.result == PreflightResult(status: .green, issues: []))
            #expect(done.safeMode?.directory == "items/\(id.log)/assets-2/safe")
            let slide = try firstSlide(done)
            #expect((slide.width, slide.height) == (3840, 2160))
            #expect(!slide.contains(.magenta, tolerance: 120))
            #expect(slide.centre.isClose(to: .green))
            let refreshed = try #require(done.refresh(item))
            #expect(refreshed.id == item.id)
            #expect(refreshed.safeMode == done.safeMode && refreshed.pdfNotes == .right)
            #expect(refreshed.preflight.status == .green)
            await library.close()
        }
    }

    @Test func anImportCutAtAnyStepIsWholeOrGone() async throws {
        try await withRun { place, bench in
            let checks = EntryProcessor(abandoned: place.abandoned)
            let disks = OSAllocatedUnfairLock(initialState: [LibrarySystem.Step: URL]())
            let library = try await place.open(processor: checks, step: { step in
                let copy = place.crashCopy()
                disks.withLock { $0[step] = copy }
            })
            let url = try talkPDF(bench)
            let id = try await library.added(url).id
            try await library.reaches(.done, id, within: patience)
            try await library.remove(id)
            await library.close()

            for step in [LibrarySystem.Step.willCommit, .committed, .attemptSaved, .assetsMoved, .evicted] {
                let disk = try #require(disks.withLock { $0[step] }, "\(step)")
                let isThere = step != .willCommit && step != .evicted
                let reopened = try await place.open(root: disk, processor: checks)
                let entries = await reopened.entries
                #expect(entries.map(\.id) == (isThere ? [id] : []), "\(step)")
                #expect(await reopened.problems.isEmpty)
                #expect(try place.staged(in: disk).isEmpty)
                #expect(try place.items(in: disk) == (isThere ? [id.log] : []))
                if let entry = entries.first {
                    #expect(entry.processing == .waiting && entry.safeMode == nil && entry.thumbnailCount == 0)
                    #expect(try Data(contentsOf: disk.appendingPathComponent(entry.libraryPath)) == Data(contentsOf: url))
                }
                await reopened.resumeUnfinished()
                if isThere {
                    let done = try await reopened.reaches(.done, id, within: patience)
                    #expect(done.report.result.status == .green, "\(step)")
                    #expect(done.safeMode == SafeModeAssets(directory: "items/\(id.log)/assets-1/safe", slideCount: 2))
                    #expect(done.thumbnailCount == 2)
                    let safe = disk.appendingPathComponent("items/\(id.log)/assets-1/safe")
                    #expect(try place.names(safe) == ["0001.jpg", "0002.jpg", "manifest.json"])
                }
                await reopened.close()
                try await workIsCleared(place, in: disk)
            }
        }
    }

    @Test func fiveImportsAtOnce() async throws {
        try await withRun { place, bench in
            let package = bench.source.appendingPathComponent("Deck.key", isDirectory: true)
            try FileManager.default.createDirectory(at: package, withIntermediateDirectories: false)
            try keynoteArchive.write(to: package.appendingPathComponent("Index.zip"))
            let sources = [
                try talkPDF(bench), try twoPictures(bench), try await TestMovie(folder: bench.source).clip(),
                try source(deck().archive(), "Deck.pptx", in: bench), package,
            ]
            let library = try await Library.open(root: place.root)

            let outcomes = try await withThrowingTaskGroup(of: ImportOutcome.self) { group in
                for url in sources { group.addTask { try await library.importFile(at: url) } }
                return try await group.reduce(into: []) { $0.append($1) }
            }

            let ids = outcomes.compactMap { if case .added(let entry) = $0 { entry.id } else { nil } }
            #expect(ids.count == 5)
            var statuses: [ItemKind: PreflightStatus] = [:]
            for id in ids {
                let done = try await library.reaches(.done, id, within: patience)
                statuses[done.kind] = done.report.result.status
            }
            #expect(statuses == [.pdf: .green, .images: .green, .video: .green, .powerpoint: .green, .keynote: .unchecked])
            #expect(await library.entries.count == 5)
            await library.close()
            try await workIsCleared(place)
        }
    }

    @Test func aRealCheckThatIsCancelledLeavesNothingBehind() async throws {
        try await withRun { place, bench in
            let library = try await Library.open(root: place.root)
            let log = await ChangeLog.of(library)
            // Long enough that the cancel comes while its pages are drawn.
            let id = try await library.added(try talkPDF(bench, pages: 300)).id
            let next = try await library.added(try talkPDF(bench, "Next.pdf", pages: 1)).id
            try await eventually(within: patience) {
                log.entries.contains {
                    if $0.id == id, case .running(let progress) = $0.processing { progress > 0 } else { false }
                }
            }

            await library.cancelProcessing(id)

            let entry = try #require(await library.entry(id: id))
            #expect(entry.processing == .interrupted)
            #expect(entry.safeMode == nil && entry.thumbnailCount == 0)
            // The check ends soon, or the next one would not get its turn.
            try await library.reaches(.done, next, within: patience)
            try await workIsCleared(place)
            #expect(try place.names(place.paths.itemFolder(id)).count == 2) // the copy and the record
            #expect(try place.onDisk(id).processing == .interrupted)
            #expect(try place.onDisk(id).attempts == 0)
            await library.close()
        }
    }

    /// The goal in a quiet release build is 5 s; the limit here is that of the acceptance line.
    @Test func aFiftyMegabyteDeckIsCheckedInTime() async throws {
        try await withRun { place, bench in
            let filler = bytes(2_000_000)
            let video = try padded(try await TestMovie(folder: bench.source).clip(), to: 15_000_000, with: filler)
            var made = deck((1...20).map { number in
                switch number {
                case 1, 2:
                    .init("slide\(number).xml", shapes: TestPPTX.video(),
                          relationships: TestPPTX.videoRelationships("../media/video\(number).mov"))
                case 3...12:
                    .init("slide\(number).xml",
                          relationships: [.init("rIdPicture", "image", "../media/image\(number).png")])
                default: .init("slide\(number).xml")
                }
            })
            for number in 1...2 { made.parts["ppt/media/video\(number).mov"] = video }
            for number in 3...12 { made.parts["ppt/media/image\(number).png"] = filler }
            let archive = TestZip(made.parts.sorted { $0.key < $1.key }.map {
                TestZip.Entry($0.key, $0.value, isDeflated: !$0.key.hasPrefix("ppt/media/"))
            }).data
            #expect(archive.count >= 50_000_000)
            let url = try source(archive, "Big.pptx", in: bench)
            // The check has two videos to unpack and look at, not only an archive to list.
            #expect(try await PPTXInspector.outline(of: url).slides.flatMap(\.videos).compactMap(\.part).count == 2)
            let library = try await Library.open(root: place.root)

            let began = ContinuousClock.now
            let id = try await library.added(url).id
            let copied = ContinuousClock.now
            let done = try await library.reaches(.done, id, within: patience)
            let checked = ContinuousClock.now

            print("50 MB deck (\(archive.count) bytes): copied in \(copied - began), checked in \(checked - copied)")
            #expect(done.report.result == PreflightResult(status: .green, issues: []))
            #expect(done.slideCount == 20)
            #expect(checked - began < .seconds(30))
            await library.close()
            try await workIsCleared(place)
        }
    }
}
