import Foundation
import PresenterCore

/// Why a record is not used. The file is left as it is.
enum LibraryRecordError: Error, Equatable {
    case damaged
    case newerVersion(Int)
    case outsideFolder
}

/// `item.json`, version 1: everything about one entry. New fields are optional within a version.
struct LibraryRecord: Codable, Equatable, Sendable {
    static let currentVersion = 1

    enum Processing: String, Codable, Sendable { case waiting, done, interrupted }

    struct Assets: Codable, Equatable, Sendable {
        var generation: Int
        var safe: SafePlacement
        var safeSlideCount: Int
        var thumbnailCount: Int
    }

    var version = LibraryRecord.currentVersion
    var id: LibraryID
    var title: String
    var kind: ItemKind
    var source: SourceFile
    var content: String // the copy, relative to the item folder
    var byteCount: Int64
    var importedAt: Date
    var pdfNotes: PDFNotesPlacement?
    var slideCount: Int?
    var assets: Assets?
    var report: PreflightReport
    var processing: Processing
    var attempts: Int

    private struct Header: Decodable { let version: Int }

    /// The version is read first, so that a newer record is told apart from a damaged one. Unknown fields are accepted.
    static func decode(_ data: Data) throws(LibraryRecordError) -> LibraryRecord {
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data), header.version >= 1 else { throw .damaged }
        guard header.version <= currentVersion else { throw .newerVersion(header.version) }
        guard let record = try? decoder.decode(LibraryRecord.self, from: data), record.hasSaneCounts else { throw .damaged }
        guard LibraryPaths.isInside(record.content) else { throw .outsideFolder }
        return record
    }

    /// The record of the item folder `folder`, which is named after its id: another id would point the entry's paths
    /// at another folder. No link is followed to see where the content leads; `OwnPlayerFactory` does that.
    static func read(in folder: URL) throws(LibraryRecordError) -> LibraryRecord {
        let file = folder.appendingPathComponent(LibraryPaths.recordName, isDirectory: false)
        guard let data = try? Data(contentsOf: file) else { throw .damaged }
        let record = try decode(data)
        guard folder.lastPathComponent == record.id.rawValue.uuidString else { throw .outsideFolder }
        return record
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    /// Replaces `item.json` in `folder` atomically: written beside it (mode 0600), synced, then renamed over it.
    func write(in folder: URL) throws {
        let data = try encoded()
        let target = folder.appendingPathComponent(LibraryPaths.recordName, isDirectory: false)
        let temporary = folder.appendingPathComponent("\(LibraryPaths.recordName).\(UUID().uuidString)", isDirectory: false)
        let descriptor = open(temporary.path(percentEncoded: false), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Self.lastError() }
        do {
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            guard rename(temporary.path(percentEncoded: false), target.path(percentEncoded: false)) == 0 else {
                throw Self.lastError()
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        // So that the rename survives a power cut. The record is already in place if this fails.
        let directory = open(folder.path(percentEncoded: false), O_RDONLY | O_CLOEXEC)
        if directory >= 0 {
            if fsync(directory) != 0 { LibraryLog.logger.error("record folder not synced: error \(errno)") }
            close(directory)
        }
    }

    /// The entry this record describes. Its paths are relative to the library root.
    var entry: LibraryEntry {
        let folder = LibraryPaths.itemPath(id)
        let libraryPath = "\(folder)/\(content)"
        let safeDirectory: String? = switch assets?.safe {
        case .content?: libraryPath
        case .folder?: assets.map { "\(folder)/\(LibraryPaths.assetsName(generation: $0.generation))/\(LibraryPaths.safeName)" }
        case SafePlacement.none?, nil: nil
        }
        let processing: LibraryEntry.Processing = switch self.processing {
        case .waiting: .waiting
        case .done: .done
        case .interrupted: .interrupted
        }
        return LibraryEntry(
            id: id, title: title, kind: kind, source: source, libraryPath: libraryPath,
            safeMode: safeDirectory.map { SafeModeAssets(directory: $0, slideCount: assets?.safeSlideCount ?? 0) },
            pdfNotes: pdfNotes, report: report, processing: processing, slideCount: slideCount,
            thumbnailCount: assets?.thumbnailCount ?? 0, byteCount: byteCount, importedAt: importedAt)
    }

    /// No count is negative, and none is so large that adding to it could overflow.
    private var hasSaneCounts: Bool {
        let counts = [attempts, slideCount ?? 0, assets?.generation ?? 0, assets?.safeSlideCount ?? 0,
                      assets?.thumbnailCount ?? 0]
        return byteCount >= 0 && counts.allSatisfy { (0...(1 << 53)).contains($0) }
    }

    private static func lastError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
