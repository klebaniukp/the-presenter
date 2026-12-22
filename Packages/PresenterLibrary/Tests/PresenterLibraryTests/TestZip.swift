import Compression
import Foundation
import zlib

/// Writes ZIP archives for tests. Fields left nil are written correctly; a value falsifies them.
struct TestZip {
    struct Entry {
        var name: Data
        var packed: Data
        var method: UInt16
        var checksum: UInt32
        var size: UInt64
        var packedSize: UInt64
        var flags: UInt16 = 1 << 11 // the name is UTF-8
        var attributes: UInt32 = 0
        var disk: UInt16 = 0
        var extra = Data()
        var comment = Data()
        var isZip64 = false // sizes and offset in the ZIP64 field, the short fields full
        var offset: UInt64? // in the directory; nil: where the entry is

        // The entry's own header; nil: as in the directory.
        var localName: Data?
        var localMethod: UInt16?
        var localFlags: UInt16?
        var localChecksum: UInt32?
        var localSize: UInt64?
        var localExtraSize: UInt16?

        init(_ name: String, _ content: Data, isDeflated: Bool = true) {
            self.init(Data(name.utf8), content, isDeflated: isDeflated)
        }

        init(_ name: Data, _ content: Data, isDeflated: Bool = true) {
            self.name = name
            packed = isDeflated ? deflated(content) : content
            method = isDeflated ? 8 : 0
            checksum = checksumOf(content)
            size = UInt64(content.count)
            packedSize = UInt64(packed.count)
        }

        fileprivate func local() -> Data {
            let size = localSize ?? size
            var data = Data()
            data.add(UInt32(0x0403_4B50))
            data.add(UInt16(isZip64 ? 45 : 20))
            data.add(localFlags ?? flags)
            data.add(localMethod ?? method)
            data.add(UInt32(0x5A21_6000)) // time
            data.add(localChecksum ?? checksum)
            data.add(isZip64 ? .max : UInt32(truncatingIfNeeded: packedSize))
            data.add(isZip64 ? .max : UInt32(truncatingIfNeeded: size))
            let extra = isZip64 ? zip64Extra([size, packedSize]) : Data()
            data.add(UInt16((localName ?? name).count))
            data.add(localExtraSize ?? UInt16(extra.count))
            return data + (localName ?? name) + extra + packed
        }

        fileprivate func record(at position: UInt64) -> Data {
            let offset = offset ?? position
            let isFar = isZip64 || offset >= UInt64(UInt32.max)
            var data = Data()
            data.add(UInt32(0x0201_4B50))
            data.add(UInt16(0x031E)) // made on Unix
            data.add(UInt16(isZip64 ? 45 : 20))
            data.add(flags)
            data.add(method)
            data.add(UInt32(0x5A21_6000))
            data.add(checksum)
            data.add(isZip64 ? .max : UInt32(truncatingIfNeeded: packedSize))
            data.add(isZip64 ? .max : UInt32(truncatingIfNeeded: size))
            let extra = extra + (isFar ? zip64Extra(isZip64 ? [size, packedSize, offset] : [offset]) : Data())
            data.add(UInt16(name.count))
            data.add(UInt16(extra.count))
            data.add(UInt16(comment.count))
            data.add(disk)
            data.add(UInt16(0))
            data.add(attributes)
            data.add(isFar ? .max : UInt32(offset))
            return data + name + extra + comment
        }
    }

    /// The end record, ZIP64 or not; nil: the right value.
    struct End {
        var disk: UInt32 = 0
        var directoryDisk: UInt32 = 0
        var countHere: UInt64?
        var count: UInt64?
        var size: UInt64?
        var offset: UInt64?
        var comment = Data()
        var isZip64 = false
        var recordOffset: UInt64? // of the ZIP64 record, in its locator
        var recordSize: UInt64 = 44
        var disks: UInt32 = 1
    }

    var entries: [Entry]
    var end = End()
    var origin: UInt64 = 0 // where in the file the archive starts; all offsets count from the start of the file

    init(_ entries: [Entry]) { self.entries = entries }

    /// The archive, without the `origin` bytes before it.
    var data: Data { let parts = parts; return parts.contents + parts.directory + parts.end }

    var parts: (contents: Data, directory: Data, end: Data) {
        var contents = Data()
        var directory = Data()
        for entry in entries {
            directory += entry.record(at: origin + UInt64(contents.count))
            contents += entry.local()
        }
        let offset = end.offset ?? origin + UInt64(contents.count)
        let size = end.size ?? UInt64(directory.count)
        let count = end.count ?? UInt64(entries.count)
        let countHere = end.countHere ?? count

        var tail = Data()
        if end.isZip64 {
            tail.add(UInt32(0x0606_4B50))
            tail.add(end.recordSize)
            tail.add(UInt32(45 << 16 | 45))
            tail.add(end.disk)
            tail.add(end.directoryDisk)
            for number in [countHere, count, size, offset] { tail.add(number) }
            tail.add(UInt32(0x0706_4B50))
            tail.add(UInt32(0))
            tail.add(end.recordOffset ?? origin + UInt64(contents.count + directory.count))
            tail.add(end.disks)
        }
        tail.add(UInt32(0x0605_4B50))
        tail.add(end.isZip64 ? 0 : UInt16(end.disk))
        tail.add(end.isZip64 ? 0 : UInt16(end.directoryDisk))
        tail.add(end.isZip64 ? .max : UInt16(countHere))
        tail.add(end.isZip64 ? .max : UInt16(count))
        tail.add(end.isZip64 ? .max : UInt32(size))
        tail.add(end.isZip64 ? .max : UInt32(offset))
        tail.add(UInt16(end.comment.count))
        return (contents, directory, tail + end.comment)
    }
}

/// `count` pieces of `piece` as one deflate stream, without holding the content in memory.
func deflated(_ piece: Data, times count: Int = 1) -> Data {
    var packed = Data()
    do {
        let filter = try OutputFilter(.compress, using: .zlib) { if let data = $0 { packed.append(data) } }
        for _ in 0..<count { try filter.write(piece) }
        try filter.finalize()
    } catch {
        fatalError("deflate failed: \(error)")
    }
    return packed
}

func checksumOf(_ piece: Data, times count: Int = 1) -> UInt32 {
    var checksum = crc32(0, nil, 0)
    for _ in 0..<count {
        // Without bytes the pointer may be nil, which would reset the checksum; that is the right value then too.
        checksum = piece.withUnsafeBytes { crc32_z(checksum, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
    }
    return UInt32(checksum)
}

private func zip64Extra(_ numbers: [UInt64]) -> Data {
    var data = Data()
    data.add(UInt16(1))
    data.add(UInt16(numbers.count * 8))
    for number in numbers { data.add(number) }
    return data
}

private extension Data {
    mutating func add<Number: FixedWidthInteger>(_ number: Number) {
        Swift.withUnsafeBytes(of: number.littleEndian) { append(contentsOf: $0) }
    }
}
