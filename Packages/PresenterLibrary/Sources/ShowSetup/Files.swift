import Foundation

/// A whole file of bounded size.
enum FileRead: Equatable {
    case data(Data)
    case tooLarge, unreadable
}

/// The content of the regular file at `file`, at most `limit` bytes. A link in its place is not followed.
func readFile(_ file: URL, limit: Int) -> FileRead {
    // Without O_NONBLOCK, opening a FIFO would wait for a writer.
    let descriptor = file.withUnsafeFileSystemRepresentation { path in
        path.map { open($0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC) } ?? -1
    }
    guard descriptor >= 0 else { return .unreadable }
    return readFile(descriptor, limit: limit)
}

/// The same of an open file, which is closed.
func readFile(_ descriptor: Int32, limit: Int) -> FileRead {
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
    defer { close(descriptor) }
    var status = stat()
    guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { return .unreadable }
    guard status.st_size <= limit else { return .tooLarge }
    var content = Data()
    do {
        while content.count <= limit, let piece = try handle.read(upToCount: limit + 1 - content.count),
              !piece.isEmpty {
            content.append(piece)
        }
    } catch {
        return .unreadable
    }
    return content.count <= limit ? .data(content) : .tooLarge
}

/// False if not all of `data` could be written; `errno` says why.
func writeAll(_ data: Data, to descriptor: Int32) -> Bool {
    data.withUnsafeBytes { bytes in
        var rest = bytes[...]
        while !rest.isEmpty {
            let count = Darwin.write(descriptor, UnsafeRawBufferPointer(rebasing: rest).baseAddress, rest.count)
            if count > 0 {
                rest = rest.dropFirst(count)
            } else if count == 0 || errno != EINTR {
                return false
            }
        }
        return true
    }
}
