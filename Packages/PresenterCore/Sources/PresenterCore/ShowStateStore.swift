import Foundation

public enum ShowLoadResult: Equatable, Sendable {
    case nothingSaved
    case restored(RestoredShow)
    case unreadable(ShowSnapshotError, movedTo: URL?)
}

/// One JSON file, replaced atomically. Calls do disk I/O: the app runs them off the main thread.
public struct ShowStateStore: Sendable {
    public let fileURL: URL
    public init(fileURL: URL) { self.fileURL = fileURL }

    public func save(_ state: ShowState, at date: Date) throws {
        try ShowSnapshot.encode(state, savedAt: date).write(to: fileURL, options: .atomic)
    }

    /// Call it before any `save`, and let it return first: it may move aside a file saved while it runs.
    /// Never throws. An unreadable file is moved aside under a name of its own, out of the way of the next save.
    /// If the move fails, `movedTo` is nil, the file is still at `fileURL`, and the next save replaces it.
    public func load(now: Date) -> ShowLoadResult {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .nothingSaved }
        do throws(ShowSnapshotError) {
            guard let data = try? Data(contentsOf: fileURL) else { throw .corrupt }
            return .restored(try ShowSnapshot.decode(data))
        } catch {
            let aside = fileURL.appendingPathExtension("unreadable-\(Int(now.timeIntervalSince1970))-\(UUID().uuidString)")
            let moved = (try? FileManager.default.moveItem(at: fileURL, to: aside)) != nil
            return .unreadable(error, movedTo: moved ? aside : nil)
        }
    }
}
