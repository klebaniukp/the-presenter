import Darwin
import Foundation
import os

/// The folder of an open library. The only place that moves or deletes entries.
///
/// What is on disk is input: it may be damaged, or made by someone else. Every name used to move or delete is made
/// here, from an id or a number, and counts from an open descriptor of `items`, `staging` or an entry's folder. These
/// were opened without following a link, so no link on disk can lead a deletion out of the library.
///
/// All of it blocks. Only the short calls (one rename, one record) are for the library's own queue.
final class LibraryStore: Sendable {
    /// What `recover` found.
    struct Content: Sendable {
        var records: [LibraryRecord] = []
        var problems: [String] = [] // names in `items` that are not a usable entry
    }

    let paths: LibraryPaths // the root has no link in it
    // Open for as long as anyone holds the store: a late clean-up must never use a number that was given to another file.
    private let items: Descriptor
    private let staging: Descriptor
    private let lock: OSAllocatedUnfairLock<Descriptor?>

    private static let version = 1
    private static let recordBytes: Int64 = 16_000_000 // far above any real record

    // MARK: Opening

    /// Takes the lock, and makes what is missing. `root` itself may be reached through a link, nothing in it may be one.
    init(root: URL) throws(LibraryError) {
        // If this fails, the calls below say why.
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        guard let real = realpath(root.path(percentEncoded: false), nil) else { throw .notWritable }
        defer { free(real) }
        paths = LibraryPaths(root: URL(filePath: String(cString: real), directoryHint: .isDirectory))
        let folder = try Self.opened(String(cString: real), O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY)

        // The kernel drops the lock when the last descriptor of the file is closed, which the end of the process does,
        // however it ends. So there is no stale lock, and the file is never deleted.
        let lock = try Self.opened(LibraryPaths.lockName, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK, in: folder)
        guard lock.info.map({ $0.st_mode & S_IFMT == S_IFREG }) == true else { throw .damaged }
        guard flock(lock.number, LOCK_EX | LOCK_NB) == 0 else { throw errno == EWOULDBLOCK ? .inUse : .notWritable }
        self.lock = OSAllocatedUnfairLock(initialState: lock)

        let isNew = try Self.checkVersion(in: folder)
        staging = try Self.subfolder(LibraryPaths.stagingName, of: folder)
        items = try Self.subfolder(LibraryPaths.itemsName, of: folder)
        if isNew { try Self.writeVersion(in: folder, through: staging) }
    }

    /// True if there is no `library.json` yet.
    private static func checkVersion(in folder: Descriptor) throws(LibraryError) -> Bool {
        struct Manifest: Decodable { let version: Int }
        let file: Descriptor
        do {
            file = try Descriptor(LibraryPaths.manifestName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK, in: folder)
        } catch {
            guard error.code == .ENOENT else { throw openError(error) }
            return true
        }
        guard let data = file.contents(limit: recordBytes),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data), manifest.version >= 1
        else { throw .damaged }
        guard manifest.version <= version else { throw .newerVersion(manifest.version) }
        return false
    }

    /// Written in `staging`, so that a crash leaves nothing that is not cleaned up.
    private static func writeVersion(in folder: Descriptor, through staging: Descriptor) throws(LibraryError) {
        let name = UUID().uuidString
        let file = try opened(name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, in: staging)
        let data = Data("{\"version\":\(version)}\n".utf8)
        guard data.withUnsafeBytes({ write(file.number, $0.baseAddress, $0.count) }) == data.count, fsync(file.number) == 0,
              renameatx_np(staging.number, name, folder.number, LibraryPaths.manifestName, UInt32(RENAME_EXCL)) == 0,
              fsync(folder.number) == 0
        else { throw .notWritable }
    }

    private static func subfolder(_ name: String, of folder: Descriptor) throws(LibraryError) -> Descriptor {
        guard mkdirat(folder.number, name, 0o700) == 0 || errno == EEXIST else { throw .notWritable }
        return try opened(name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW, in: folder)
    }

    private static func opened(_ path: String, _ flags: Int32, in folder: Descriptor? = nil) throws(LibraryError) -> Descriptor {
        do { return try Descriptor(path, flags, in: folder) } catch { throw openError(error) }
    }

    /// A link, or a file where a folder should be, and the reverse: not a library of ours.
    private static func openError(_ error: POSIXError) -> LibraryError {
        switch error.code {
        case .ELOOP, .ENOTDIR, .EISDIR, .ENXIO, .EOPNOTSUPP: .damaged
        default: .notWritable
        }
    }

    /// Nothing is written to a record from here on: another process may have the library.
    ///
    /// Unlocked, not only closed: a program that is being started has a copy of every descriptor for a moment, and the
    /// lock would last as long as the copy.
    func release() {
        lock.withLock {
            if let held = $0, flock(held.number, LOCK_UN) != 0 {
                LibraryLog.logger.error("library not unlocked: error \(errno)")
            }
            $0 = nil
        }
    }

    // MARK: Recovery

    /// Brings the library back to a consistent state after any end of the last run. Call once, before anything is staged.
    func recover(limits: LibraryLimits) throws(LibraryError) -> Content {
        guard let staged = names(in: paths.stagingFolder), let found = names(in: paths.itemsFolder) else { throw .damaged }
        for work in staged.compactMap({ Self.uuid(named: $0) }) { discard(work) }

        var content = Content()
        for name in found where !name.utf8.starts(with: ".".utf8) {
            guard let id = Self.uuid(named: name).map({ LibraryID($0) }), let folder = folder(of: id),
                  var record = record(of: id, in: folder) else {
                content.problems.append(name)
                continue
            }
            let before = record
            if record.hasAssetFolder, !hasAssets(of: record, in: folder) {
                // Deleted by hand, or not on the disk yet at a power cut.
                record.assets = record.assets?.emptied
                record.processing = .waiting
            }
            // The check never ended, twice: it may be what ended the app. Only the operator starts it again.
            if record.processing == .waiting, record.attempts >= limits.attempts {
                record.report = PreflightReport(issues: [.checkCrashed], isComplete: false)
                record.processing = .done
            }
            if record != before {
                do { try save(record) } catch { LibraryLog.logger.error("recovered record not saved: \(id.log, privacy: .public)") }
            }
            deleteLeftovers(of: record, in: folder)
            content.records.append(record)
        }
        let (count, problems) = (content.records.count, content.problems.count)
        LibraryLog.logger.notice("library opened: \(count) entries, \(problems) not readable")
        return content
    }

    /// Nil if it cannot be used. No link is followed, and nothing is changed.
    private func record(of id: LibraryID, in folder: Descriptor) -> LibraryRecord? {
        guard let file = try? Descriptor(LibraryPaths.recordName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK, in: folder),
              let data = file.contents(limit: Self.recordBytes), let record = try? LibraryRecord.decode(data), record.id == id,
              // The name we gave it. Another one could be our own record, or an asset folder that is deleted later.
              record.content == LibraryPaths.deckName(id, fileExtension: (record.content as NSString).pathExtension),
              let type = type(of: record.content, in: folder), type == S_IFREG || type == S_IFDIR
        else { return nil }
        return record
    }

    private func hasAssets(of record: LibraryRecord, in folder: Descriptor) -> Bool {
        guard let assets = record.assets,
              let made = try? Descriptor(LibraryPaths.assetsName(generation: assets.generation),
                                         O_RDONLY | O_DIRECTORY | O_NOFOLLOW, in: folder) else { return false }
        return (assets.safe != .folder || type(of: LibraryPaths.safeName, in: made) == S_IFDIR)
            && (assets.thumbnailCount == 0 || type(of: LibraryPaths.thumbnailsName, in: made) == S_IFDIR)
    }

    /// Asset folders that the record does not name, and halves of records. At open only: no player of this run can be
    /// reading them yet, and the lock keeps other runs away.
    private func deleteLeftovers(of record: LibraryRecord, in folder: Descriptor) {
        let kept = record.hasAssetFolder ? record.assets?.generation : nil
        for name in names(in: paths.itemFolder(record.id)) ?? [] {
            if let generation = Self.generation(named: name), generation != kept {
                remove(LibraryPaths.assetsName(generation: generation), in: folder)
            } else if let half = Self.uuid(named: name, after: LibraryPaths.recordName + ".") {
                // Not recursive: `LibraryRecord.write` makes a file.
                if unlinkat(folder.number, "\(LibraryPaths.recordName).\(half.uuidString)", 0) != 0 {
                    LibraryLog.logger.error("half a record not removed: error \(errno)")
                }
            }
        }
    }

    // MARK: Entries

    func save(_ record: LibraryRecord) throws {
        guard lock.withLock({ $0 != nil }) else { throw LibraryError.inUse }
        guard folder(of: record.id) != nil else { throw LibraryError.damaged } // gone, or a link now
        try record.write(in: paths.itemFolder(record.id))
    }

    /// Makes the finished folder `work` the entry `id`, in one step.
    func commit(_ work: UUID, as id: LibraryID) throws {
        try check(renameatx_np(staging.number, work.uuidString, items.number, id.rawValue.uuidString, UInt32(RENAME_EXCL)))
    }

    /// So that commits survive a power cut.
    func syncItems() {
        if fsync(items.number) != 0 { LibraryLog.logger.error("items folder not synced: error \(errno)") }
    }

    /// Takes the entry out of the library, in one step. The result is to be discarded; nil if the folder is gone already.
    func evict(_ id: LibraryID) throws -> UUID? {
        let work = UUID()
        if renameatx_np(items.number, id.rawValue.uuidString, staging.number, work.uuidString, UInt32(RENAME_EXCL)) == 0 {
            return work
        }
        guard errno == ENOENT else { throw POSIXError.last }
        return nil
    }

    /// Makes the folder `work` the assets `generation` of the entry.
    func publish(_ work: UUID, for id: LibraryID, generation: Int) throws {
        guard let folder = folder(of: id) else { throw LibraryError.damaged }
        try check(renameatx_np(staging.number, work.uuidString,
                               folder.number, LibraryPaths.assetsName(generation: generation), UInt32(RENAME_EXCL)))
    }

    /// Takes back `publish`, when the record could not be written.
    func unpublish(_ work: UUID, for id: LibraryID, generation: Int) throws {
        guard let folder = folder(of: id) else { throw LibraryError.damaged }
        try check(renameatx_np(folder.number, LibraryPaths.assetsName(generation: generation),
                               staging.number, work.uuidString, UInt32(RENAME_EXCL)))
    }

    /// Whether the copy is files and folders only. A link in it was not put there by an import, and is not followed.
    func isContentPlain(_ record: LibraryRecord) -> Bool {
        guard let folder = folder(of: record.id) else { return false }
        switch type(of: record.content, in: folder) {
        case S_IFREG?: return true
        case S_IFDIR?:
            let content = paths.itemFolder(record.id).appendingPathComponent(record.content, isDirectory: true)
            return (try? forEachFile(in: content) { _ in }) != nil
        default: return false
        }
    }

    // MARK: Staging

    func stagingFolder(_ work: UUID) -> URL {
        paths.stagingFolder.appendingPathComponent(work.uuidString, isDirectory: true)
    }

    func makeStagingFolder(_ work: UUID) throws { try check(mkdirat(staging.number, work.uuidString, 0o700)) }

    /// Puts all of it on the disk, before a record names it.
    func syncStagingFolder(_ work: UUID) throws {
        let folder = stagingFolder(work)
        try forEachFile(in: folder) { try Self.sync($0) }
        try Self.sync(folder)
    }

    /// Deletes a staging folder; nothing happens if it is not there.
    func discard(_ work: UUID) { remove(work.uuidString, in: staging) }

    // MARK: Helpers

    /// Deletes `name` with all that is in it. A link is deleted itself, never followed, and other disks are not entered
    /// (`removefile` does neither unless told to).
    private func remove(_ name: String, in folder: Descriptor) {
        guard removefileat(folder.number, name, nil, removefile_flags_t(REMOVEFILE_RECURSIVE)) != 0 else { return }
        let code = errno
        if code != ENOENT { LibraryLog.logger.error("leftover not removed: error \(code)") }
    }

    /// The folder of an entry; nil if it is not there or is a link.
    private func folder(of id: LibraryID) -> Descriptor? {
        try? Descriptor(id.rawValue.uuidString, O_RDONLY | O_DIRECTORY | O_NOFOLLOW, in: items)
    }

    /// The `S_IFMT` part of the mode, of a link itself.
    private func type(of name: String, in folder: Descriptor) -> mode_t? {
        var info = stat()
        return fstatat(folder.number, name, &info, AT_SYMLINK_NOFOLLOW) == 0 ? info.st_mode & S_IFMT : nil
    }

    private func names(in folder: URL) -> [String]? {
        try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
    }

    /// Everything under `folder`, at any depth. Throws at the first thing that is neither a file nor a folder.
    private func forEachFile(in folder: URL, _ body: (URL) throws -> Void) throws {
        var failure: (any Error)?
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys), errorHandler: {
            failure = $1
            return false
        }) else { throw LibraryError.damaged }
        for case let file as URL in files {
            let values = try file.resourceValues(forKeys: keys)
            guard values.isSymbolicLink != true, values.isRegularFile == true || values.isDirectory == true
            else { throw LibraryError.damaged }
            try body(file)
        }
        if let failure { throw failure }
    }

    private static func sync(_ file: URL) throws {
        let file = try Descriptor(file.path(percentEncoded: false), O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fsync(file.number) == 0 else { throw POSIXError.last }
    }

    private func check(_ result: Int32) throws { if result != 0 { throw POSIXError.last } }

    /// The id in a name, only if the name is exactly how we write it.
    private static func uuid(named name: String, after prefix: String = "") -> UUID? {
        guard name.hasPrefix(prefix), let id = UUID(uuidString: String(name.dropFirst(prefix.count))),
              prefix + id.uuidString == name else { return nil }
        return id
    }

    private static func generation(named name: String) -> Int? {
        guard let number = name.split(separator: "-").last.flatMap({ Int($0) }),
              LibraryPaths.assetsName(generation: number) == name else { return nil }
        return number
    }
}

/// An open file, closed with the last reference.
private final class Descriptor: Sendable {
    let number: Int32

    /// `path` counts from `folder` if there is one. A file made has mode 0600.
    init(_ path: String, _ flags: Int32, in folder: Descriptor? = nil) throws(POSIXError) {
        let opened = openat(folder?.number ?? AT_FDCWD, path, flags | O_CLOEXEC, 0o600)
        guard opened >= 0 else { throw .last }
        number = opened
    }

    deinit { close(number) }

    var info: stat? {
        var info = stat()
        return fstat(number, &info) == 0 ? info : nil
    }

    /// Nil if it is not a regular file, is larger than `limit` or cannot be read.
    func contents(limit: Int64) -> Data? {
        guard let info, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit else { return nil }
        let handle = FileHandle(fileDescriptor: number, closeOnDealloc: false)
        return try? handle.read(upToCount: Int(limit)) ?? Data()
    }
}

extension POSIXError {
    fileprivate static var last: Self { Self(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}

extension LibraryRecord {
    /// Whether the assets are in a folder of their own, not only a mark that the content is its own safe-mode copy.
    var hasAssetFolder: Bool { assets.map { $0.safe == .folder || $0.thumbnailCount > 0 } ?? false }
}

extension LibraryRecord.Assets {
    /// Without anything to show. The generation stays, so that its number is never used again: an item of a saved show
    /// may still name that folder.
    var emptied: Self { Self(generation: generation, safe: .none, safeSlideCount: 0, thumbnailCount: 0) }
}

extension LibraryID {
    var log: String { rawValue.uuidString }
}

/// The issues that only the library reports.
extension PreflightIssue {
    static let checkCrashed = PreflightIssue(
        id: "check.crashed", severity: .red,
        text: "Checking this file stopped the app twice. Do not use it without a test.", slides: [])
    /// In place of `assets.missing`, which would be untrue. A note: the item is as safe as before.
    static let assetsKept = PreflightIssue(
        id: "assets.kept", severity: .note,
        text: "No new safe-mode copy could be made, so the earlier one is still used. "
            + "If the disk is nearly full, make room and check again.", slides: [])
}
