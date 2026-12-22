import CryptoKit
import Darwin
import Foundation
import os

/// What a finished copy is.
struct CopiedContent: Equatable, Sendable {
    let name: String // in the work folder
    let checksum: String // "sha256:<hex>" of the bytes that were written
    let byteCount: Int64
}

/// Copies an inspected source into a work folder on the library's disk. One copy at a time is the caller's business.
struct FileCopier: Sendable {
    enum Step: Equatable, Sendable {
        case willCreate(Int) // the file with this index, not there yet
        case copied(Int64) // bytes in all, after each piece
    }

    /// The system calls that tests replace. `read` and `write` answer as the calls do, with `errno`.
    struct System: Sendable {
        var read: @Sendable (Int32, UnsafeMutableRawBufferPointer) -> Int = { Darwin.read($0, $1.baseAddress, $1.count) }
        var write: @Sendable (Int32, UnsafeRawBufferPointer) -> Int = { Darwin.write($0, $1.baseAddress, $1.count) }
        var freeSpace: @Sendable (URL) throws -> Int64 = FileCopier.freeSpace
        var step: @Sendable (Step) -> Void = { _ in }
    }

    var limits = LibraryLimits()
    var abandoned = AbandonedWork.shared
    var system = System()

    /// Copies into `work`, an existing folder. When this throws, nothing of the copy is left in `work`, and an abandoned
    /// thread that wakes later adds nothing. `progress` is called on a background thread after each piece, with 0 to 1.
    func copy(_ source: ImportSource, id: LibraryID, into work: URL,
              progress: @escaping @Sendable (Double) -> Void) async throws(ImportError) -> CopiedContent {
        let name = LibraryPaths.deckName(id, fileExtension: source.fileExtension)
        let needed = source.byteCount + limits.freeBytes
        let target = CopyTarget(path: work.appendingPathComponent(name).path(percentEncoded: false), needed: needed)
        do {
            return try await runImportStep(stall: limits.copyStallSeconds, abandoned: abandoned) { [self] probe in
                guard let free = try? system.freeSpace(work) else { throw ImportError.libraryNotWritable }
                guard free >= needed else { throw ImportError.notEnoughSpace(needed: needed) }
                let checksum = try CopyRun(source: source, target: target, limits: limits, system: system, probe: probe,
                                           progress: progress).run()
                return CopiedContent(name: name, checksum: checksum, byteCount: source.byteCount)
            }
        } catch {
            LibraryLog.logger.notice("copy ended early: \(source.files.count) files, \(source.byteCount) bytes were planned")
            await withCheckedContinuation { done in
                DispatchQueue.global(qos: .utility).async {
                    target.discard()
                    done.resume()
                }
            }
            throw error
        }
    }

    /// What macOS can free for something the user asked for. That figure is 0 on some disks, so the plain one counts too.
    static func freeSpace(at folder: URL) throws -> Int64 {
        let values = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                         .volumeAvailableCapacityKey])
        return max(values.volumeAvailableCapacityForImportantUsage ?? 0, Int64(values.volumeAvailableCapacity ?? 0))
    }
}

/// The copy on disk. Creating and discarding exclude each other: once the caller has gone on and discarded the copy,
/// a late thread sees the cancelled probe and creates nothing more.
private final class CopyTarget: Sendable {
    let path: String
    private let needed: Int64 // bytes, for the error when the disk is full
    private let isCreated = OSAllocatedUnfairLock(initialState: false)

    init(path: String, needed: Int64) {
        self.path = path
        self.needed = needed
    }

    func path(of storedPath: String) -> String { storedPath.isEmpty ? path : path + "/" + storedPath }

    func createFolder(_ storedPath: String, _ probe: BlockingProbe) throws(ImportError) {
        _ = try create(probe) { mkdir(path(of: storedPath), 0o700) }
    }

    /// The descriptor, open for writing.
    func createFile(_ storedPath: String, _ probe: BlockingProbe) throws(ImportError) -> Int32 {
        try create(probe) {
            open(path(of: storedPath), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        }
    }

    private func create(_ probe: BlockingProbe, _ make: @Sendable () -> Int32) throws(ImportError) -> Int32 {
        let result = isCreated.withLock { isCreated -> Result<Int32, ImportError> in
            guard !probe.isCancelled else { return .failure(.cancelled) }
            let made = make()
            guard made >= 0 else { return .failure(error(errno)) }
            isCreated = true
            return .success(made)
        }
        return try result.get()
    }

    /// For an `errno` from creating or writing the copy.
    func error(_ code: Int32) -> ImportError {
        switch code {
        case ENOSPC, EDQUOT: .notEnoughSpace(needed: needed)
        // Two names of a package that are one on this disk, or a name it cannot hold: the source is at fault.
        case EEXIST, ENAMETOOLONG, EILSEQ: .sourceUnreadable
        default: .libraryNotWritable
        }
    }

    /// Removes only what this copy has made. Follows no link.
    func discard() {
        isCreated.withLock { isCreated in
            guard isCreated else { return }
            do {
                try FileManager.default.removeItem(atPath: path)
                isCreated = false
            } catch {
                LibraryLog.logger.error("copy not removed: error \((error as NSError).code)")
            }
        }
    }
}

/// The blocking part of one copy.
private struct CopyRun {
    let source: ImportSource
    let target: CopyTarget
    let limits: LibraryLimits
    let system: FileCopier.System
    let probe: BlockingProbe
    let progress: @Sendable (Double) -> Void

    /// The checksum. For a folder it covers, per file in stored order, "<stored path>\0<hash in hex>\n".
    func run() throws(ImportError) -> String {
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: max(1, limits.copyPieceBytes), alignment: 16)
        defer { buffer.deallocate() }
        if source.isStoredAsFolder { try target.createFolder("", probe) }
        for folder in source.folders { try target.createFolder(folder, probe) }

        var list = SHA256()
        var only = ""
        var copied: Int64 = 0
        for (index, file) in source.files.enumerated() {
            only = try copy(file, index: index, buffer, &copied)
            list.update(data: Data("\(file.storedPath)\0\(only)\n".utf8))
        }
        if source.isStoredAsFolder {
            for folder in source.folders + [""] { try syncFolder(folder) }
        }
        try checkUnchanged()
        return "sha256:" + (source.isStoredAsFolder ? Self.hex(list.finalize()) : only)
    }

    /// The hash of the bytes written, in hex.
    private func copy(_ file: ImportSource.File, index: Int, _ buffer: UnsafeMutableRawBufferPointer,
                      _ copied: inout Int64) throws(ImportError) -> String {
        let input = open(source.path(of: file), O_RDONLY | O_NONBLOCK | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard input >= 0 else { throw .source(errno) }
        defer { close(input) }
        var info = stat()
        guard fstat(input, &info) == 0 else { throw .source(errno) }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size == file.byteCount,
              ImportSource.FileTime(info) == file.modified else { throw .changedWhileCopying }

        system.step(.willCreate(index))
        let output = try target.createFile(file.storedPath, probe)
        defer { close(output) }

        var hash = SHA256()
        var left = file.byteCount // never more than was there at the start
        while left > 0 {
            guard !probe.isCancelled else { throw .cancelled }
            let wanted = UnsafeMutableRawBufferPointer(rebasing: buffer.prefix(Int(min(left, Int64(buffer.count)))))
            let count = system.read(input, wanted)
            if count < 0 {
                let code = errno
                if code == EINTR { continue }
                throw .source(code)
            }
            guard count > 0 else { throw .changedWhileCopying } // cut
            let piece = UnsafeRawBufferPointer(rebasing: wanted.prefix(count))
            try write(piece, to: output)
            hash.update(bufferPointer: piece)
            left -= Int64(count)
            copied += Int64(count)
            probe.progressed()
            guard !probe.isCancelled else { throw .cancelled }
            progress(Double(copied) / Double(source.byteCount))
            system.step(.copied(copied))
        }
        guard fsync(output) == 0 else { throw target.error(errno) }
        probe.progressed()
        return Self.hex(hash.finalize())
    }

    private func write(_ piece: UnsafeRawBufferPointer, to output: Int32) throws(ImportError) {
        var rest = piece
        while !rest.isEmpty {
            let count = system.write(output, rest)
            if count < 0 {
                let code = errno
                if code == EINTR { continue }
                throw target.error(code)
            }
            guard count > 0 else { throw .libraryNotWritable }
            rest = UnsafeRawBufferPointer(rebasing: rest.dropFirst(count))
        }
    }

    private func syncFolder(_ storedPath: String) throws(ImportError) {
        let descriptor = open(target.path(of: storedPath), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw target.error(errno) }
        defer { close(descriptor) }
        guard fsync(descriptor) == 0 else { throw target.error(errno) }
        probe.progressed()
    }

    /// Looks at the source again: files deleted, added, cut, grown or saved since the first look.
    private func checkUnchanged() throws(ImportError) {
        let now: ImportSource
        do {
            now = try ImportSource(at: source.path, limits: limits, probe: probe)
        } catch .sourceMissing {
            throw .sourceMissing
        } catch .sourceUnreadable {
            throw .sourceUnreadable
        } catch .cancelled {
            throw .cancelled
        } catch {
            throw .changedWhileCopying
        }
        guard now == source else { throw .changedWhileCopying }
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
