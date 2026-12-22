import Foundation
import os
import PresenterCore
import PresenterPlayers
import Testing
@testable import PresenterLibrary

/// What only catches a hang: a loaded Mac may take long.
private let patience = 60

// MARK: Import

@Test func anImportBecomesACheckedEntry() async throws {
    try await LibraryPlace.with { place in
        let library = try await place.open()
        let log = await ChangeLog.of(library)
        let added = try await library.added(try place.file("My talk.pdf"))
        #expect(added.title == "My talk")
        #expect(added.kind == .pdf)
        #expect(added.processing == .waiting)
        #expect(added.safeMode == nil)
        #expect(added.report.result.status == .unchecked)

        let done = try await library.reaches(.done, added.id)
        #expect(done.report.result.status == .green)
        #expect(done.slideCount == 1)
        #expect(done.safeMode == SafeModeAssets(directory: "items/\(added.id.log)/assets-1/safe", slideCount: 1))
        #expect(try place.onDisk(added.id).entry == done)
        #expect(try place.onDisk(added.id).attempts == 0)
        #expect(await library.entries == [done])
        try await eventually { log.entries.last == done }
        #expect(log.entries.map(\.processing) == [.waiting, .running(0), .done])

        await library.close()
        #expect(try place.staged().isEmpty)
        #expect(try place.names(place.paths.itemFolder(added.id)) == ["assets-1", "deck-\(added.id.log.prefix(8)).pdf", "item.json"])
        // Private to this user.
        for (path, mode) in [("", 0o700), ("items", 0o700), ("staging", 0o700), ("items/\(added.id.log)", 0o700),
                             ("library.json", 0o600), ("library.lock", 0o600), ("items/\(added.id.log)/item.json", 0o600),
                             (added.libraryPath, 0o600)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: place.root.appendingPathComponent(path).path)
            #expect(attributes[.posixPermissions] as? Int == mode, "\(path)")
        }
    }
}

@Test func itemsPassTheCheckOfThePlayerFactory() async throws {
    try await LibraryPlace.with { place in
        try place.file("Pictures/b.png")
        try place.file("Pictures/a.jpg")
        let library = try await place.open()
        place.fake.set { job in
            guard job.kind == .images else { return FakeProcessing.pictures(job) }
            return ProcessingOutcome(report: PreflightReport(issues: [], isComplete: true), slideCount: 2, safe: .content,
                                     safeSlideCount: 2, thumbnailCount: 0)
        }
        let pdf = try await library.added(try place.file("Talk.pdf"))
        let images = try await library.added(place.stick.appendingPathComponent("Pictures"))
        for id in [pdf.id, images.id] {
            let item = try await library.reaches(.done, id).makeItem()
            try await MainActor.run {
                let factory = OwnPlayerFactory(libraryRoot: library.root, outputPixelSize: CGSize(width: 100, height: 100))
                _ = try factory.makePlayer(for: item, mode: .primary)
                _ = try factory.makePlayer(for: item, mode: .safeMode)
            }
        }
        let entry = try #require(await library.entry(id: images.id))
        #expect(entry.title == "Pictures")
        #expect(entry.safeMode?.directory == entry.libraryPath)
        #expect(try place.names(library.root.appendingPathComponent(entry.libraryPath)) == ["0001.jpg", "0002.png"])
        await library.close()
        // Images need no asset folder.
        #expect(try place.names(place.paths.itemFolder(images.id)).count == 2)
    }
}

@Test func theSameFileTwiceGivesTheFirstEntry() async throws {
    try await LibraryPlace.with { place in
        let library = try await place.open()
        let first = try await library.added(try place.file("One.pdf", "same"))
        try await library.reaches(.done, first.id)
        let second = try await library.importFile(at: try place.file("Two.pdf", "same"))
        #expect(second == .duplicate(try #require(await library.entry(id: first.id))))
        #expect(await library.entries.map(\.title) == ["One"])
        #expect(try place.items() == [first.id.log])
        #expect(try place.staged().isEmpty)
        await library.close()

        // Also in the next run.
        let again = try await place.open()
        guard case .duplicate = try await again.importFile(at: place.stick.appendingPathComponent("Two.pdf"))
        else { Issue.record("imported twice"); return }
        await again.close()
    }
}

@Test func theSameBytesUnderAnotherKindAreANewEntry() async throws {
    try await LibraryPlace.with { place in
        let library = try await place.open()
        let deck = try await library.added(try place.file("x.pptx", "same"))
        let pages = try await library.added(try place.file("x.pdf", "same"))
        #expect(deck.source.checksum == pages.source.checksum)
        #expect(await library.entries.map(\.kind) == [.pdf, .powerpoint])
        // Each kind finds its own, whatever the name; .ppt and .pptx are one kind.
        for (name, id) in [("y.ppt", deck.id), ("y.pdf", pages.id)] {
            let outcome = try await library.importFile(at: try place.file(name, "same"))
            guard case .duplicate(let found) = outcome else { Issue.record("\(name) imported twice"); continue }
            #expect(found.id == id)
        }
        #expect(try place.items().count == 2)
        await library.close()
        #expect(try place.staged().isEmpty)
    }
}

@Test func importsOfOneFileAtOnceGiveOneEntry() async throws {
    try await LibraryPlace.with { place in
        let file = try place.file("Talk.pdf", String(repeating: "x", count: 10_000))
        var limits = LibraryLimits()
        limits.copyPieceBytes = 1_000
        let library = try await place.open(limits: limits)
        let outcomes = try await withThrowingTaskGroup(of: ImportOutcome.self) { group in
            for _ in 0..<8 { group.addTask { try await library.importFile(at: file) } }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(outcomes.count { if case .added = $0 { true } else { false } } == 1)
        #expect(outcomes.count == 8)
        #expect(await library.entries.count == 1)
        #expect(try place.items().count == 1)
        await library.close()
        #expect(try place.staged().isEmpty)
    }
}

@Test func copiesRunOneAtATimeAndACancelledOneLeavesTheLine() async throws {
    try await LibraryPlace.with { place in
        let gate = Gate()
        let names = OSAllocatedUnfairLock(initialState: 0)
        let library = try await place.open(copier: .stepping {
            guard case .willCreate = $0 else { return }
            if names.withLock({ $0 += 1; return $0 }) == 1 { gate.wait() }
        })
        let files = try (1...3).map { try place.file("\($0).pdf", "content \($0)") }
        let first = Task { try await library.importFile(at: files[0]) }
        try await gate.waitUntilEntered()
        let second = Task { try await library.importFile(at: files[1]) }
        let third = Task { try await library.importFile(at: files[2]) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(names.withLock { $0 } == 1) // the others wait
        second.cancel()
        await #expect(throws: ImportError.cancelled) { try await second.value }
        gate.open()
        _ = try await first.value
        _ = try await third.value
        #expect(Set(await library.entries.map(\.title)) == ["1", "3"])
        await library.close()
        #expect(try place.staged().isEmpty)
    }
}

// MARK: An import that fails leaves nothing

@Test func aFailedImportLeavesNothing() async throws {
    enum Failure: CaseIterable { case missing, cutShort, readError, diskFull, stalled, unsupported }
    for failure in Failure.allCases {
        try await LibraryPlace.with { place in
            var limits = LibraryLimits()
            limits.copyPieceBytes = 100
            var copier = FileCopier.System()
            let file = try place.file(failure == .unsupported ? "Talk.txt" : "Talk.pdf", String(repeating: "x", count: 1_000))
            let gate = Gate()
            let expected: ImportError
            switch failure {
            case .missing:
                try FileManager.default.removeItem(at: file)
                expected = .sourceMissing
            case .cutShort:
                copier.step = { if $0 == .copied(300) { truncate(file.path, 200) } }
                expected = .changedWhileCopying
            case .readError:
                copier.read = { _, _ in errno = EIO; return -1 }
                expected = .sourceUnreadable
            case .diskFull:
                copier.write = { _, _ in errno = ENOSPC; return -1 }
                expected = .notEnoughSpace(needed: 1_000 + limits.freeBytes)
            case .stalled:
                limits.copyStallSeconds = 0.2
                copier.step = { if $0 == .copied(300) { gate.wait() } }
                expected = .sourceStalled
            case .unsupported:
                expected = .unsupportedType(advice: nil)
            }
            let library = try await place.open(limits: limits, copier: copier)
            let log = await ChangeLog.of(library)
            await #expect(throws: expected) { try await library.importFile(at: file) }
            #expect(await library.entries.isEmpty)
            #expect(try place.items().isEmpty)
            #expect(try place.staged().isEmpty, "\(failure)")
            gate.open()
            await library.close()
            try await eventually { log.hasEnded }
            #expect(log.changes.isEmpty)
            #expect(try place.staged().isEmpty, "\(failure), after the late thread")
        }
    }
}

@Test func aCancelLeavesNothingUntilTheCommit() async throws {
    enum Moment: CaseIterable { case whileCopying, asTheCopyEnds, beforeTheCommit, afterTheCommit }
    for moment in Moment.allCases {
        try await LibraryPlace.with { place in
            let task = OSAllocatedUnfairLock<Task<ImportOutcome, any Error>?>(initialState: nil)
            let started = Gate()
            let cancel: @Sendable () -> Void = { task.withLock { $0?.cancel() } }
            var limits = LibraryLimits()
            limits.copyPieceBytes = 100
            let library = try await place.open(limits: limits, copier: .stepping {
                switch $0 {
                case .willCreate: started.wait() // until `task` is set
                case .copied(300) where moment == .whileCopying: cancel()
                case .copied(1_000) where moment == .asTheCopyEnds: cancel()
                default: break
                }
            }, step: {
                if $0 == .willCommit, moment == .beforeTheCommit { cancel() }
                if $0 == .committed, moment == .afterTheCommit { cancel() }
            })
            let file = try place.file("Talk.pdf", String(repeating: "x", count: 1_000))
            task.withLock { $0 = Task { try await library.importFile(at: file) } }
            started.open()
            let result = await task.withLock { $0 }?.result
            if moment == .afterTheCommit {
                guard case .success(.added(let entry)) = result else { Issue.record("not added"); return }
                try await library.reaches(.done, entry.id)
            } else {
                #expect(throws: ImportError.cancelled, "\(moment)") { try result?.get() }
                #expect(await library.entries.isEmpty)
                #expect(try place.items().isEmpty)
                #expect(try place.staged().isEmpty)
            }
            await library.close()
        }
    }
}

@Test func importProgressIsNotSentForEveryPiece() async throws {
    try await LibraryPlace.with { place in
        var limits = LibraryLimits()
        limits.copyPieceBytes = 10
        limits.progressInterval = 60
        let library = try await place.open(limits: limits)
        let seen = OSAllocatedUnfairLock(initialState: [Double]())
        _ = try await library.importFile(at: try place.file("Talk.pdf", String(repeating: "x", count: 1_000))) { value in
            seen.withLock { $0.append(value) }
        }
        #expect(seen.withLock { $0 } == [0.01, 1])
        await library.close()
    }
}

// MARK: One library at a time

@Test func aSecondOpenIsRefusedUntilTheFirstIsClosed() async throws {
    try await LibraryPlace.with { place in
        let first = try await place.open()
        let entry = try await first.added(try place.file("Talk.pdf"))
        await #expect(throws: LibraryError.inUse) { try await place.open() }
        // The refused one has not cleaned up under the first.
        try await first.reaches(.done, entry.id)
        await first.close()
        await first.close()
        let second = try await place.open()
        #expect(await second.entries.map(\.id) == [entry.id])

        await #expect(throws: ImportError.libraryNotWritable) { try await first.importFile(at: try place.file("Late.pdf")) }
        await #expect(throws: LibraryError.notWritable) { try await first.rename(entry.id, to: "Late") }
        await #expect(throws: LibraryError.notWritable) { try await first.remove(entry.id) }
        await #expect(throws: LibraryError.notWritable) { try await first.recheck(entry.id) }
        await first.resumeUnfinished()
        await first.cancelProcessing(entry.id)
        #expect(await first.entries.map(\.id) == [entry.id])
        await second.close()
    }
}

/// Runs what it is given before it returns: a task that waits for a stream goes on inside the call that ends the stream.
@available(macOS 15, *)
private final class PromptExecutor: TaskExecutor {
    private let queue = DispatchQueue(label: "app.presenter.library.tests.prompt")

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.sync { job.runSynchronously(on: asUnownedTaskExecutor()) }
    }
}

/// The library may be opened again as soon as anyone can know that it is gone.
@available(macOS 15, *)
@Test func aLibraryNobodyHoldsLetsGoOfTheLock() async throws {
    try await LibraryPlace.with { place in
        var library: Library? = try await place.open()
        let changes = try await #require(library).changes()
        let root = place.root
        // Waits for the stream by the time the task is made.
        let isFree = Task(executorPreference: PromptExecutor()) {
            for await _ in changes {}
            return (try? LibraryStore(root: root)) != nil
        }
        library = nil
        #expect(await isFree.value)
        let next = try await place.open()
        await next.close()
    }
}

/// A program that is being started has a copy of every descriptor for a moment.
@Test(arguments: [true, false]) func aCopyOfTheDescriptorDoesNotKeepTheLock(isClosed: Bool) async throws {
    try await LibraryPlace.with { place in
        var library: Library? = try await place.open()
        let file = try #require(realpath(place.paths.root.appendingPathComponent("library.lock").path(percentEncoded: false), nil))
        defer { free(file) }
        let held = try #require((0..<getdtablesize()).first { number in
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            return fcntl(number, F_GETPATH, &path) == 0 && strcmp(path, file) == 0
        })
        let copy = fcntl(held, F_DUPFD_CLOEXEC, 0)
        try #require(copy >= 0)
        defer { close(copy) }
        if isClosed { await library?.close() }
        library = nil
        let next = try await place.open()
        await next.close()
    }
}

@Test func theRootMayBeReachedThroughALink() async throws {
    try await LibraryPlace.with { place in
        let link = place.folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: place.root)
        try FileManager.default.createDirectory(at: place.root, withIntermediateDirectories: true)
        let library = try await place.open(root: link)
        let entry = try await library.added(try place.file("Talk.pdf"))
        try await library.reaches(.done, entry.id)
        #expect(try place.items() == [entry.id.log])
        await #expect(throws: LibraryError.inUse) { try await place.open() } // one library, two paths
        await #expect(throws: ImportError.insideLibrary) {
            try await library.importFile(at: link.appendingPathComponent(entry.libraryPath))
        }
        try await library.remove(entry.id)
        #expect(try place.items().isEmpty)
        await library.close()
    }
}

@Test func aLibraryOfAnotherVersionIsNotOpened() async throws {
    let cases: [(String, LibraryError)] = [(#"{"version":2}"#, .newerVersion(2)), (#"{"version":0}"#, .damaged), ("", .damaged),
                                           ("no JSON", .damaged)]
    for (text, error) in cases {
        try await LibraryPlace.with { place in
            try await place.open().close()
            #expect(try String(contentsOf: place.paths.manifestFile, encoding: .utf8) == "{\"version\":1}\n")
            try place.writeEntry(record(processing: .done, generation: 1))
            let leftover = place.paths.stagingFolder.appendingPathComponent(UUID().uuidString)
            try Data().write(to: leftover)
            try Data(text.utf8).write(to: place.paths.manifestFile)
            let before = try contents(of: place.root)
            await #expect(throws: error) { try await place.open() }
            #expect(try contents(of: place.root) == before)
        }
    }
}

@Test func aFolderThatCannotBeWrittenIsRefused() async throws {
    try await LibraryPlace.with { place in
        try FileManager.default.createDirectory(at: place.root, withIntermediateDirectories: true)
        chmod(place.root.path, 0o500)
        await #expect(throws: LibraryError.notWritable) { try await place.open() }
        try FileManager.default.removeItem(at: place.root)
        try Data().write(to: place.root)
        await #expect(throws: LibraryError.damaged) { try await place.open() }
    }
}

@Test func theDefaultRootIsInApplicationSupport() throws {
    #expect(try Library.defaultRoot().path.hasSuffix("/Library/Application Support/Presenter/Library"))
}

// MARK: Close

@Test func closeStopsAnImport() async throws {
    try await LibraryPlace.with { place in
        let gate = Gate()
        let library = try await place.open(copier: .stepping { if case .willCreate = $0 { gate.wait() } })
        let file = try place.file("Talk.pdf")
        let task = Task { try await library.importFile(at: file) }
        try await gate.waitUntilEntered()
        await library.close()
        await #expect(throws: ImportError.cancelled) { try await task.value }
        gate.open()
        #expect(try place.staged().isEmpty)
        #expect(try place.items().isEmpty)
    }
}

@Test func aCheckStoppedByCloseIsNotCountedAsACrash() async throws {
    try await LibraryPlace.with { place in
        let gate = AsyncGate()
        place.fake.set { job in
            try await gate.wait()
            return FakeProcessing.pictures(job)
        }
        var limits = LibraryLimits()
        limits.closeSeconds = 60 // the check does end; on a loaded Mac that can take more than the 2 s of the app
        let library = try await place.open(limits: limits)
        let entry = try await library.added(try place.file("Talk.pdf"))
        try await gate.waitUntilEntered()
        #expect(try place.onDisk(entry.id).attempts == 1)
        await library.close()
        #expect(try place.staged().isEmpty)
        let record = try place.onDisk(entry.id)
        #expect(record.processing == .waiting)
        #expect(record.attempts == 0)

        place.fake.set(nil)
        let next = try await place.open()
        await next.resumeUnfinished()
        try await next.reaches(.done, entry.id)
        await next.close()
    }
}

@Test func closeDoesNotWaitForAHungCheck() async throws {
    try await LibraryPlace.with { place in
        let gate = AsyncGate()
        place.fake.set { job in
            await gate.waitIgnoringCancellation()
            return FakeProcessing.pictures(job)
        }
        var limits = LibraryLimits()
        limits.closeSeconds = 0.1
        let library = try await place.open(limits: limits)
        let log = await ChangeLog.of(library)
        let entry = try await library.added(try place.file("Talk.pdf"))
        try await gate.waitUntilEntered()
        await library.close()
        try await eventually { log.hasEnded }
        #expect(gate.entered == 1)
        #expect(place.abandoned.count == 0)

        // The next one has the library, and the late end of the check changes nothing in it.
        let next = try await place.open()
        let before = try place.onDisk(entry.id)
        #expect(before.processing == .waiting)
        #expect(before.attempts == 1) // it may still bring the app down
        try FileManager.default.createDirectory(at: place.fake.jobs[0].work, withIntermediateDirectories: false)
        gate.open()
        try await eventually { (try? place.staged().isEmpty) == true }
        #expect(try place.onDisk(entry.id) == before)
        #expect(try place.names(place.paths.itemFolder(entry.id)).count == 2)
        await next.close()
    }
}

// MARK: Processing

@Test func removeDuringProcessing() async throws {
    try await LibraryPlace.with { place in
        let gate = AsyncGate()
        place.fake.set { job in
            // Does not listen, and still brings a result.
            await gate.waitIgnoringCancellation()
            return FakeProcessing.pictures(job)
        }
        let library = try await place.open()
        let log = await ChangeLog.of(library)
        let removed = try await library.added(try place.file("Talk.pdf"))
        let other = try await library.added(try place.file("Other.pdf", "other"))
        try await gate.waitUntilEntered()
        try await library.remove(removed.id)
        #expect(await library.entries.map(\.id) == [other.id])
        #expect(try place.items() == [other.id.log])
        await #expect(throws: LibraryError.unknownEntry) { try await library.remove(removed.id) }
        gate.open()
        try await library.reaches(.done, other.id)
        await library.close()
        #expect(try place.staged().isEmpty)
        #expect(try place.items() == [other.id.log])
        try await eventually { log.hasEnded }
        let end = try #require(log.changes.firstIndex(of: .removed(removed.id)))
        #expect(!log.changes[end...].contains { if case .changed(let entry) = $0 { entry.id == removed.id } else { false } })
    }
}

@Test func anEntryWhoseFolderIsGoneCanBeRemoved() async throws {
    try await LibraryPlace.with { place in
        let library = try await place.open()
        let entry = try await library.added(try place.file("Talk.pdf"))
        try await library.reaches(.done, entry.id)
        try FileManager.default.removeItem(at: place.paths.itemFolder(entry.id))
        await #expect(throws: LibraryError.notWritable) { try await library.rename(entry.id, to: "New") }
        #expect(await library.entries.map(\.title) == ["Talk"])
        try await library.remove(entry.id)
        #expect(await library.entries.isEmpty)
        await library.close()
    }
}

@Test func changingTheNotesGivesUpTheSafeCopyFirst() async throws {
    try await LibraryPlace.with { place in
        let library = try await place.open()
        let id = try await library.added(try place.file("Talk.pdf")).id
        try await library.reaches(.done, id)
        let gate = AsyncGate()
        place.fake.set { job in
            try await gate.wait()
            return FakeProcessing.pictures(job)
        }
        let log = await ChangeLog.of(library)
        try await library.setPDFNotes(.right, for: id)
        try await eventually { !log.changes.isEmpty }
        // On the disk as well, before the new copy exists.
        try await gate.waitUntilEntered()
        #expect(try place.onDisk(id).entry.safeMode == nil)
        #expect(try place.onDisk(id).pdfNotes == .right)
        gate.open()
        let done = try await library.reaches(.done, id)
        #expect(done.safeMode?.directory == "items/\(id.log)/assets-2/safe")
        try await eventually { log.entries.last == done }
        #expect(log.entries.allSatisfy { $0.pdfNotes == .right })
        #expect(log.entries.dropLast().allSatisfy { $0.safeMode == nil && $0.thumbnailCount == 0 && $0.processing != .done })
        #expect(log.entries.count >= 3)

        // A player may still be reading the old one.
        let folder = place.paths.itemFolder(id)
        #expect(try String(contentsOf: folder.appendingPathComponent("assets-1/safe/0001.jpg"), encoding: .utf8) == "notes: none")
        #expect(try String(contentsOf: folder.appendingPathComponent("assets-2/safe/0001.jpg"), encoding: .utf8) == "notes: right")

        // Nothing to do for the same setting.
        let count = log.changes.count
        try await library.setPDFNotes(.right, for: id)
        #expect(await library.entry(id: id) == done)
        await library.close()
        #expect(log.changes.count == count)
        let next = try await place.open()
        #expect(try place.names(folder) == ["assets-2", "deck-\(id.log.prefix(8)).pdf", "item.json"])
        #expect(await next.entries == [done])
        await next.close()
    }
}

/// The dangerous one: the result of the running check is a copy that shows the notes.
@Test func aCheckForTheOldNotesIsNeverPublished() async throws {
    try await LibraryPlace.with { place in
        let gate = AsyncGate()
        place.fake.set { job in
            if job.pdfNotes == nil { await gate.waitIgnoringCancellation() }
            return FakeProcessing.pictures(job)
        }
        let library = try await place.open()
        let log = await ChangeLog.of(library)
        let id = try await library.added(try place.file("Talk.pdf")).id
        try await gate.waitUntilEntered()
        try await library.setPDFNotes(.left, for: id)
        #expect(await library.entry(id: id)?.processing == .waiting)
        gate.open()
        let done = try await library.reaches(.done, id)
        #expect(place.fake.jobs.map(\.pdfNotes) == [nil, .left])
        let safe = try #require(done.safeMode?.directory)
        #expect(try String(contentsOf: place.root.appendingPathComponent("\(safe)/0001.jpg"), encoding: .utf8) == "notes: left")
        await library.close()
        try await eventually { log.hasEnded }
        // The dropped one was never shown, not even for a moment.
        #expect(log.entries.compactMap(\.safeMode) == [done.safeMode])
        #expect(try place.names(place.paths.itemFolder(id)).count == 3)
        #expect(try place.onDisk(id).attempts == 0)
        #expect(try place.staged().isEmpty)
    }
}

/// An item of a saved show may name the old folder, so its number must not come back with other pictures in it.
@Test func aGenerationIsNotUsedAgainAfterACrash() async throws {
    try await LibraryPlace.with { place in
        let library = try await place.open()
        let id = try await library.added(try place.file("Talk.pdf")).id
        try await library.reaches(.done, id)
        place.fake.set { _ in throw CancellationError() }
        try await library.setPDFNotes(.right, for: id)
        try await library.reaches(.interrupted, id)
        await library.close()
        place.fake.set(nil)
        let next = try await place.open()
        #expect(try place.names(place.paths.itemFolder(id)).count == 2)
        try await next.recheck(id)
        #expect(try await next.reaches(.done, id).safeMode?.directory == "items/\(id.log)/assets-2/safe")
        await next.close()
    }
}

@Test func notesAreForPDFOnly() async throws {
    try await LibraryPlace.with { place in
        let library = try await place.open()
        let id = try await library.added(try place.file("Clip.mov")).id
        let done = try await library.reaches(.done, id)
        try await library.setPDFNotes(.right, for: id)
        #expect(await library.entry(id: id) == done)
        await library.close()
    }
}

@Test func recheckKeepsTheAssetsUntilNewOnesAreThere() async throws {
    try await LibraryPlace.with { place in
        let library = try await place.open()
        let id = try await library.added(try place.file("Talk.pdf")).id
        let first = try await library.reaches(.done, id)
        let gate = AsyncGate()
        place.fake.set { job in
            try await gate.wait()
            return FakeProcessing.pictures(job)
        }
        try await library.recheck(id)
        try await gate.waitUntilEntered()
        #expect(await library.entry(id: id)?.safeMode == first.safeMode)
        // Again while it runs: the running one is given up.
        try await library.recheck(id)
        try await gate.waitUntilEntered(2)
        gate.open()
        let second = try await library.reaches(.done, id)
        #expect(second.safeMode?.directory == "items/\(id.log)/assets-2/safe")
        #expect(FileManager.default.fileExists(atPath: place.root.appendingPathComponent(first.safeMode?.directory ?? "?").path))
        #expect(place.fake.jobs.count == 3)
        await library.close()
        #expect(try place.staged().isEmpty)
        await #expect(throws: LibraryError.notWritable) { try await library.recheck(id) }
    }
}

@Test func aCancelledCheckIsInterruptedUntilRecheck() async throws {
    try await LibraryPlace.with { place in
        let gate = AsyncGate()
        place.fake.set { job in
            try await gate.wait()
            return FakeProcessing.pictures(job)
        }
        let library = try await place.open()
        let running = try await library.added(try place.file("1.pdf", "1")).id
        let waiting = try await library.added(try place.file("2.pdf", "2")).id
        try await gate.waitUntilEntered()
        await library.cancelProcessing(waiting)
        await library.cancelProcessing(running)
        await library.cancelProcessing(LibraryID())
        for id in [running, waiting] {
            #expect(await library.entry(id: id)?.processing == .interrupted)
            try await eventually { (try? place.onDisk(id).attempts) == 0 }
            #expect(try place.onDisk(id).processing == .interrupted)
        }
        await library.resumeUnfinished()
        #expect(await library.entry(id: running)?.processing == .interrupted)
        gate.open()
        try await library.recheck(running)
        try await library.reaches(.done, running)
        #expect(place.fake.jobs.count == 2)
        await library.close()
        #expect(try place.staged().isEmpty)
    }
}

@Test func progressOfACheckIsLimitedAndOnlyGoesUp() async throws {
    try await LibraryPlace.with { place in
        let gate = AsyncGate()
        place.fake.set { job in
            for step in [0.5, 0.2, .nan, 7, -1] + (1...500).map({ Double($0) / 500 }) { job.progress(step) }
            try await gate.wait()
            return FakeProcessing.pictures(job)
        }
        var limits = LibraryLimits()
        limits.progressInterval = 60
        let library = try await place.open(limits: limits)
        let log = await ChangeLog.of(library)
        let id = try await library.added(try place.file("Talk.pdf")).id
        try await library.reaches(.running(0.5), id)
        gate.open()
        try await library.reaches(.done, id)
        await library.close()
        try await eventually { log.hasEnded }
        #expect(log.entries.map(\.processing) == [.waiting, .running(0), .running(0.5), .done])
    }
}

/// Work that does not return until the test lets it; two minutes at most.
private final class HungWork: Sendable {
    private let hasBegun = OSAllocatedUnfairLock(initialState: false)
    private let gate = DispatchSemaphore(value: 0)

    /// Comes back when the caller has given up. The work still has its thread then.
    func start(_ abandoned: AbandonedWork) async throws {
        for stall in [0.2, 2, 20] {
            let held = abandoned.count
            await #expect(throws: BlockingError.stalled) {
                try await runBlocking(stall: stall, abandoned: abandoned) { _ in
                    self.hasBegun.withLock { $0 = true }
                    _ = self.gate.wait(timeout: .now() + 120)
                }
            }
            if hasBegun.withLock({ $0 }) { return }
            // The Mac is loaded, and the time was up before the work began, so that it never does. Again, with more.
            try await eventually(within: patience) { abandoned.count == held }
        }
        Issue.record("the work never began in time")
    }

    func end() { gate.signal() }
}

@Test func whileThreeThreadsAreHeldChecksWaitAndThenGoOn() async throws {
    try await LibraryPlace.with { place in
        let library = try await place.open()
        let first = try await library.added(try place.file("1.pdf", "1")).id
        let checked = try await library.reaches(.done, first, within: patience)
        let hung = (0..<3).map { _ in HungWork() }
        for work in hung { try await work.start(place.abandoned) }
        #expect(place.abandoned.count == 3)

        let log = await ChangeLog.of(library)
        let second = try await library.added(try place.file("2.pdf", "2")).id
        try await library.recheck(first)
        let third = try await library.added(try place.file("3.pdf", "3")).id
        await library.cancelProcessing(third)
        // Not started, and nothing untrue is said of the files. A good safe-mode copy is not lost by it.
        #expect(place.fake.jobs.count == 1)
        #expect(await library.entry(id: second)?.processing == .waiting)
        #expect(await library.entry(id: second)?.report.issues == [])
        #expect(await library.entry(id: second)?.report.result.status == .unchecked)
        #expect(await library.entry(id: first)?.safeMode == checked.safeMode)
        #expect(try place.onDisk(second).processing == .waiting)
        #expect(try place.onDisk(second).attempts == 0)
        try await eventually(within: patience) { log.entries.count == 4 }

        // One returns, two are still held: that is below the limit.
        hung[0].end()
        #expect(try await library.reaches(.done, second, within: patience).report.result.status == .green)
        #expect(try await library.reaches(.done, first, within: patience).report.result.status == .green)
        #expect(place.abandoned.count == 2)
        #expect(await library.entry(id: third)?.processing == .interrupted)
        #expect(place.fake.jobs.count == 3)
        for work in hung { work.end() }
        await library.close()
        #expect(log.entries.allSatisfy { !$0.report.issues.contains(.checkTimeout) })
    }
}

@Test func aCheckThatWaitedForThreadsIsMadeInTheNextRun() async throws {
    try await LibraryPlace.with { place in
        let library = try await place.open()
        let hung = (0..<3).map { _ in HungWork() }
        for work in hung { try await work.start(place.abandoned) }
        let id = try await library.added(try place.file("Talk.pdf")).id
        await library.close()
        #expect(place.fake.jobs.isEmpty)

        // A return after the end changes nothing in the library that is closed.
        for work in hung { work.end() }
        try await eventually(within: patience) { place.abandoned.count == 0 }
        #expect(try place.onDisk(id).processing == .waiting)
        let next = try await place.open()
        #expect(place.fake.jobs.isEmpty)
        await next.resumeUnfinished()
        #expect(try await next.reaches(.done, id, within: patience).report.result.status == .green)
        await next.close()
    }
}

/// A bad stick, taken out: the next deck is as good as any.
@Test func afterThreeStalledImportsThatEndedTheNextFileIsChecked() async throws {
    try await LibraryPlace.with { place in
        let gate = DispatchSemaphore(value: 0)
        var limits = LibraryLimits()
        limits.copyStallSeconds = 0.3
        let bad = try await place.open(limits: limits, copier: .stepping {
            if case .willCreate = $0 { _ = gate.wait(timeout: .now() + 60) }
        })
        for number in 0..<3 {
            await #expect(throws: ImportError.sourceStalled) {
                try await bad.importFile(at: try place.file("bad \(number).pdf", "\(number)"))
            }
        }
        for _ in 0..<3 { gate.signal() }
        try await eventually(within: patience) { place.abandoned.droppedCount == 3 }
        #expect(place.abandoned.count == 0)
        await bad.close()

        // The same count, with the usual stall time.
        let library = try await place.open()
        let id = try await library.added(try place.file("Good.pdf")).id
        let done = try await library.reaches(.done, id, within: patience)
        #expect(done.report.result.status == .green)
        #expect(done.safeMode != nil)
        await library.close()
    }
}

// MARK: A recheck that cannot make new assets

/// The real pictures of a PDF, on a disk that fills up.
@Test func aRecheckWithoutRoomKeepsTheSafeCopy() async throws {
    try await LibraryPlace.with { place in
        let bench = try Bench()
        defer { bench.remove() }
        let free = OSAllocatedUnfairLock(initialState: Int64.max)
        var writer = AssetWriter(abandoned: place.abandoned)
        writer.freeSpace = { _ in free.withLock { $0 } }
        place.fake.set { [writer] in try await writer.process($0) }
        var library = try await place.open()
        let source = try bench.pdf(pages: 3) { page, context in context.fill(CGRect(x: 20, y: 20, width: 40 * page, height: 60)) }
        let id = try await library.added(source).id
        let before = try await library.reaches(.done, id, within: patience)
        #expect(before.report.result == PreflightResult(status: .green))
        #expect(before.safeMode?.slideCount == 3)

        free.withLock { $0 = LibraryLimits().freeBytes - 1 }
        try await library.recheck(id)
        let after = try await library.reaches(.done, id, within: patience)
        #expect(after.safeMode == before.safeMode)
        #expect(after.thumbnailCount == 3)
        // Every page was looked at and is good: green, with a note on what was not done.
        #expect(after.report.result.status == .green)
        #expect(after.report.issues == [.assetsKept])

        // It stays through the next run, and can be played.
        await library.close()
        library = try await place.open()
        #expect(await library.entries == [after])
        let safe = try #require(after.safeMode?.directory)
        #expect(try place.names(place.root.appendingPathComponent(safe)) == ["0001.jpg", "0002.jpg", "0003.jpg", "manifest.json"])
        let item = after.makeItem()
        let root = library.root
        try await MainActor.run {
            _ = try OwnPlayerFactory(libraryRoot: root, outputPixelSize: CGSize(width: 100, height: 100))
                .makePlayer(for: item, mode: .safeMode)
        }

        // With room again, a recheck makes a new one and the note goes.
        free.withLock { $0 = .max }
        try await library.recheck(id)
        let renewed = try await library.reaches(.done, id, within: patience)
        #expect(renewed.report.issues == [])
        #expect(renewed.safeMode?.directory == "items/\(id.log)/assets-2/safe")

        // The other notes side: the old copy is wrong now, so it goes, room or not.
        free.withLock { $0 = 0 }
        try await library.setPDFNotes(.right, for: id)
        let other = try await library.reaches(.done, id, within: patience)
        #expect(other.safeMode == nil)
        #expect(other.thumbnailCount == 0)
        #expect(other.report.issues.contains(PageCheck.assetsMissing))
        #expect(!other.report.issues.contains(.assetsKept))
        await library.close()
        library = try await place.open()
        #expect(try place.names(place.paths.itemFolder(id)).count == 2)
        #expect(await library.entries.first?.safeMode == nil)
        await library.close()
    }
}

@Test func anImageRecheckThatCannotBeginKeepsItsSafeMode() async throws {
    try await LibraryPlace.with { place in
        place.fake.set { job in
            var outcome = FakeProcessing.pictures(job)
            outcome.safe = .content
            return outcome
        }
        try place.file("Pictures/a.jpg")
        let library = try await place.open()
        let id = try await library.added(place.stick.appendingPathComponent("Pictures")).id
        let before = try await library.reaches(.done, id, within: patience)
        #expect(before.safeMode?.directory == before.libraryPath)
        try await eventually(within: patience) { (try? place.staged().isEmpty) == true }

        chmod(place.paths.stagingFolder.path, 0o500)
        try await library.recheck(id)
        let after = try await library.reaches(.done, id, within: patience)
        #expect(place.fake.jobs.count == 1) // it did not begin
        #expect(after.safeMode == before.safeMode)
        #expect(after.thumbnailCount == before.thumbnailCount)
        #expect(after.report.result.status == .unchecked)
        #expect(after.report.issues == [.assetsKept])

        chmod(place.paths.stagingFolder.path, 0o700)
        try await library.recheck(id)
        #expect(try await library.reaches(.done, id, within: patience).report.result == PreflightResult(status: .green))
        await library.close()
    }
}

@Test func whateverStopsARecheckTheAssetsStay() async throws {
    enum Failure: CaseIterable { case timeout, onlyThumbnails, attemptNotSaved, notMoved, recordNotSaved }
    for failure in Failure.allCases {
        try await LibraryPlace.with { place in
            let isSecond = OSAllocatedUnfairLock(initialState: false)
            var library = try await place.open(step: { step in
                guard isSecond.withLock({ $0 }), let name = try? place.items().first else { return }
                let folder = place.paths.itemsFolder.appendingPathComponent(name)
                switch (step, failure) {
                case (.attemptSaved, .notMoved): try? Data().write(to: folder.appendingPathComponent("assets-2"))
                case (.assetsMoved, .recordNotSaved): chmod(folder.path, 0o500)
                default: break
                }
            })
            let id = try await library.added(try place.file("Talk.pdf")).id
            let before = try await library.reaches(.done, id, within: patience)
            isSecond.withLock { $0 = true }
            place.fake.set { job in
                var outcome = FakeProcessing.pictures(job)
                guard failure == .timeout || failure == .onlyThumbnails else { return outcome }
                outcome.safe = .none
                outcome.safeSlideCount = 0
                outcome.thumbnailCount = failure == .timeout ? 0 : 1
                let first = failure == .timeout ? PreflightIssue.checkTimeout : PageCheck.assetsMissing
                outcome.report = PreflightReport(issues: [first], isComplete: failure != .timeout)
                return outcome
            }
            let folder = place.paths.itemFolder(id)
            if failure == .attemptNotSaved {
                // `recheck` itself has to get through.
                let gate = AsyncGate()
                let other = try await library.added(try place.file("Other.pdf", "other")).id
                try await library.reaches(.done, other, within: patience)
                place.fake.set { job in
                    await gate.waitIgnoringCancellation()
                    return FakeProcessing.pictures(job)
                }
                try await library.recheck(other)
                try await gate.waitUntilEntered()
                try await library.recheck(id)
                chmod(folder.path, 0o500)
                gate.open()
            } else {
                try await library.recheck(id)
            }
            let after = try await library.reaches(.done, id, within: patience)
            #expect(after.safeMode == before.safeMode, "\(failure)")
            #expect(after.thumbnailCount == 1, "\(failure)")
            let status: PreflightStatus = switch failure {
            case .timeout: .red
            case .attemptNotSaved: .unchecked
            case .onlyThumbnails, .notMoved, .recordNotSaved: .green
            }
            #expect(after.report.result.status == status, "\(failure)")
            #expect(after.report.issues.last == .assetsKept, "\(failure)")
            #expect(!after.report.issues.contains(PageCheck.assetsMissing), "\(failure)")
            if failure == .timeout || failure == .onlyThumbnails {
                // Nothing is left in the way of the next generation.
                #expect(try !place.names(folder).contains("assets-2"), "\(failure)")
                place.fake.set(nil)
                try await library.recheck(id)
                let renewed = try await library.reaches(.done, id, within: patience)
                #expect(renewed.safeMode?.directory == "items/\(id.log)/assets-2/safe", "\(failure)")
                #expect(renewed.report.issues == [], "\(failure)")
                await library.close()
                return
            }
            await library.close()
            chmod(folder.path, 0o700)
            library = try await place.open()
            #expect(await library.entry(id: id)?.safeMode == before.safeMode, "\(failure)")
            #expect(try place.names(folder.appendingPathComponent("assets-1/safe")) == ["0001.jpg"], "\(failure)")
            await library.close()
        }
    }
}

@Test func withoutRoomForTheAssetsTheEntryStays() async throws {
    enum Moment: CaseIterable { case beforeTheCheck, atTheMove, atTheRecord }
    for moment in Moment.allCases {
        try await LibraryPlace.with { place in
            let library = try await place.open(step: { step in
                guard let name = try? place.items().first else { return }
                let folder = place.paths.itemsFolder.appendingPathComponent(name)
                switch (step, moment) {
                case (.committed, .beforeTheCheck), (.assetsMoved, .atTheRecord): chmod(folder.path, 0o500)
                case (.attemptSaved, .atTheMove): try? Data().write(to: folder.appendingPathComponent("assets-1"))
                default: break
                }
            })
            let id = try await library.added(try place.file("Talk.pdf")).id
            let done = try await library.reaches(.done, id)
            #expect(done.report.issues.map(\.id) == ["assets.missing"], "\(moment)")
            #expect(done.report.result.status == .amber)
            #expect(done.safeMode == nil)
            #expect(done.thumbnailCount == 0)
            #expect(place.fake.jobs.count == (moment == .beforeTheCheck ? 0 : 1))
            await library.close()
            #expect(try place.staged().isEmpty)
        }
    }
}

// MARK: Changes

@Test func subscribersGetTheSameChangesAndNobodyWaitsForASlowOne() async throws {
    try await LibraryPlace.with { place in
        let library = try await place.open()
        let slow = await library.changes() // read only at the end
        let logs = [await ChangeLog.of(library), await ChangeLog.of(library)]
        var ids: [LibraryID] = []
        for number in 0..<5 { ids.append(try await library.added(try place.file("\(number).pdf", "\(number)")).id) }
        for id in ids { try await library.reaches(.done, id) }
        for number in 0..<50 { try await library.rename(ids[number % 5], to: "Title \(number)") }
        try await library.remove(ids[0])
        await library.close()
        try await eventually { logs.allSatisfy(\.hasEnded) }
        let expected = 5 * 3 + 50 + 1 // waiting, running and done of each; the titles; the removal
        #expect(logs[0].changes.count == expected)
        #expect(logs[0].changes == logs[1].changes)
        #expect(await slow.reduce(into: []) { $0.append($1) } == logs[0].changes)
        #expect(await library.changes().reduce(into: 0) { count, _ in count += 1 } == 0) // closed
    }
}

@Test func renameCleansAndKeepsTheTitle() async throws {
    try await LibraryPlace.with { place in
        let library = try await place.open()
        let id = try await library.added(try place.file("Talk.pdf")).id
        try await library.reaches(.done, id)
        try await library.rename(id, to: " Opening\u{202E}\n ")
        #expect(await library.entries.map(\.title) == ["Opening"])
        await #expect(throws: LibraryError.unknownEntry) { try await library.rename(LibraryID(), to: "x") }
        await library.close()
        let next = try await place.open()
        #expect(await next.entries.map(\.title) == ["Opening"])
        await next.close()
    }
}

@Test func thumbnailsAreFoundByEntry() async throws {
    try await LibraryPlace.with { place in
        let library = try await place.open()
        let added = try await library.added(try place.file("Talk.pdf"))
        #expect(library.thumbnailURL(added, slide: 1) == nil)
        let done = try await library.reaches(.done, added.id)
        let url = try #require(library.thumbnailURL(done, slide: 1))
        #expect(try Data(contentsOf: url) == Data("notes: none".utf8))
        #expect(library.thumbnailURL(done, slide: 0) == nil)
        #expect(library.thumbnailURL(done, slide: 2) == nil)
        await library.close()
        let next = try await place.open()
        #expect(next.thumbnailURL(done, slide: 1) == url)
        try await next.remove(added.id)
        #expect(next.thumbnailURL(done, slide: 1) == nil)
        await next.close()
    }
}
