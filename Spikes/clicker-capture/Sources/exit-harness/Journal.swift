import Foundation

/// Seconds since the Mac started, the same in every process.
func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }

/// The new temporary folder of one case. A child gets only its id, so that no other folder can be named.
struct Workspace {
    let id: UUID
    var folder: URL { FileManager.default.temporaryDirectory.appending(path: "exit-harness-\(id.uuidString)") }
    var journal: URL { folder.appending(path: "journal") }

    func create() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data().write(to: journal)
    }

    /// One line, written at once: the process may be gone right after.
    func note(_ text: String) {
        let file = open(journal.path, O_WRONLY | O_APPEND | O_CLOEXEC)
        guard file >= 0 else { return }
        defer { close(file) }
        let line = Array("\(now()) \(text)\n".utf8)
        _ = line.withUnsafeBytes { write(file, $0.baseAddress, $0.count) }
    }

    func entries() -> [(time: Double, text: String)] {
        let text = (try? String(contentsOf: journal, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let time = Double(parts[0]) else { return nil }
            return (time, String(parts[1]))
        }
    }
}
