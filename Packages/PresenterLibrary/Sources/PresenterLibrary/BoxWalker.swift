import Foundation

/// What the layout of a file says about its end.
enum FileStructure: Equatable {
    case whole
    case cut // something is announced that is not there
    case broken // cannot be followed: a part smaller than its own header, or absurdly many parts
    case unknown // not a layout we follow
}

/// A regular file read in small pieces with `pread`. Nothing is mapped, and no number from the file decides how much
/// memory is taken.
final class FileBytes {
    private static let windowBytes = 65_536

    private let descriptor: Int32
    let size: UInt64
    private var window: [UInt8] = []
    private var windowStart: UInt64 = 0

    /// Nil if it cannot be opened or is not a regular file. A FIFO does not block the open.
    init?(_ url: URL) {
        let descriptor = url.withUnsafeFileSystemRepresentation { path in
            path.map { open($0, O_RDONLY | O_NONBLOCK | O_CLOEXEC) } ?? -1
        }
        guard descriptor >= 0 else { return nil }
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_size >= 0 else {
            close(descriptor)
            return nil
        }
        self.descriptor = descriptor
        size = UInt64(status.st_size)
    }

    deinit { close(descriptor) }

    /// Makes `offset` part of the window. False at the end of the file or when it cannot be read.
    private func load(_ offset: UInt64) -> Bool {
        if offset >= windowStart, offset - windowStart < UInt64(window.count) { return true }
        guard offset < size else { return false }
        var buffer = [UInt8](repeating: 0, count: Self.windowBytes)
        let count = buffer.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, $0.count, off_t(offset)) }
        guard count > 0 else { return false }
        buffer.removeLast(buffer.count - count)
        window = buffer
        windowStart = offset
        return true
    }

    func byte(at offset: UInt64) -> UInt8? {
        load(offset) ? window[Int(offset - windowStart)] : nil
    }

    /// Exactly `count` bytes, or nil. For headers of a few bytes.
    func read(at offset: UInt64, count: Int) -> [UInt8]? {
        guard offset <= size, size - offset >= UInt64(count) else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(count)
        for index in 0..<count {
            guard let byte = byte(at: offset + UInt64(index)) else { return nil }
            bytes.append(byte)
        }
        return bytes
    }

    /// The first place from `offset` on that holds `value`.
    func index(of value: UInt8, from offset: UInt64) -> UInt64? {
        var offset = offset
        while load(offset) {
            let start = Int(offset - windowStart)
            if let found = window.withUnsafeBytes({ bytes -> Int? in
                guard let base = bytes.baseAddress, let hit = memchr(base + start, Int32(value), bytes.count - start)
                else { return nil }
                return base.distance(to: UnsafeRawPointer(hit))
            }) { return windowStart + UInt64(found) }
            offset = windowStart + UInt64(window.count)
        }
        return nil
    }
}

/// A number of up to 8 bytes, the first byte the highest.
func bigEndian(_ bytes: some Sequence<UInt8>) -> UInt64 {
    bytes.reduce(0) { $0 << 8 | UInt64($1) }
}

/// What a MOV, MP4 or HEIC file may begin with.
private let firstBoxTypes = Set(["ftyp", "moov", "mdat", "free", "skip", "wide", "pnot", "moof", "styp", "sidx"]
    .map { Array($0.utf8) })
/// The box that says what is in the file: `moov` of a movie, `meta` of a HEIC picture.
private let indexBoxTypes = Set(["moov", "meta"].map { Array($0.utf8) })

/// Walks the top-level boxes of a MOV, MP4 or HEIC file, reading only their headers. A file is cut if a box, or the
/// header of one, ends after the end of the file. `unknown` if the file does not begin with a box.
func boxStructure(of file: FileBytes, maxBoxes: Int, isCancelled: () -> Bool = { false }) -> FileStructure {
    var offset: UInt64 = 0
    var boxes = 0
    var hasIndex = false
    while offset < file.size {
        boxes += 1
        guard boxes <= maxBoxes, !isCancelled() else { return .broken }
        guard let header = file.read(at: offset, count: 8) else {
            if offset == 0 { return .unknown }
            // Fewer than 8 bytes are left: zeros after the index are padding, anything else is a header cut in two.
            let isPadding = hasIndex && (offset..<file.size).allSatisfy { file.byte(at: $0) == 0 }
            return isPadding ? .whole : .cut
        }
        let type = Array(header[4..<8])
        if offset == 0, !firstBoxTypes.contains(type) { return .unknown }
        var length = bigEndian(header[0..<4])
        var headerLength: UInt64 = 8
        if length == 0 { return .whole } // to the end of the file
        if length == 1 { // the length follows, in 8 bytes
            guard let large = file.read(at: offset + 8, count: 8) else { return .cut }
            length = bigEndian(large)
            headerLength = 16
        }
        let (end, overflows) = offset.addingReportingOverflow(length)
        if length < headerLength || overflows || end > file.size {
            // Some devices put their own data after the last box. It does not look like a box.
            if hasIndex, !type.allSatisfy({ (0x20...0x7E).contains($0) }) { return .whole }
            return length < headerLength ? .broken : .cut
        }
        if indexBoxTypes.contains(type) { hasIndex = true }
        offset = end
    }
    return .whole
}
