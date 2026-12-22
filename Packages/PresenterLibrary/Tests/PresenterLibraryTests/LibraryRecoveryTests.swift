import Foundation
import os
import PresenterCore
import Testing
@testable import PresenterLibrary

// MARK: The disk as a crash leaves it, copied at the moment itself

/// Imports one file and keeps a copy of the library at each step.
private func crashes(_ place: LibraryPlace) async throws -> (id: LibraryID, disks: [LibrarySystem.Step: URL], inodes: [UInt64]) {
    let disks = OSAllocatedUnfairLock(initialState: [LibrarySystem.Step: URL]())
    let inodes = OSAllocatedUnfairLock(initialState: [UInt64]())
    let library = try await place.open(step: { step in
        let copy = place.crashCopy()
        disks.withLock { $0[step] = copy }
        guard step == .willCommit || step == .committed else { return }
        let folder = step == .willCommit ? place.paths.stagingFolder : place.paths.itemsFolder
        guard let name = try? place.names(folder).first else { return }
        let attributes = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
        if let inode = attributes?[.systemFileNumber] as? UInt64 { inodes.withLock { $0.append(inode) } }
    })
    let id = try await library.added(try place.file("Talk.pdf")).id
    try await library.reaches(.done, id)
    try await library.remove(id)
    await library.close()
    return (id, disks.withLock { $0 }, inodes.withLock { $0 })
}

@Test func everyStepOfAnImportCanBeTheLast() async throws {
    try await LibraryPlace.with { place in
        let (id, disks, inodes) = try await crashes(place)
        let jobs = place.fake.jobs.count
        // Moved, not copied: the same folder before and after.
        #expect(inodes.count == 2)
        #expect(Set(inodes).count == 1)

        // Before the commit: nothing.
        var disk = try #require(disks[.willCommit])
        #expect(try place.staged(in: disk).count == 1)
        #expect(try place.items(in: disk).isEmpty)
        var library = try await place.open(root: disk)
        #expect(await library.entries.isEmpty)
        #expect(await library.problems.isEmpty)
        #expect(try place.staged(in: disk).isEmpty)
        await library.close()

        // After it: the whole entry, which has not been checked. `open` does not start the check.
        disk = try #require(disks[.committed])
        library = try await place.open(root: disk)
        #expect(await library.problems.isEmpty)
        #expect(await library.entries.map(\.id) == [id])
        #expect(await library.entries.map(\.processing) == [.waiting])
        #expect(try Data(contentsOf: disk.appendingPathComponent(try #require(await library.entries.first).libraryPath)) == Data("content".utf8))
        #expect(place.fake.jobs.count == jobs)
        await library.resumeUnfinished()
        try await library.reaches(.done, id)
        await library.close()

        // In the check, and after its assets were moved but before the record names them.
        for step in [LibrarySystem.Step.attemptSaved, .assetsMoved] {
            disk = try #require(disks[step])
            #expect(try place.onDisk(id, in: disk).attempts == 1)
            library = try await place.open(root: disk)
            #expect(await library.entries.map(\.processing) == [.waiting])
            #expect(await library.entries.first?.safeMode == nil)
            #expect(try place.staged(in: disk).isEmpty)
            #expect(try place.names(LibraryPaths(root: disk).itemFolder(id)).count == 2, "assets that nobody names are deleted")
            await library.resumeUnfinished()
            let done = try await library.reaches(.done, id)
            #expect(done.safeMode?.directory == "items/\(id.log)/assets-1/safe")
            #expect(try place.onDisk(id, in: disk).attempts == 0)
            await library.close()
        }

        // After a removal has begun: gone.
        disk = try #require(disks[.evicted])
        #expect(try place.staged(in: disk).count == 1)
        library = try await place.open(root: disk)
        #expect(await library.entries.isEmpty)
        #expect(await library.problems.isEmpty)
        #expect(try place.staged(in: disk).isEmpty)
        await library.close()
    }
}

// MARK: The crash-loop rule

@Test func aFileThatCrashedTwiceIsNotCheckedAgainByItself() async throws {
    try await LibraryPlace.with { place in
        // The first crash.
        let first = OSAllocatedUnfairLock<URL?>(initialState: nil)
        var library = try await place.open(step: { if $0 == .attemptSaved { let copy = place.crashCopy(); first.withLock { $0 = copy } } })
        let id = try await library.added(try place.file("Talk.pdf")).id
        try await library.reaches(.done, id)
        await library.close()

        // One more try, and the second crash.
        let second = OSAllocatedUnfairLock<URL?>(initialState: nil)
        let disk = try #require(first.withLock { $0 })
        library = try await place.open(root: disk, step: { step in
            guard step == .attemptSaved else { return }
            let copy = place.folder.appendingPathComponent("second", isDirectory: true)
            try? FileManager.default.copyItem(at: disk, to: copy)
            second.withLock { $0 = copy }
        })
        await library.resumeUnfinished()
        try await library.reaches(.done, id)
        await library.close()

        // Not again, in this run and the next.
        let jobs = place.fake.jobs.count
        let end = try #require(second.withLock { $0 })
        #expect(try place.onDisk(id, in: end).attempts == 2)
        for _ in 0..<2 {
            library = try await place.open(root: end)
            await library.resumeUnfinished()
            let entry = try #require(await library.entries.first)
            #expect(entry.processing == .done)
            #expect(entry.report.issues.map(\.id) == ["check.crashed"])
            #expect(entry.report.result.status == .red)
            await library.close()
        }
        #expect(place.fake.jobs.count == jobs)

        // Choosing the notes is no request to check it.
        library = try await place.open(root: end)
        try await library.setPDFNotes(.right, for: id)
        #expect(await library.entry(id: id)?.processing == .done)
        #expect(await library.entry(id: id)?.report.issues.map(\.id) == ["check.crashed"])
        // If the operator asks for it and it crashes, that was the last time again.
        let gate = AsyncGate()
        place.fake.set { job in
            await gate.waitIgnoringCancellation()
            return FakeProcessing.pictures(job)
        }
        try await library.recheck(id)
        try await gate.waitUntilEntered()
        let third = place.folder.appendingPathComponent("third", isDirectory: true)
        try FileManager.default.copyItem(at: end, to: third)
        gate.open()
        #expect(try await library.reaches(.done, id).report.result.status == .green)
        #expect(try place.onDisk(id, in: end).attempts == 0)
        await library.close()
        library = try await place.open(root: third)
        #expect(await library.entries.first?.report.issues.map(\.id) == ["check.crashed"])
        await library.close()
    }
}

// MARK: Crash states built by hand

@Test func openCleansUpAfterTheLastRun() async throws {
    try await LibraryPlace.with { place in
        let ids = (0..<4).map { _ in LibraryID() }
        // Checked, with an older generation and a half-written record.
        try place.writeEntry(record(id: ids[0], processing: .done, generation: 3, at: 10))
        let folder = place.paths.itemFolder(ids[0])
        try place.writeAssets(2, in: folder)
        try place.writeAssets(4, in: folder)
        try Data("{\"ver".utf8).write(to: folder.appendingPathComponent("item.json.\(UUID().uuidString)"))
        for name in ["assets-x", "assets-03", "notes.txt", "item.json.old"] {
            try Data().write(to: folder.appendingPathComponent(name)) // not ours
        }
        // Its assets are not on the disk.
        try place.writeEntry(record(id: ids[1], processing: .done, generation: 1, at: 30))
        try FileManager.default.removeItem(at: place.paths.itemFolder(ids[1]).appendingPathComponent("assets-1/safe"))
        try place.writeEntry(record(id: ids[2], processing: .interrupted, at: 20))
        try place.writeEntry(record(id: ids[3], processing: .waiting, attempts: 1, at: 40))
        // An import that did not end, a removal that did not end, and something of another program.
        let staging = place.paths.stagingFolder
        for path in ["\(UUID().uuidString)/deck.pdf", "\(UUID().uuidString)/assets-1/safe/0001.jpg", "other/file"] {
            let file = staging.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }

        let library = try await place.open()
        #expect(await library.problems.isEmpty)
        #expect(await library.entries.map(\.id) == [ids[3], ids[1], ids[2], ids[0]]) // newest first
        #expect(await library.entries.map(\.processing) == [.waiting, .waiting, .interrupted, .done])
        #expect(try place.names(folder).filter { !$0.hasPrefix("deck-") }
            == ["assets-03", "assets-3", "assets-x", "item.json", "item.json.old", "notes.txt"])
        #expect(await library.entry(id: ids[1])?.safeMode == nil)
        #expect(try place.staged() == ["other"])
        #expect(place.fake.jobs.isEmpty)

        await library.resumeUnfinished()
        try await library.reaches(.done, ids[3])
        #expect(try await library.reaches(.done, ids[1]).safeMode?.directory == "items/\(ids[1].log)/assets-2/safe")
        #expect(await library.entry(id: ids[2])?.processing == .interrupted)
        #expect(place.fake.jobs.count == 2)
        await library.close()
    }
}

@Test func whatCannotBeReadIsReportedAndLeftAlone() async throws {
    try await LibraryPlace.with { place in
        try await place.open().close()
        let good = LibraryID()
        try place.writeEntry(record(id: good, processing: .done, generation: 1))
        var expected: [String] = []
        func bad(_ change: (LibraryID, URL) throws -> Void) throws {
            let id = LibraryID()
            try place.writeEntry(record(id: id, processing: .waiting, generation: 1))
            let folder = place.paths.itemFolder(id)
            try Data("half".utf8).write(to: folder.appendingPathComponent("item.json.\(UUID().uuidString)"))
            try change(id, folder)
            expected.append(id.log)
        }
        func with(_ change: @escaping (inout LibraryRecord) -> Void) -> (LibraryID, URL) throws -> Void {
            { id, folder in
                var record = record(id: id, processing: .waiting, generation: 1)
                change(&record)
                try record.write(in: folder)
            }
        }
        try bad { _, folder in try FileManager.default.removeItem(at: folder.appendingPathComponent("item.json")) }
        try bad { _, folder in try Data("{".utf8).write(to: folder.appendingPathComponent("item.json")) }
        try bad(with { $0.version = 2 })
        try bad(with { $0.id = good }) // another folder's
        try bad(with { $0.content = "../\(good.log)/item.json" })
        try bad(with { $0.content = "../../../outside/sentinel.txt" })
        try bad(with { $0.content = "/etc/hosts" })
        try bad(with { $0.content = "item.json" })
        try bad(with { $0.content = "assets-1" })
        try bad(with { $0.attempts = -1 })
        try bad { id, folder in
            try FileManager.default.removeItem(at: folder.appendingPathComponent(LibraryPaths.deckName(id, fileExtension: "pdf")))
        }
        try bad { _, folder in
            try FileManager.default.removeItem(at: folder.appendingPathComponent("item.json"))
            #expect(mkfifo(folder.appendingPathComponent("item.json").path, 0o600) == 0) // would block a plain read
        }
        // Names that are no entry of ours.
        let items = place.paths.itemsFolder
        try Data().write(to: items.appendingPathComponent("notes.txt"))
        try Data().write(to: items.appendingPathComponent(".DS_Store"))
        try FileManager.default.createDirectory(at: items.appendingPathComponent("Old decks"), withIntermediateDirectories: false)
        expected += ["notes.txt", "Old decks"]

        let before = try contents(of: items)
        let library = try await place.open()
        #expect(await library.problems == expected.sorted())
        #expect(await library.entries.map(\.id) == [good])
        await library.resumeUnfinished()
        for name in expected {
            guard let id = UUID(uuidString: name) else { continue }
            await #expect(throws: LibraryError.unknownEntry) { try await library.remove(LibraryID(id)) }
        }
        await library.close()
        #expect(place.fake.jobs.isEmpty)
        #expect(try contents(of: items) == before)
    }
}

// MARK: Links planted in the library. `LibraryPlace.with` checks that what they lead to survives.

@Test func aLibraryWithALinkForAFolderIsNotOpened() async throws {
    for name in [LibraryPaths.itemsName, LibraryPaths.stagingName, LibraryPaths.manifestName, LibraryPaths.lockName] {
        try await LibraryPlace.with { place in
            try await place.open().close()
            // The target looks like staging: it has something that would be deleted.
            let half = place.outside.appendingPathComponent(name == LibraryPaths.stagingName ? "" : "sentinel.txt")
            let link = place.root.appendingPathComponent(name)
            try FileManager.default.removeItem(at: link)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: half)
            await #expect(throws: LibraryError.damaged, "\(name)") { try await place.open() }
        }
    }
}

@Test func plantedLinksAreNeverFollowed() async throws {
    try await LibraryPlace.with { place in
        try await place.open().close()
        let files = FileManager.default
        let staged = UUID().uuidString
        // Folders with ids for names, so that a clean-up that follows the link finds something to delete.
        let trap = place.outside.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: trap, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: trap.appendingPathComponent("keep.txt"))
        let before = try contents(of: place.outside)

        try files.createSymbolicLink(at: place.paths.stagingFolder.appendingPathComponent(staged), withDestinationURL: place.outside)
        let inner = place.paths.stagingFolder.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: inner, withIntermediateDirectories: false)
        try files.createSymbolicLink(at: inner.appendingPathComponent("link"), withDestinationURL: place.outside)

        // The whole entry is a link, to a folder with a good record of that very id.
        let items = place.paths.itemsFolder
        try files.createSymbolicLink(at: items.appendingPathComponent(fixtureID.log), withDestinationURL: place.outside)
        // Its record is a link; its content is a link.
        let linkedRecord = LibraryID(), linkedContent = LibraryID()
        for id in [linkedRecord, linkedContent] { try place.writeEntry(record(id: id, processing: .waiting)) }
        let recordFile = place.paths.itemFolder(linkedRecord).appendingPathComponent("item.json")
        let elsewhere = place.outside.appendingPathComponent("record.json")
        try files.moveItem(at: recordFile, to: elsewhere)
        try files.createSymbolicLink(at: recordFile, withDestinationURL: elsewhere)
        let content = place.paths.itemFolder(linkedContent).appendingPathComponent(LibraryPaths.deckName(linkedContent, fileExtension: "pdf"))
        try files.removeItem(at: content)
        try files.createSymbolicLink(at: content, withDestinationURL: place.outside.appendingPathComponent("sentinel.txt"))

        // An older generation is a link, one has a link in it, and half a record is a link.
        let good = LibraryID()
        try place.writeEntry(record(id: good, processing: .done, generation: 5))
        let folder = place.paths.itemFolder(good)
        try files.createSymbolicLink(at: folder.appendingPathComponent("assets-1"), withDestinationURL: place.outside)
        try place.writeAssets(2, in: folder)
        try files.createSymbolicLink(at: folder.appendingPathComponent("assets-2/safe/link"), withDestinationURL: place.outside)
        try files.createSymbolicLink(at: folder.appendingPathComponent("item.json.\(UUID().uuidString)"), withDestinationURL: elsewhere)
        // The present generation of another one is a link.
        let linkedAssets = LibraryID()
        try place.writeEntry(record(id: linkedAssets, processing: .done, generation: 1))
        let assets = place.paths.itemFolder(linkedAssets).appendingPathComponent("assets-1")
        try files.removeItem(at: assets)
        try files.createSymbolicLink(at: assets, withDestinationURL: place.outside.appendingPathComponent("assets-9"))

        let library = try await place.open()
        #expect(await library.problems == [fixtureID.log, linkedRecord.log, linkedContent.log].sorted())
        #expect(try place.staged().isEmpty)
        #expect(try place.names(folder).filter { !$0.hasPrefix("deck-") } == ["assets-5", "item.json"])
        #expect(await library.entry(id: linkedAssets)?.safeMode == nil)
        #expect(await library.entry(id: linkedAssets)?.processing == .waiting)
        await library.resumeUnfinished()
        try await library.reaches(.done, linkedAssets)
        try await library.remove(good)
        try await library.remove(linkedAssets)
        await library.close()

        var after = try contents(of: place.outside)
        #expect(after.removeValue(forKey: "record.json") != nil)
        #expect(after == before)
        try files.removeItem(at: elsewhere)
        try files.removeItem(at: trap)
    }
}

@Test(arguments: [SafePlacement.folder, .content])
func aLinkInsideTheContentIsNotHandedToTheCheck(safe: SafePlacement) async throws {
    try await LibraryPlace.with { place in
        place.fake.set { job in
            var outcome = FakeProcessing.pictures(job)
            outcome.safe = safe
            return outcome
        }
        try place.file("Pictures/a.jpg")
        let library = try await place.open()
        let entry = try await library.added(place.stick.appendingPathComponent("Pictures"))
        try await library.reaches(.done, entry.id)
        #expect(place.fake.jobs.count == 1)
        let link = place.root.appendingPathComponent(entry.libraryPath).appendingPathComponent("0002.jpg")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: place.outside.appendingPathComponent("sentinel.txt"))
        try await library.recheck(entry.id)
        let checked = try await library.reaches(.done, entry.id)
        // Pictures made before are still good; the changed content is no safe-mode copy of itself.
        #expect(checked.report.issues.map(\.id) == (safe == .folder ? ["file.damaged", "assets.kept"] : ["file.damaged"]))
        #expect((checked.safeMode != nil) == (safe == .folder))
        #expect(checked.report.result.status == .red)
        #expect(place.fake.jobs.count == 1)
        try await library.remove(entry.id)
        await library.close()
    }
}

@Test func anEntryReplacedByALinkWhileOpenIsNotWrittenThrough() async throws {
    try await LibraryPlace.with { place in
        let library = try await place.open()
        let id = try await library.added(try place.file("Talk.pdf")).id
        try await library.reaches(.done, id)
        let folder = place.paths.itemFolder(id)
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: place.outside)
        await #expect(throws: LibraryError.notWritable) { try await library.rename(id, to: "New") }
        await #expect(throws: LibraryError.notWritable) { try await library.setPDFNotes(.right, for: id) }
        await #expect(throws: LibraryError.notWritable) { try await library.recheck(id) }
        try await library.remove(id) // the link itself
        #expect(try place.items().isEmpty)
        #expect(try place.staged().isEmpty)
        await library.close()
    }
}
