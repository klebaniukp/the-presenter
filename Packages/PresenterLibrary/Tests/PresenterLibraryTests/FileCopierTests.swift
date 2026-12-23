import CryptoKit
import Darwin
import Foundation
import os
import Testing
@testable import PresenterLibrary

private let deck = "deck-1A2B3C4D"

private func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

private func mode(_ url: URL) throws -> Int {
    try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
}

@Test func checksumOfAKnownValue() async throws {
    try await ImportPlace.with { place in
        let source = try await place.inspect(try place.file("Talk.PDF", Data("abc".utf8)))
        let copy = try await place.copy(source)
        // The SHA-256 example of FIPS 180-2.
        #expect(copy.checksum == "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(copy.name == "\(deck).pdf")
        #expect(copy.byteCount == 3)
        #expect(try Data(contentsOf: place.work.appendingPathComponent(copy.name)) == Data("abc".utf8))
    }
}

@Test func aFileOfManyPiecesAndAnEmptyOne() async throws {
    try await ImportPlace.with { place in
        place.limits.copyPieceBytes = 1000
        let data = bytes(3500)
        let seen = OSAllocatedUnfairLock(initialState: [Double]())
        let copy = try await place.copy(try await place.inspect(try place.file("Clip.mov", data))) { value in
            seen.withLock { $0.append(value) }
        }
        #expect(copy.checksum == "sha256:" + sha256(data))
        #expect(try Data(contentsOf: place.work.appendingPathComponent(copy.name)) == data)
        let steps: [Double] = [1000, 2000, 3000, 3500]
        #expect(seen.withLock { $0 } == steps.map { $0 / 3500 })
    }
    try await ImportPlace.with { place in
        let copy = try await place.copy(try await place.inspect(try place.file("Empty.pdf", Data())))
        #expect(copy.checksum == "sha256:" + sha256(Data()))
        #expect(try place.leftovers() == ["\(deck).pdf"])
    }
}

@Test func imagesAreStoredByNumber() async throws {
    try await ImportPlace.with { place in
        for name in ["10", "2", "1"] { try place.file("Photos/\(name).jpg", Data(name.utf8)) }
        let copy = try await place.copy(try await place.inspect(place.stick.appendingPathComponent("Photos")))
        #expect(copy.name == deck)
        #expect(try place.leftovers() == [deck, "\(deck)/0001.jpg", "\(deck)/0002.jpg", "\(deck)/0003.jpg"])
        let stored = try (1...3).map {
            try String(contentsOf: place.work.appendingPathComponent("\(deck)/000\($0).jpg"), encoding: .utf8)
        }
        #expect(stored == ["1", "2", "10"])
        let list = zip(1..., ["1", "2", "10"]).map { "000\($0).jpg\0\(sha256(Data($1.utf8)))\n" }.joined()
        #expect(copy.checksum == "sha256:" + sha256(Data(list.utf8)))
    }
}

/// Safe mode plays a folder, so a single picture is stored in one.
@Test func aSingleImageIsStoredInAFolder() async throws {
    try await ImportPlace.with { place in
        let copy = try await place.copy(try await place.inspect(try place.file("Photo.JPG")))
        #expect(copy.name == deck)
        #expect(try place.leftovers() == [deck, "\(deck)/0001.jpg"])
    }
}

@Test func modesAndAttributesAreNotCopied() async throws {
    try await ImportPlace.with { place in
        let inner = try place.file("Talk.key/Data/a")
        let package = place.stick.appendingPathComponent("Talk.key")
        try FileManager.default.createDirectory(at: package.appendingPathComponent("Empty"), withIntermediateDirectories: true)
        #expect(chmod(inner.path, 0o777) == 0)
        #expect(setxattr(inner.path, "com.apple.quarantine", "x", 1, 0, 0) == 0)
        let copy = try await place.copy(try await place.inspect(package))
        let stored = place.work.appendingPathComponent(copy.name)
        #expect(copy.name == "\(deck).key")
        #expect(try place.leftovers() == ["", "/Data", "/Data/a", "/Empty"].map { "\(deck).key\($0)" })
        for folder in ["", "Data", "Empty"] { #expect(try mode(stored.appendingPathComponent(folder)) == 0o700) }
        #expect(try mode(stored.appendingPathComponent("Data/a")) == 0o600)
        #expect(getxattr(stored.appendingPathComponent("Data/a").path, "com.apple.quarantine", nil, 0, 0, 0) == -1)
    }
}

// MARK: The source changes during the copy

private enum Change: CaseIterable { case deleted, cut, grown, savedAgain, replacedByLink }

@Test(arguments: Change.allCases)
private func aSourceThatChangesDuringTheCopy(change: Change) async throws {
    try await ImportPlace.with { place in
        place.limits.copyPieceBytes = 1000
        let url = try place.file("Talk.pdf", bytes(3000))
        let other = try place.file("Other.pdf", bytes(3000))
        let source = try await place.inspect(url)
        place.system.step = { step in
            guard step == .copied(1000) else { return }
            do {
                switch change {
                case .deleted: try FileManager.default.removeItem(at: url)
                case .cut: #expect(truncate(url.path, 1500) == 0)
                case .grown: try append(bytes(500), to: url)
                case .savedAgain:
                    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)],
                                                          ofItemAtPath: url.path)
                case .replacedByLink:
                    try FileManager.default.removeItem(at: url)
                    try FileManager.default.createSymbolicLink(at: url, withDestinationURL: other)
                }
            } catch { Issue.record(error) }
        }
        await #expect(throws: change == .deleted ? ImportError.sourceMissing : .changedWhileCopying) {
            try await place.copy(source)
        }
        #expect(try place.leftovers().isEmpty)
    }
}

/// Never more bytes than were there at the start, however fast the source grows.
@Test func aGrowingSourceDoesNotFillTheDisk() async throws {
    try await ImportPlace.with { place in
        place.limits.copyPieceBytes = 1000
        let url = try place.file("Talk.pdf", bytes(3000))
        let source = try await place.inspect(url)
        let written = OSAllocatedUnfairLock(initialState: 0)
        place.system.write = { descriptor, piece in
            let count = Darwin.write(descriptor, piece.baseAddress, piece.count)
            written.withLock { $0 += count }
            return count
        }
        place.system.step = { step in
            guard case .copied = step else { return }
            do { try append(bytes(2000), to: url) } catch { Issue.record(error) }
        }
        await #expect(throws: ImportError.changedWhileCopying) { try await place.copy(source) }
        #expect(written.withLock { $0 } == 3000)
    }
}

/// A disk with coarse times (FAT: 2 s) can hide a change. The checksum must then still be that of the copy. The source
/// grows here and is cut back, with other bytes in the part that was already copied.
@Test func theChecksumIsOfTheCopiedBytes() async throws {
    try await ImportPlace.with { place in
        place.limits.copyPieceBytes = 1000
        let original = bytes(3000)
        let url = try place.file("Talk.pdf", original)
        let source = try await place.inspect(url)
        let time = try #require(source.files.first).modified
        place.system.step = { step in
            guard step == .copied(1000) else { return }
            do {
                try append(bytes(500), to: url)
                let handle = try FileHandle(forWritingTo: url)
                try handle.write(contentsOf: Data(repeating: 0xFF, count: 1000))
                try handle.truncate(atOffset: 3000)
                try handle.close()
            } catch { Issue.record(error) }
            let old = timespec(tv_sec: time.seconds, tv_nsec: time.nanoseconds)
            #expect(utimensat(AT_FDCWD, url.path, [old, old], 0) == 0)
        }
        let copy = try await place.copy(source)
        #expect(try Data(contentsOf: url) != original)
        #expect(try Data(contentsOf: place.work.appendingPathComponent(copy.name)) == original)
        #expect(copy.checksum == "sha256:" + sha256(original))
    }
}

@Test func aFolderThatChangesDuringTheCopy() async throws {
    let changes: [(String, ImportError, @Sendable (URL) throws -> Void)] = [
        ("added", .changedWhileCopying, { try Data("x".utf8).write(to: $0.appendingPathComponent("3.jpg")) }),
        ("first gone", .changedWhileCopying, { try FileManager.default.removeItem(at: $0.appendingPathComponent("1.jpg")) }),
        ("next gone", .sourceMissing, { try FileManager.default.removeItem(at: $0.appendingPathComponent("2.jpg")) }),
        ("all gone", .sourceMissing, { try FileManager.default.removeItem(at: $0) }),
        ("next a pipe", .changedWhileCopying, {
            let next = $0.appendingPathComponent("2.jpg")
            try FileManager.default.removeItem(at: next)
            #expect(mkfifo(next.path, 0o600) == 0)
        }),
        ("next a link", .isLink, {
            let next = $0.appendingPathComponent("2.jpg")
            try FileManager.default.removeItem(at: next)
            try FileManager.default.createSymbolicLink(at: next, withDestinationURL: $0.appendingPathComponent("1.jpg"))
        }),
        ("a link on the way", .isLink, {
            let moved = $0.deletingLastPathComponent().appendingPathComponent("moved")
            try FileManager.default.moveItem(at: $0, to: moved)
            try FileManager.default.createSymbolicLink(at: $0, withDestinationURL: moved)
        }),
    ]
    for (name, error, change) in changes {
        try await ImportPlace.with { place in
            try place.file("Photos/2.jpg")
            let folder = try place.file("Photos/1.jpg").deletingLastPathComponent()
            let source = try await place.inspect(folder)
            place.system.step = { step in
                guard step == .copied(7) else { return }
                do { try change(folder) } catch { Issue.record(error) }
            }
            await #expect(throws: error, "\(name)") { try await place.copy(source) }
            #expect(try place.leftovers().isEmpty, "\(name)")
        }
    }
}

// MARK: Stall, cancel, space

@Test func aSourceThatStopsAnsweringIsAbandoned() async throws {
    try await ImportPlace.with { place in
        place.limits.copyPieceBytes = 1000
        place.limits.copyStallSeconds = 2
        let gate = Gate()
        let reads = OSAllocatedUnfairLock(initialState: 0)
        place.system.read = { descriptor, buffer in
            if reads.withLock({ $0 += 1; return $0 }) == 2 { gate.wait() }
            return Darwin.read(descriptor, buffer.baseAddress, buffer.count)
        }
        try place.file("Photos/2.jpg", bytes(3000))
        let folder = try place.file("Photos/1.jpg", bytes(3000)).deletingLastPathComponent()
        let source = try await place.inspect(folder)
        let task = Task { [place] in try await place.copy(source) }
        try await gate.waitUntilEntered()
        await #expect(throws: ImportError.sourceStalled) { try await task.value }
        // The thread still hangs in the read, and the copy is gone already.
        #expect(try place.leftovers().isEmpty)
        #expect(place.abandoned.count == 1)
        #expect(place.abandoned.droppedCount == 0)
        gate.open()
        try await eventually { place.abandoned.droppedCount == 1 }
        #expect(reads.withLock { $0 } == 2)
        #expect(try place.leftovers().isEmpty)
    }
}

@Test func cancelBetweenPieces() async throws {
    try await ImportPlace.with { place in
        place.limits.copyPieceBytes = 1000
        let gate = Gate()
        let steps = OSAllocatedUnfairLock(initialState: [FileCopier.Step]())
        place.system.step = { step in
            steps.withLock { $0.append(step) }
            if step == .copied(1000) { gate.wait() }
        }
        let source = try await place.inspect(try place.file("Talk.pdf", bytes(3000)))
        let task = Task { [place] in try await place.copy(source) }
        try await gate.waitUntilEntered()
        #expect(try place.leftovers() == ["\(deck).pdf"])
        task.cancel()
        await #expect(throws: ImportError.cancelled) { try await task.value }
        #expect(try place.leftovers().isEmpty)
        gate.open()
        try await eventually { place.abandoned.droppedCount == 1 }
        #expect(steps.withLock { $0 } == [.willCreate(0), .copied(1000)])
        #expect(try place.leftovers().isEmpty)
        #expect(place.abandoned.count == 0)
    }
}

/// The thread is past every other check and about to create its file when the caller cancels and goes on.
@Test func cancelBeforeAFileIsCreated() async throws {
    try await ImportPlace.with { place in
        let gate = Gate()
        place.system.step = { if $0 == .willCreate(0) { gate.wait() } }
        let source = try await place.inspect(try place.file("Talk.pdf"))
        let task = Task { [place] in try await place.copy(source) }
        try await gate.waitUntilEntered()
        task.cancel()
        await #expect(throws: ImportError.cancelled) { try await task.value }
        gate.open()
        try await eventually { place.abandoned.droppedCount == 1 }
        #expect(try place.leftovers().isEmpty)
    }
}

@Test func aCancelledTaskCopiesNothing() async throws {
    try await ImportPlace.with { place in
        let url = try place.file("Talk.pdf")
        let source = try await place.inspect(url)
        let task = Task { [place] in
            withUnsafeCurrentTask { $0?.cancel() }
            await #expect(throws: ImportError.cancelled) { try await place.inspect(url) }
            await #expect(throws: ImportError.cancelled) { try await place.copy(source) }
        }
        await task.value
        #expect(try place.leftovers().isEmpty)
    }
}

@Test func noSpaceBeforeTheCopy() async throws {
    try await ImportPlace.with { place in
        place.limits.freeBytes = 100
        let source = try await place.inspect(try place.file("Talk.pdf", bytes(50)))
        let steps = OSAllocatedUnfairLock(initialState: 0)
        place.system.step = { _ in steps.withLock { $0 += 1 } }
        place.system.freeSpace = { _ in 149 }
        await #expect(throws: ImportError.notEnoughSpace(needed: 150)) { try await place.copy(source) }
        #expect(steps.withLock { $0 } == 0)
        #expect(try place.leftovers().isEmpty)
        place.system.freeSpace = { _ in 150 }
        _ = try await place.copy(source)
    }
}

@Test(arguments: [(ENOSPC, true), (EIO, false)])
func theDiskFailsDuringTheCopy(code: Int32, isFull: Bool) async throws {
    try await ImportPlace.with { place in
        place.limits.copyPieceBytes = 1000
        place.limits.freeBytes = 100
        let written = OSAllocatedUnfairLock(initialState: 0)
        place.system.write = { descriptor, piece in
            // Half a piece at a time, as a disk that is nearly full may do.
            guard written.withLock({ $0 }) < 1500 else { errno = code; return -1 }
            let count = Darwin.write(descriptor, piece.baseAddress, min(piece.count, 500))
            written.withLock { $0 += count }
            return count
        }
        let source = try await place.inspect(try place.file("Talk.pdf", bytes(3000)))
        await #expect(throws: isFull ? ImportError.notEnoughSpace(needed: 3100) : .libraryNotWritable) {
            try await place.copy(source)
        }
        #expect(written.withLock { $0 } == 1500)
        #expect(try place.leftovers().isEmpty)
    }
}

@Test(arguments: [(EIO, ImportError.sourceUnreadable), (ENXIO, .sourceMissing)])
func readingFailsDuringTheCopy(code: Int32, error: ImportError) async throws {
    try await ImportPlace.with { place in
        place.limits.copyPieceBytes = 1000
        let reads = OSAllocatedUnfairLock(initialState: 0)
        place.system.read = { descriptor, buffer in
            let number = reads.withLock { $0 += 1; return $0 }
            if number == 2 { errno = EINTR; return -1 } // tried again
            if number == 3 { errno = code; return -1 }
            return Darwin.read(descriptor, buffer.baseAddress, buffer.count)
        }
        let source = try await place.inspect(try place.file("Talk.pdf", bytes(3000)))
        await #expect(throws: error) { try await place.copy(source) }
        #expect(reads.withLock { $0 } == 3)
        #expect(try place.leftovers().isEmpty)
    }
}

@Test func whatWasInTheWorkFolderIsNeitherReplacedNorRemoved() async throws {
    try await ImportPlace.with { place in
        let old = place.work.appendingPathComponent("\(deck).pdf")
        try Data("old".utf8).write(to: old)
        let source = try await place.inspect(try place.file("Talk.pdf"))
        await #expect(throws: ImportError.self) { try await place.copy(source) }
        #expect(try Data(contentsOf: old) == Data("old".utf8))
    }
}

@Test func aWorkFolderThatIsMissing() async throws {
    try await ImportPlace.with { place in
        let source = try await place.inspect(try place.file("Talk.pdf"))
        try FileManager.default.removeItem(at: place.work)
        await #expect(throws: ImportError.libraryNotWritable) { try await place.copy(source) }
        place.system.freeSpace = FileCopier.freeSpace
        await #expect(throws: ImportError.libraryNotWritable) { try await place.copy(source) }
    }
}

@Test func freeSpaceOfARealDisk() throws {
    #expect(try FileCopier.freeSpace(at: FileManager.default.temporaryDirectory) > 0)
}

@Test func theCopierOfTheAppCountsHeldThreadsWithAllOthers() throws {
    let copier = FileCopier()
    #expect(copier.abandoned === AbandonedWork.shared)
    #expect("\(copier.limits)" == "\(LibraryLimits())")
    #expect(try copier.system.freeSpace(FileManager.default.temporaryDirectory) > 0)
}

// MARK: Calls that do not do what was asked

/// A signal can end either call before it has done anything.
@Test func anInterruptedReadOrWriteIsTriedAgain() async throws {
    try await ImportPlace.with { place in
        place.limits.copyPieceBytes = 1000
        let data = bytes(3000)
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let writes = OSAllocatedUnfairLock(initialState: 0)
        place.system.read = { descriptor, buffer in
            if reads.withLock({ $0 += 1; return $0 }) == 2 { errno = EINTR; return -1 }
            return Darwin.read(descriptor, buffer.baseAddress, buffer.count)
        }
        place.system.write = { descriptor, piece in
            if writes.withLock({ $0 += 1; return $0 }) == 2 { errno = EINTR; return -1 }
            return Darwin.write(descriptor, piece.baseAddress, piece.count)
        }
        let copy = try await place.copy(try await place.inspect(try place.file("Talk.pdf", data)))
        #expect(copy.checksum == "sha256:" + sha256(data))
        #expect(try Data(contentsOf: place.work.appendingPathComponent(copy.name)) == data)
        #expect(reads.withLock { $0 } == 4)
        #expect(writes.withLock { $0 } == 4)
    }
}

@Test func aDiskThatTakesNoBytesEndsTheCopy() async throws {
    try await ImportPlace.with { place in
        place.system.write = { _, _ in 0 }
        let source = try await place.inspect(try place.file("Talk.pdf"))
        await #expect(throws: ImportError.libraryNotWritable) { try await place.copy(source) }
        #expect(try place.leftovers().isEmpty)
    }
}

@Test func aCopyThatCannotBeRemovedDoesNotReplaceTheError() async throws {
    try await ImportPlace.with { place in
        place.limits.copyPieceBytes = 1000
        let work = place.work
        let reads = OSAllocatedUnfairLock(initialState: 0)
        place.system.read = { descriptor, buffer in
            if reads.withLock({ $0 += 1; return $0 }) == 2 { errno = EIO; return -1 }
            return Darwin.read(descriptor, buffer.baseAddress, buffer.count)
        }
        place.system.step = { if $0 == .copied(1000) { chmod(work.path, 0o500) } }
        defer { chmod(work.path, 0o700) }
        let source = try await place.inspect(try place.file("Talk.pdf", bytes(3000)))
        await #expect(throws: ImportError.sourceUnreadable) { try await place.copy(source) }
        #expect(try place.leftovers() == ["\(deck).pdf"]) // it could not be removed
    }
}

@Test func aSourceThatCannotBeReadAgainAfterTheCopy() async throws {
    try await ImportPlace.with { place in
        let inner = try place.file("Talk.key/Data/a").deletingLastPathComponent()
        let source = try await place.inspect(inner.deletingLastPathComponent())
        place.system.step = { if $0 == .copied(7) { chmod(inner.path, 0) } }
        defer { chmod(inner.path, 0o700) }
        await #expect(throws: ImportError.sourceUnreadable) { try await place.copy(source) }
        #expect(try place.leftovers().isEmpty)
    }
}
