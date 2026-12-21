import Foundation

public enum ShowSnapshotError: Error, Equatable {
    case corrupt
    case newerVersion(Int)
}

public struct RestoredShow: Equatable, Sendable {
    public let state: ShowState // nothing on stage yet: the app sends `returnTo` or `goLoop`
    public let interrupted: ResumePoint? // set when a deck was on stage at the last save
}

public enum ShowSnapshot {
    public static let currentVersion = 1

    private struct Header: Codable { let version: Int }
    private struct File: Codable { let version: Int; let savedAt: Double; let state: ShowState }

    public static func encode(_ state: ShowState, savedAt: Date) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(File(version: currentVersion, savedAt: savedAt.timeIntervalSince1970, state: state))
    }

    public static func decode(_ data: Data) throws(ShowSnapshotError) -> RestoredShow {
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data), header.version >= 1 else { throw .corrupt }
        guard header.version <= currentVersion else { throw .newerVersion(header.version) }
        guard let file = try? decoder.decode(File.self, from: data) else { throw .corrupt }
        return restore(file.state)
    }

    private static func restore(_ saved: ShowState) -> RestoredShow {
        var state = ShowState(show: saved.show)
        state.queueAnchor = saved.queueAnchor
        state.lastPresented = saved.lastPresented
        state.lastToken = saved.lastToken
        var interrupted: ResumePoint?
        if let playback = saved.playback, playback.source == .item {
            interrupted = ResumePoint(item: playback.item, slide: playback.position.slide)
            state.lastPresented = interrupted
        }
        return RestoredShow(state: state, interrupted: interrupted)
    }
}
