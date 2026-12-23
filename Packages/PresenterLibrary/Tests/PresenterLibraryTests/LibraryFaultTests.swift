import Darwin
import Foundation
import PresenterCore
import Testing
@testable import PresenterLibrary

// Faults of the disk under an open or opening library, made with `chmod` and odd kinds of file in the test's own
// folder. Every mode taken away is given back before the folder is removed. Run as root, these fail.

private let patience = 60

/// Gives back what a test may have taken from the folders in `staging`.
private func giveBackStaging(_ place: LibraryPlace) {
    for name in (try? place.staged()) ?? [] { chmod(place.paths.stagingFolder.appendingPathComponent(name).path, 0o700) }
}

// MARK: Opening

@Test func aPipeInPlaceOfTheLockFileIsRefused() async throws {
    try await LibraryPlace.with { place in
        try FileManager.default.createDirectory(at: place.root, withIntermediateDirectories: true)
        #expect(mkfifo(place.paths.lockFile.path, 0o600) == 0)
        await #expect(throws: LibraryError.damaged) { try await place.open() }
        #expect(try place.names(place.root) == [LibraryPaths.lockName])
    }
}

@Test func aStagingFolderThatCannotBeMadeRefusesTheLibrary() async throws {
    try await LibraryPlace.with { place in
        await (try await place.open()).close()
        try FileManager.default.removeItem(at: place.paths.stagingFolder)
        #expect(chmod(place.root.path, 0o500) == 0)
        defer { chmod(place.root.path, 0o700) }
        await #expect(throws: LibraryError.notWritable) { try await place.open() }
        #expect(!FileManager.default.fileExists(atPath: place.paths.stagingFolder.path))

        // The lock was let go with the failure.
        #expect(chmod(place.root.path, 0o700) == 0)
        await (try await place.open()).close()
    }
}

@Test func anEntryThatCannotBeSavedAtOpenIsStillThere() async throws {
    try await LibraryPlace.with { place in
        let written = record(processing: .done, generation: 1)
        try place.writeEntry(written)
        let folder = place.paths.itemFolder(written.id)
        try FileManager.default.removeItem(at: folder.appendingPathComponent(LibraryPaths.assetsName(generation: 1)))
        #expect(chmod(folder.path, 0o500) == 0)
        defer { chmod(folder.path, 0o700) }

        let library = try await place.open()
        let entry = try #require(await library.entry(id: written.id))
        #expect(entry.processing == .waiting)
        #expect(entry.safeMode == nil)
        #expect(entry.thumbnailCount == 0)
        #expect(await library.problems == [])
        #expect(try place.onDisk(written.id) == written)
        await library.close()
    }
}

/// Half a record is a file. A folder with such a name was not made by the library, so nothing in it is deleted.
@Test func aFolderNamedAsHalfARecordIsLeft() async throws {
    try await LibraryPlace.with { place in
        let written = record(processing: .done, generation: 1)
        try place.writeEntry(written)
        let item = place.paths.itemFolder(written.id)
        let name = { "\(LibraryPaths.recordName).\(UUID().uuidString)" }
        let folder = item.appendingPathComponent(name(), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("kept".utf8).write(to: folder.appendingPathComponent("inside"))
        let file = item.appendingPathComponent(name())
        try Data("half".utf8).write(to: file)

        let library = try await place.open()
        #expect(await library.entry(id: written.id)?.processing == .done)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try String(contentsOf: folder.appendingPathComponent("inside"), encoding: .utf8) == "kept")
        await library.close()
    }
}

@Test func aLeftoverThatCannotBeEmptiedDoesNotStopTheOpen() async throws {
    try await LibraryPlace.with { place in
        let written = record(processing: .done, generation: 1)
        try place.writeEntry(written)
        let leftover = place.paths.stagingFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: leftover.appendingPathComponent("file"))
        #expect(chmod(leftover.path, 0o500) == 0)
        defer { chmod(leftover.path, 0o700) }

        let library = try await place.open()
        #expect(await library.entries.map(\.id) == [written.id])
        #expect(try place.names(leftover) == ["file"])
        await library.close()

        #expect(chmod(leftover.path, 0o700) == 0)
        await (try await place.open()).close()
        #expect(try place.staged().isEmpty)
    }
}

// MARK: Import

@Test func anImportThatCannotWriteItsRecordLeavesNoEntry() async throws {
    try await LibraryPlace.with { place in
        let library = try await place.open(copier: .stepping { step in
            // The last piece of "content": only the record is still to be written.
            guard step == .copied(7), let work = try? place.staged().first else { return }
            chmod(place.paths.stagingFolder.appendingPathComponent(work).path, 0o500)
        })
        defer { giveBackStaging(place) }
        let file = try place.file("Talk.pdf")
        await #expect(throws: ImportError.libraryNotWritable) { try await library.importFile(at: file) }
        #expect(await library.entries.isEmpty)
        #expect(try place.items().isEmpty)
        #expect(try place.staged().count == 1) // it could not be emptied

        giveBackStaging(place)
        await library.close()
        await (try await place.open()).close()
        #expect(try place.staged().isEmpty)
    }
}

@Test func anImportThatCannotBeCommittedLeavesNothing() async throws {
    try await LibraryPlace.with { place in
        let library = try await place.open(step: { step in
            if step == .willCommit { chmod(place.paths.itemsFolder.path, 0o500) }
        })
        defer { chmod(place.paths.itemsFolder.path, 0o700) }
        let file = try place.file("Talk.pdf")
        await #expect(throws: ImportError.libraryNotWritable) { try await library.importFile(at: file) }
        #expect(await library.entries.isEmpty)
        #expect(try place.items().isEmpty)
        #expect(try place.staged().isEmpty)
        await library.close()
    }
}

// MARK: Entries

@Test func anEntryThatCannotBeTakenOutStays() async throws {
    try await LibraryPlace.with { place in
        let library = try await place.open()
        let id = try await library.added(try place.file("Talk.pdf")).id
        let before = try await library.reaches(.done, id, within: patience)
        let files = try contents(of: place.paths.itemsFolder)

        #expect(chmod(place.paths.itemsFolder.path, 0o500) == 0)
        defer { chmod(place.paths.itemsFolder.path, 0o700) }
        await #expect(throws: LibraryError.notWritable) { try await library.remove(id) }
        #expect(await library.entries == [before])
        #expect(try contents(of: place.paths.itemsFolder) == files)

        #expect(chmod(place.paths.itemsFolder.path, 0o700) == 0)
        try await library.remove(id)
        #expect(await library.entries.isEmpty)
        #expect(try place.items().isEmpty)
        await library.close()
    }
}

// MARK: Checks

@Test func anImageFolderThatCannotBeLookedThroughIsNotChecked() async throws {
    try await LibraryPlace.with { place in
        place.fake.set { job in
            var outcome = FakeProcessing.pictures(job)
            outcome.safe = .content
            return outcome
        }
        try place.file("Pictures/a.jpg")
        let library = try await place.open()
        let id = try await library.added(place.stick.appendingPathComponent("Pictures")).id
        let done = try await library.reaches(.done, id, within: patience)
        let inner = place.root.appendingPathComponent(done.libraryPath).appendingPathComponent("inner")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: false)

        // A folder that can be read is not in the way.
        try await library.recheck(id)
        #expect(try await library.reaches(.done, id, within: patience).report.issues == [])
        #expect(place.fake.jobs.count == 2)

        #expect(chmod(inner.path, 0) == 0)
        defer { chmod(inner.path, 0o700) }
        try await library.recheck(id)
        let after = try await library.reaches(.done, id, within: patience)
        #expect(after.report.issues == [.fileDamaged])
        #expect(!after.report.isComplete)
        #expect(after.safeMode == nil)
        #expect(place.fake.jobs.count == 2) // the checks were not given the folder
        await library.close()
    }
}

/// A link among the assets cannot be put on the disk with them, so none of them is kept.
@Test func assetsThatCannotBeSyncedAreNotKept() async throws {
    try await LibraryPlace.with { place in
        let elsewhere = place.outside.appendingPathComponent("sentinel.txt")
        place.fake.set { job in
            let outcome = FakeProcessing.pictures(job)
            try FileManager.default.createSymbolicLink(at: job.work.appendingPathComponent("link"),
                                                       withDestinationURL: elsewhere)
            return outcome
        }
        let library = try await place.open()
        let id = try await library.added(try place.file("Talk.pdf")).id
        let done = try await library.reaches(.done, id, within: patience)
        #expect(done.report.issues == [PageCheck.assetsMissing])
        #expect(done.safeMode == nil)
        #expect(done.thumbnailCount == 0)
        #expect(try !place.names(place.paths.itemFolder(id)).contains { $0.hasPrefix("assets-") })
        await library.close()
        #expect(try place.staged().isEmpty)
    }
}
