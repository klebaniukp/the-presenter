import Darwin
import Foundation
import ImageIO
import PresenterCore
import UniformTypeIdentifiers

/// Looks at what the operator chose, before anything is copied. No link is followed, except in the way to the parent
/// folder: the source may come from a stranger's stick.
struct SourceInspector: Sendable {
    let libraryRoot: URL
    var limits = LibraryLimits()
    var abandoned = AbandonedWork.shared

    func inspect(_ url: URL) async throws(ImportError) -> ImportSource {
        try await runImportStep(stall: limits.copyStallSeconds, abandoned: abandoned) { [self] probe in
            let path = try Self.resolved(url)
            probe.progressed()
            guard try !isInsideLibrary(path) else { throw ImportError.insideLibrary }
            return try ImportSource(at: path, limits: limits, probe: probe)
        }
    }

    /// The path with the links in its parent folder followed. The last part is kept as it is, to be refused if a link.
    private static func resolved(_ url: URL) throws(ImportError) -> String {
        guard url.isFileURL else { throw .unsupportedType(advice: nil) }
        let url = url.absoluteURL
        let name = url.lastPathComponent
        let parent = url.deletingLastPathComponent().path(percentEncoded: false)
        // A NUL would cut the path short in the calls below, "." and ".." name another folder.
        guard !parent.utf8.contains(0), LibraryPaths.isInside(name) else { throw .unsupportedType(advice: nil) }
        guard let real = realpath(parent, nil) else {
            let code = errno
            throw code == ELOOP ? .sourceUnreadable : .source(code)
        }
        defer { free(real) }
        let folder = String(cString: real)
        return folder == "/" ? "/" + name : folder + "/" + name
    }

    /// Whether `path` is the library or in it. Compares files, not names: a disk may ignore case, and one folder can
    /// have several paths.
    private func isInsideLibrary(_ path: String) throws(ImportError) -> Bool {
        var root = stat()
        guard stat(libraryRoot.path(percentEncoded: false), &root) == 0 else { throw .libraryNotWritable }
        var path = path
        while true {
            var info = stat()
            if lstat(path, &info) == 0, info.st_dev == root.st_dev, info.st_ino == root.st_ino { return true }
            guard let slash = path.utf8.lastIndex(of: UInt8(ascii: "/")), slash > path.startIndex else { return false }
            path = String(path[..<slash])
        }
    }
}

/// A source that may be imported: what to copy, and how it looked at that moment.
struct ImportSource: Equatable, Sendable {
    struct File: Equatable, Sendable {
        let path: String // inside the source; empty if the source is the file
        let storedPath: String // inside the copied folder; empty if the copy is one file
        let byteCount: Int64
        let modified: FileTime
    }

    struct FileTime: Equatable, Sendable {
        let seconds: Int
        let nanoseconds: Int

        init(_ info: stat) {
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
        }
    }

    let path: String // no link in it when it was looked at
    let kind: ItemKind
    /// Of the copy; nil for images, which are always stored as a folder, also a single one: safe mode plays a folder.
    let fileExtension: String?
    let isStoredAsFolder: Bool
    /// The folders inside a Keynote package, each after the one it is in.
    let folders: [String]
    let files: [File] // in stored order
    let byteCount: Int64

    func path(of file: File) -> String { file.path.isEmpty ? path : path + "/" + file.path }

    /// Blocks. `path` must have no link in its parent folders.
    init(at path: String, limits: LibraryLimits, probe: BlockingProbe) throws(ImportError) {
        self.path = path
        var info = stat()
        guard lstat(path, &info) == 0 else { throw .source(errno) }
        probe.progressed()
        let ext = (path as NSString).pathExtension.lowercased()
        switch info.st_mode & S_IFMT {
        case S_IFLNK:
            throw .isLink
        case S_IFREG:
            guard !Self.isAlias(path) else { throw .isLink }
            kind = try Self.kind(ofExtension: ext)
            guard info.st_size >= 0 else { throw .sourceUnreadable }
            let limit = Self.byteLimit(of: kind, limits)
            guard info.st_size <= limit else { throw .tooLarge(limit: limit) }
            isStoredAsFolder = kind == .images
            fileExtension = kind == .images ? nil : ext
            folders = []
            files = [File(path: "", storedPath: kind == .images ? LibraryPaths.slideName(1, fileExtension: ext) : "",
                          byteCount: info.st_size, modified: FileTime(info))]
            byteCount = info.st_size
        case S_IFDIR:
            isStoredAsFolder = true
            if ext == "key" {
                kind = .keynote
                fileExtension = ext
                (folders, files, byteCount) = try Self.package(at: path, limits, probe)
            } else {
                guard !Self.isFileOrPackage(ext) else { throw .unsupportedType(advice: "It is a folder, not a file.") }
                kind = .images
                fileExtension = nil
                folders = []
                (files, byteCount) = try Self.images(in: path, limits, probe)
            }
            guard !files.isEmpty else { throw .nothingToImport }
        default:
            throw .unsupportedType(advice: nil)
        }
    }

    // MARK: Kinds

    /// `ext` in lower case.
    static func kind(ofExtension ext: String) throws(ImportError) -> ItemKind {
        switch ext {
        case "pptx", "ppsx", "pptm", "ppsm", "ppt", "pps": return .powerpoint
        case "key": return .keynote
        case "pdf": return .pdf
        case "wmv", "asf", "mkv", "webm", "flv":
            throw .unsupportedType(advice: "Convert the video to H.264 (MP4).")
        default:
            if isReadableImage(ext) { return .images }
            if isPlain(ext), UTType(filenameExtension: ext)?.conforms(to: .movie) == true { return .video }
            throw .unsupportedType(advice: nil)
        }
    }

    /// As `ImagePageSource` decides.
    private static func isReadableImage(_ ext: String) -> Bool {
        guard isPlain(ext), let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .image) && readableTypes.contains(type.identifier)
    }

    private static let readableTypes = Set(CGImageSourceCopyTypeIdentifiers() as? [String] ?? [])

    /// Only such an extension is kept in a stored name.
    private static func isPlain(_ ext: String) -> Bool {
        !ext.isEmpty && ext.utf8.allSatisfy {
            (UInt8(ascii: "a")...UInt8(ascii: "z")).contains($0) || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0)
        }
    }

    /// Whether a folder with this extension is not a plain folder of images: a "deck.pdf" that is a folder, an app.
    private static func isFileOrPackage(_ ext: String) -> Bool {
        if (try? kind(ofExtension: ext)) != nil { return true }
        guard isPlain(ext), let type = UTType(filenameExtension: ext, conformingTo: .package) else { return false }
        return !type.isDynamic
    }

    private static func byteLimit(of kind: ItemKind, _ limits: LibraryLimits) -> Int64 {
        switch kind {
        case .powerpoint, .keynote: limits.presentationBytes
        case .pdf, .html: limits.pdfBytes // HTML is refused before
        case .video: limits.videoBytes
        case .images: limits.imageBytes
        }
    }

    // MARK: Folders

    /// The visible images at the top level, numbered in the order the player shows them. Others and links are skipped.
    private static func images(in folder: String, _ limits: LibraryLimits, _ probe: BlockingProbe)
        throws(ImportError) -> ([File], Int64) {
        var found: [(name: String, ext: String, info: stat)] = []
        var visible = 0
        var total: Int64 = 0
        try forEachEntry(of: folder, probe) { name, info throws(ImportError) in
            // Sticks are full of hidden "._" files, so these do not count.
            guard let name, !name.utf8.starts(with: ".".utf8), info.st_flags & UInt32(UF_HIDDEN) == 0 else { return }
            visible += 1
            guard visible <= limits.folderFiles else { throw .tooManyFiles }
            let ext = (name as NSString).pathExtension.lowercased()
            guard info.st_mode & S_IFMT == S_IFREG, isReadableImage(ext), !isAlias(folder + "/" + name) else { return }
            guard info.st_size <= limits.imageBytes else { throw .tooLarge(limit: limits.imageBytes) }
            try add(info, to: &total, limit: limits.imageFolderBytes)
            found.append((name, ext, info))
        }
        found.sort {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.name < $1.name : order == .orderedAscending
        }
        let files = found.enumerated().map { index, image in
            File(path: image.name, storedPath: LibraryPaths.slideName(index + 1, fileExtension: image.ext),
                 byteCount: image.info.st_size, modified: FileTime(image.info))
        }
        return (files, total)
    }

    /// Everything in a Keynote package. A link anywhere refuses it all.
    private static func package(at root: String, _ limits: LibraryLimits, _ probe: BlockingProbe)
        throws(ImportError) -> ([String], [File], Int64) {
        var folders: [String] = []
        var files: [File] = []
        var total: Int64 = 0
        var waiting = [(path: "", depth: 0)]
        while let folder = waiting.popLast() {
            let folderPath = folder.path.isEmpty ? root : root + "/" + folder.path
            try forEachEntry(of: folderPath, probe) { name, info throws(ImportError) in
                guard let name else { throw .sourceUnreadable }
                guard folders.count + files.count < limits.folderFiles, folder.depth < limits.packageDepth
                else { throw .tooManyFiles }
                let path = folder.path.isEmpty ? name : folder.path + "/" + name
                switch info.st_mode & S_IFMT {
                case S_IFLNK:
                    throw .isLink
                case S_IFDIR:
                    folders.append(path)
                    waiting.append((path, folder.depth + 1))
                case S_IFREG:
                    guard !isAlias(root + "/" + path) else { throw .isLink }
                    try add(info, to: &total, limit: limits.presentationBytes)
                    files.append(File(path: path, storedPath: path, byteCount: info.st_size, modified: FileTime(info)))
                default:
                    throw .unsupportedType(advice: nil)
                }
            }
        }
        // By bytes, so that the checksum does not depend on the disk or the language. A folder sorts before its content.
        folders.sort { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        files.sort { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
        return (folders, files, total)
    }

    /// `total` never passes twice the limit, so it cannot overflow.
    private static func add(_ info: stat, to total: inout Int64, limit: Int64) throws(ImportError) {
        guard info.st_size >= 0 else { throw .sourceUnreadable }
        guard info.st_size <= limit else { throw .tooLarge(limit: limit) }
        total += info.st_size
        guard total <= limit else { throw .tooLarge(limit: limit) }
    }

    /// Calls `body` for each entry, in no order; the name is nil if it is not UTF-8. Links are reported, not followed.
    private static func forEachEntry(of folder: String, _ probe: BlockingProbe,
                                     _ body: (String?, stat) throws(ImportError) -> Void) throws(ImportError) {
        let descriptor = open(folder, O_RDONLY | O_NONBLOCK | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard descriptor >= 0 else { throw .source(errno) }
        guard let stream = fdopendir(descriptor) else {
            let code = errno
            close(descriptor)
            throw .source(code)
        }
        defer { closedir(stream) }
        while true {
            guard !probe.isCancelled else { throw .cancelled }
            errno = 0
            guard let entry = readdir(stream) else {
                let code = errno
                guard code == 0 else { throw .source(code) }
                return
            }
            // Not through `d_name`: that reads 1024 bytes, and the entry may be shorter than that.
            guard let start = MemoryLayout<dirent>.offset(of: \.d_name) else { throw .sourceUnreadable }
            let bytes = Array(UnsafeRawBufferPointer(start: UnsafeRawPointer(entry) + start,
                                                     count: Int(entry.pointee.d_namlen)))
            guard bytes != Array(".".utf8), bytes != Array("..".utf8) else { continue }
            var info = stat()
            let isKnown = (bytes + [0]).withUnsafeBytes { raw in
                raw.bindMemory(to: CChar.self).baseAddress.map { fstatat(descriptor, $0, &info, AT_SYMLINK_NOFOLLOW) } == 0
            }
            guard isKnown else { throw .source(errno) }
            probe.progressed()
            let name = String(decoding: bytes, as: UTF8.self)
            let isUsable = name.utf8.elementsEqual(bytes) && LibraryPaths.isInside(name)
            try body(isUsable ? name : nil, info)
        }
    }

    /// A Finder alias: a regular file with a mark in its Finder information.
    private static func isAlias(_ path: String) -> Bool {
        var info = [UInt8](repeating: 0, count: 32)
        guard getxattr(path, "com.apple.FinderInfo", &info, info.count, 0, XATTR_NOFOLLOW) >= 10 else { return false }
        return info[8] & 0x80 != 0 // kIsAlias, in the big-endian flags at offset 8
    }
}

extension ImportError {
    /// For an `errno` from reading the source.
    static func source(_ code: Int32) -> ImportError {
        switch code {
        case ENOENT, ENOTDIR, ENXIO, ENODEV, ESTALE: .sourceMissing
        case ELOOP: .isLink
        default: .sourceUnreadable
        }
    }
}

/// `runBlocking` with the errors of an import.
func runImportStep<Value: Sendable>(
    stall: TimeInterval, abandoned: AbandonedWork, _ work: @escaping @Sendable (BlockingProbe) throws -> Value
) async throws(ImportError) -> Value {
    do {
        return try await runBlocking(stall: stall, abandoned: abandoned, work)
    } catch let error as ImportError {
        throw error
    } catch is CancellationError {
        throw .cancelled
    } catch is BlockingError {
        throw .sourceStalled
    } catch {
        throw .sourceUnreadable
    }
}
