import Compression
import Foundation
import zlib

/// Why an archive or an entry was refused. Never holds a name from the archive.
enum ZipError: Error, Equatable, Sendable {
    case unreadable // not a regular file, or the disk gave an error
    case damaged // not a ZIP, cut short, or a structure is broken
    case severalDisks
    case tooManyEntries, directoryTooLarge
    case unpacksTooLarge // what all entries declare together
    case outsideFile // an offset or a length points outside the file, or into the directory
    case unsafeName // absolute, with "..", a backslash or NUL, not UTF-8, or too long
    case sameName // two names that differ at most by case or Unicode normalisation
    case link, encrypted, unsupportedMethod
    case headerMismatch // the entry's own header says something else than the directory
    case entryTooLarge // above the caller's limit
    case moreThanDeclared, lessThanDeclared, wrongChecksum
    case notWritable // the destination
}

/// Reads ZIP archives from strangers. It trusts nothing in the file: opening it checks the whole directory and every
/// entry's own header, or fails with a `ZipError`. Contents are inflated in small pieces and only on request; no
/// declared size reserves memory, and no name from the archive becomes a path. All of it blocks.
///
/// `tick` is called before each entry and each piece. What it throws ends the work: a cancel, for instance.
package final class ZipReader: Sendable {
    package struct Entry: Equatable, Sendable {
        package let name: String // as in the archive; a folder ends with "/"
        package let size: UInt64 // declared; reading fails if the content has another size
        fileprivate let packedSize: UInt64
        fileprivate let isDeflated: Bool
        fileprivate let checksum: UInt32
        fileprivate let dataOffset: UInt64
    }

    /// Longest name of an entry, in bytes. Office's own are below 100.
    static let nameBytes = 1024
    private static let pieceBytes = 65_536

    package let entries: [Entry] // in the order of the directory
    private let indexes: [String: Int]
    private let file: ZipFile

    package init(_ url: URL, limits: LibraryLimits = LibraryLimits(), tick: () throws -> Void = {}) throws {
        file = try ZipFile(url)
        let directory = try Directory(in: file)
        guard directory.count <= UInt64(clamping: limits.zipEntries) else { throw ZipError.tooManyEntries }
        guard directory.size <= UInt64(clamping: limits.zipDirectoryBytes) else { throw ZipError.directoryTooLarge }

        var fields = Fields(try file.bytes(at: directory.offset, count: directory.size))
        var records: [Record] = []
        var indexes: [String: Int] = [:]
        var unpacked: UInt64 = 0
        for index in 0..<Int(clamping: directory.count) {
            try tick()
            let record = try Record(&fields)
            guard indexes.updateValue(index, forKey: Self.key(record.name)) == nil else { throw ZipError.sameName }
            let sum = unpacked.addingReportingOverflow(record.size)
            guard !sum.overflow else { throw ZipError.unpacksTooLarge }
            unpacked = sum.partialValue
            records.append(record)
        }
        guard fields.isAtEnd else { throw ZipError.damaged }
        guard !Self.isTooMuch(unpacked, fileSize: file.size, limits: limits) else { throw ZipError.unpacksTooLarge }

        entries = try records.map { [file] in
            try tick()
            return try $0.entry(in: file, before: directory.offset)
        }
        self.indexes = indexes
    }

    /// The entry with this name. Case and Unicode normalisation do not count, as they cannot differ in an archive.
    func entry(named name: String) -> Entry? {
        indexes[Self.key(name)].map { entries[$0] }
    }

    /// The content of `entry`, at most `limit` bytes.
    package func read(_ entry: Entry, limit: Int64, tick: @escaping () throws -> Void = {}) throws -> Data {
        var content = Data()
        try inflate(entry, limit: limit, tick: tick) { content.append($0) }
        return content
    }

    /// Writes the content of `entry`, at most `limit` bytes, to a new file in `folder`. The caller chooses `name`,
    /// one path component; it is never the entry's. After a failure the file is gone.
    package func extract(_ entry: Entry, to name: String, in folder: URL, limit: Int64,
                 tick: @escaping () throws -> Void = {}) throws -> URL {
        guard LibraryPaths.isInside(name), !name.utf8.contains(UInt8(ascii: "/")) else { throw ZipError.notWritable }
        let folderDescriptor = folder.withUnsafeFileSystemRepresentation { path in
            path.map { open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) } ?? -1
        }
        guard folderDescriptor >= 0 else { throw ZipError.notWritable }
        defer { close(folderDescriptor) }

        try tick()
        let output = openat(folderDescriptor, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw ZipError.notWritable }
        let result = Result {
            try inflate(entry, limit: limit, tick: tick) { try Self.write($0, to: output) }
        }
        let isClosed = close(output) == 0
        do {
            try result.get()
            guard isClosed else { throw ZipError.notWritable }
        } catch {
            unlinkat(folderDescriptor, name, 0)
            throw error
        }
        return folder.appendingPathComponent(name, isDirectory: false)
    }

    // MARK: Checks

    /// Equal for two names that a file system may take for the same. Strings compare by canonical equivalence.
    private static func key(_ name: String) -> String { name.folding(options: .caseInsensitive, locale: nil) }

    private static func isTooMuch(_ unpacked: UInt64, fileSize: UInt64, limits: LibraryLimits) -> Bool {
        if unpacked > UInt64(clamping: limits.unpackedBytes) { return true }
        guard unpacked > UInt64(clamping: limits.unpackedRatioBytes) else { return false }
        let allowed = fileSize.multipliedReportingOverflow(by: UInt64(clamping: limits.unpackedRatio))
        return !allowed.overflow && unpacked > allowed.partialValue
    }

    // MARK: Contents

    /// Hands out the content piece by piece. It stops at the first byte above the declared size, and compares size
    /// and checksum at the end: what was handed out counts only if this returns.
    private func inflate(_ entry: Entry, limit: Int64, tick: @escaping () throws -> Void,
                         to receive: (Data) throws -> Void) throws {
        guard entry.size <= UInt64(clamping: limit) else { throw ZipError.entryTooLarge }
        var offset = entry.dataOffset
        var packedLeft = entry.packedSize
        let readPacked = { [file] (wanted: Int) throws -> Data? in
            try tick()
            let count = min(UInt64(clamping: wanted), packedLeft, UInt64(Self.pieceBytes))
            guard count > 0 else { return nil }
            let bytes = try file.bytes(at: offset, count: count)
            offset += count // stays below the directory's offset, checked at open
            packedLeft -= count
            return Data(bytes)
        }
        let filter = entry.isDeflated
            ? try InputFilter(.decompress, using: .zlib, bufferCapacity: Self.pieceBytes, readingFrom: readPacked) : nil

        var left = entry.size
        var checksum = crc32(0, nil, 0)
        while true {
            try tick()
            // One byte more than is left, to see whether the content goes on.
            let wanted = Int(min(left, UInt64(Self.pieceBytes - 1))) + 1
            let piece: Data?
            do {
                piece = if let filter { try filter.readData(ofLength: wanted) } else { try readPacked(wanted) }
            } catch is FilterError {
                throw ZipError.damaged
            }
            guard let piece, !piece.isEmpty else { break }
            guard UInt64(piece.count) <= left else { throw ZipError.moreThanDeclared }
            left -= UInt64(piece.count)
            checksum = piece.withUnsafeBytes { crc32_z(checksum, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
            try receive(piece)
        }
        guard left == 0 else { throw ZipError.lessThanDeclared }
        guard checksum == UInt(entry.checksum) else { throw ZipError.wrongChecksum }
    }

    private static func write(_ piece: Data, to descriptor: Int32) throws {
        try piece.withUnsafeBytes { bytes in
            var rest = bytes[...]
            while !rest.isEmpty {
                let count = Darwin.write(descriptor, UnsafeRawBufferPointer(rebasing: rest).baseAddress, rest.count)
                if count > 0 {
                    rest = rest.dropFirst(count)
                } else if count == 0 || errno != EINTR {
                    throw ZipError.notWritable
                }
            }
        }
    }
}

// MARK: - Structures of the file

private enum Signature {
    static let localHeader: UInt32 = 0x0403_4B50
    static let record: UInt32 = 0x0201_4B50
    static let end: UInt32 = 0x0605_4B50
    static let end64: UInt32 = 0x0606_4B50
    static let locator64: UInt32 = 0x0706_4B50
}

/// Where the central directory is, from the end record and, if there is one, the ZIP64 end record.
private struct Directory {
    private static let endBytes = 22
    private static let locatorBytes: UInt64 = 20
    private static let end64Bytes: UInt64 = 56

    let count: UInt64
    let size: UInt64
    let offset: UInt64

    init(in file: ZipFile) throws {
        let tail = try file.bytes(at: file.size - min(file.size, UInt64(Self.endBytes + Int(UInt16.max))),
                                  count: min(file.size, UInt64(Self.endBytes + Int(UInt16.max))))
        guard let start = Self.endRecord(in: tail) else { throw ZipError.damaged }
        let endOffset = file.size - UInt64(tail.count - start)

        var fields = Fields(Array(tail[start...]))
        _ = try fields.uint32()
        let disk = try fields.uint16()
        let directoryDisk = try fields.uint16()
        let countHere = try fields.uint16()
        let count = try fields.uint16()
        let size = try fields.uint32()
        let offset = try fields.uint32()

        let end: UInt64 // where the directory must end: other readers find its start by counting back from there
        if let locator = try Self.locator(in: file, before: endOffset) {
            var fields = locator
            let recordDisk = try fields.uint32()
            let recordOffset = try fields.uint64()
            guard recordDisk == 0, try fields.uint32() <= 1 else { throw ZipError.severalDisks }

            let locatorOffset = endOffset - Self.locatorBytes
            guard recordOffset <= locatorOffset, locatorOffset - recordOffset >= Self.end64Bytes else {
                throw ZipError.outsideFile
            }
            fields = Fields(try file.bytes(at: recordOffset, count: Self.end64Bytes))
            guard try fields.uint32() == Signature.end64 else { throw ZipError.damaged }
            // The size of the record counts from after this field.
            guard try fields.uint64() == locatorOffset - recordOffset - 12 else { throw ZipError.damaged }
            _ = try fields.uint32() // versions
            let disk64 = try fields.uint32()
            let directoryDisk64 = try fields.uint32()
            let countHere64 = try fields.uint64()
            self.count = try fields.uint64()
            self.size = try fields.uint64()
            self.offset = try fields.uint64()
            guard disk64 == 0, directoryDisk64 == 0, countHere64 == self.count,
                  disk == 0 || disk == .max, directoryDisk == 0 || directoryDisk == .max
            else { throw ZipError.severalDisks }
            // A field of the short record is either full or says the same.
            guard count == .max || UInt64(count) == self.count, countHere == .max || UInt64(countHere) == self.count,
                  size == .max || UInt64(size) == self.size, offset == .max || UInt64(offset) == self.offset
            else { throw ZipError.damaged }
            end = recordOffset
        } else {
            guard disk == 0, directoryDisk == 0, countHere == count else { throw ZipError.severalDisks }
            self.count = UInt64(count)
            self.size = UInt64(size)
            self.offset = UInt64(offset)
            end = endOffset
        }
        guard self.offset <= end, self.size <= end - self.offset else { throw ZipError.outsideFile }
        guard self.size == end - self.offset else { throw ZipError.damaged }
    }

    /// The last end record whose comment ends exactly with the file.
    private static func endRecord(in tail: [UInt8]) -> Int? {
        guard tail.count >= endBytes else { return nil }
        return stride(from: tail.count - endBytes, through: 0, by: -1).first { start in
            guard tail[start] == 0x50, tail[start + 1] == 0x4B, tail[start + 2] == 5, tail[start + 3] == 6 else {
                return false
            }
            return Int(tail[start + 20]) + Int(tail[start + 21]) * 256 == tail.count - start - endBytes
        }
    }

    /// The fields of the ZIP64 locator after its signature; nil if there is none.
    private static func locator(in file: ZipFile, before endOffset: UInt64) throws -> Fields? {
        guard endOffset >= locatorBytes else { return nil }
        var fields = Fields(try file.bytes(at: endOffset - locatorBytes, count: locatorBytes))
        return try fields.uint32() == Signature.locator64 ? fields : nil
    }
}

/// One record of the central directory, with every check that needs nothing else.
private struct Record {
    private static let localHeaderBytes: UInt64 = 30
    private static let encryption: UInt16 = 1 << 0 | 1 << 6 | 1 << 13 // encrypted, strongly, hidden headers
    private static let sizesFollow: UInt16 = 1 << 3 // the entry's own header may hold zeros

    let name: String
    let size: UInt64
    private let nameBytes: ArraySlice<UInt8>
    private let method: UInt16
    private let checksum: UInt32
    private let packedSize: UInt64
    private let offset: UInt64

    init(_ fields: inout Fields) throws {
        guard try fields.uint32() == Signature.record else { throw ZipError.damaged }
        _ = try fields.uint32() // versions
        let flags = try fields.uint16()
        method = try fields.uint16()
        _ = try fields.uint32() // time
        checksum = try fields.uint32()
        let packedSize = try fields.uint32()
        let size = try fields.uint32()
        let nameCount = Int(try fields.uint16())
        let extraCount = Int(try fields.uint16())
        let commentCount = Int(try fields.uint16())
        let disk = try fields.uint16()
        _ = try fields.uint16() // internal attributes
        let attributes = try fields.uint32()
        let offset = try fields.uint32()
        nameBytes = try fields.take(nameCount)
        let extra = try fields.take(extraCount)
        _ = try fields.take(commentCount)

        name = try Self.checkedName(nameBytes)
        guard flags & Self.encryption == 0 else { throw ZipError.encrypted }
        guard method == 0 || method == 8 else { throw ZipError.unsupportedMethod }
        guard mode_t(attributes >> 16) & S_IFMT != S_IFLNK else { throw ZipError.link }

        // The ZIP64 field holds only the values that are full here, in this order.
        var wide = size == .max || packedSize == .max || offset == .max || disk == .max
            ? try Fields(Array(extra)).zip64Field() : Fields([])
        self.size = size == .max ? try wide.uint64() : UInt64(size)
        self.packedSize = packedSize == .max ? try wide.uint64() : UInt64(packedSize)
        self.offset = offset == .max ? try wide.uint64() : UInt64(offset)
        guard disk == .max ? try wide.uint32() == 0 : disk == 0 else { throw ZipError.severalDisks }
        guard method != 0 || self.size == self.packedSize else { throw ZipError.headerMismatch }
    }

    /// Compares the entry's own header with this record. The content must end before the directory starts.
    func entry(in file: ZipFile, before end: UInt64) throws -> ZipReader.Entry {
        let headerSize = Self.localHeaderBytes + UInt64(nameBytes.count)
        guard offset <= end, headerSize <= end - offset else { throw ZipError.outsideFile }
        var fields = Fields(try file.bytes(at: offset, count: headerSize))
        guard try fields.uint32() == Signature.localHeader else { throw ZipError.headerMismatch }
        _ = try fields.uint16() // version
        let flags = try fields.uint16()
        let method = try fields.uint16()
        _ = try fields.uint32() // time
        let checksum = try fields.uint32()
        let packedSize = try fields.uint32()
        let size = try fields.uint32()
        let nameCount = try fields.uint16()
        let extraSize = UInt64(try fields.uint16())
        guard flags & Self.encryption == 0 else { throw ZipError.encrypted }
        guard method == self.method, Int(nameCount) == nameBytes.count, try fields.take(nameBytes.count) == nameBytes
        else { throw ZipError.headerMismatch }

        let extraOffset = offset + headerSize // at most `end`, checked above
        guard extraSize <= end - extraOffset, self.packedSize <= end - extraOffset - extraSize else {
            throw ZipError.outsideFile
        }
        var wide = size == .max || packedSize == .max
            ? try Fields(try file.bytes(at: extraOffset, count: extraSize)).zip64Field() : Fields([])
        let localSize = size == .max ? try wide.uint64() : UInt64(size)
        let localPackedSize = packedSize == .max ? try wide.uint64() : UInt64(packedSize)
        let mayBeZero = flags & Self.sizesFollow != 0
        guard localSize == self.size || mayBeZero && localSize == 0,
              localPackedSize == self.packedSize || mayBeZero && localPackedSize == 0,
              checksum == self.checksum || mayBeZero && checksum == 0
        else { throw ZipError.headerMismatch }
        return ZipReader.Entry(name: name, size: self.size, packedSize: self.packedSize, isDeflated: method == 8,
                               checksum: self.checksum, dataOffset: extraOffset + extraSize)
    }

    /// Looks at bytes, not at `Character`s: a "/" followed by a combining mark is not a "/" as a `Character`.
    private static func checkedName(_ bytes: ArraySlice<UInt8>) throws -> String {
        let name = String(decoding: bytes, as: UTF8.self)
        let isFolder = bytes.last == UInt8(ascii: "/")
        guard bytes.count <= ZipReader.nameBytes, name.utf8.elementsEqual(bytes), !bytes.contains(UInt8(ascii: "\\")),
              LibraryPaths.isInside(isFolder ? String(decoding: bytes.dropLast(), as: UTF8.self) : name)
        else { throw ZipError.unsafeName }
        return name
    }
}

/// Little-endian numbers from bytes, in order. Reading past the end throws.
private struct Fields {
    private let bytes: [UInt8]
    private var position = 0 // never above bytes.count

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    var isAtEnd: Bool { position == bytes.count }

    mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0, count <= bytes.count - position else { throw ZipError.damaged }
        defer { position += count }
        return bytes[position..<position + count]
    }

    mutating func uint16() throws -> UInt16 { try number() }
    mutating func uint32() throws -> UInt32 { try number() }
    mutating func uint64() throws -> UInt64 { try number() }

    private mutating func number<Number: FixedWidthInteger & UnsignedInteger>() throws -> Number {
        try take(MemoryLayout<Number>.size).reversed().reduce(0) { $0 << 8 | Number($1) }
    }

    /// Of a list of extra fields, the content of the ZIP64 one. There must be exactly one.
    func zip64Field() throws -> Fields {
        var list = self
        var found: Fields?
        while !list.isAtEnd {
            let id = try list.uint16()
            let content = try list.take(Int(try list.uint16()))
            guard id == 1 else { continue }
            guard found == nil else { throw ZipError.damaged }
            found = Fields(Array(content))
        }
        guard let found else { throw ZipError.damaged }
        return found
    }
}

/// The open archive. Read with `pread`, not mapped: a mapped file on a failing disk can crash the process.
private final class ZipFile: Sendable {
    let size: UInt64
    private let descriptor: Int32

    init(_ url: URL) throws {
        // Without O_NONBLOCK, opening a FIFO would wait for a writer.
        let descriptor = url.withUnsafeFileSystemRepresentation { path in
            path.map { open($0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC) } ?? -1
        }
        guard descriptor >= 0 else { throw ZipError.unreadable }
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG else {
            close(descriptor)
            throw ZipError.unreadable
        }
        self.descriptor = descriptor
        size = UInt64(clamping: status.st_size)
    }

    deinit { close(descriptor) }

    /// Exactly `count` bytes. Memory is reserved only for bytes that are in the file.
    func bytes(at offset: UInt64, count: UInt64) throws -> [UInt8] {
        guard offset <= size, count <= size - offset, let count = Int(exactly: count), let start = off_t(exactly: offset)
        else { throw ZipError.outsideFile }
        return try [UInt8](unsafeUninitializedCapacity: count) { buffer, filled in
            while filled < count {
                let rest = UnsafeMutableRawBufferPointer(rebasing: UnsafeMutableRawBufferPointer(buffer)[filled..<count])
                let got = pread(descriptor, rest.baseAddress, rest.count, start + off_t(filled))
                if got > 0 {
                    filled += got
                } else if got == 0 {
                    throw ZipError.damaged // shorter than when it was opened
                } else if errno != EINTR {
                    throw ZipError.unreadable
                }
            }
        }
    }
}
