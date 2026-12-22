import Foundation

public enum ShowSnapshotError: Error, Equatable {
    case corrupt
    case newerVersion(Int)
}

public struct RestoredShow: Equatable, Sendable {
    public let state: ShowState // nothing on stage yet: the app sends `returnTo` or `goLoop`
    public let savedAt: Date
    public let source: ContentSource? // what was on stage or starting at the last save; nil: nothing
    public let wasStarting: Bool // that content was still behind the curtain
    public let cover: Cover // the operator's; an empty stage is black without one

    /// The deck to offer again, from the last run or an earlier one. What the audience last saw is `state.lastPresented`.
    public var interrupted: ResumePoint? { state.interruption?.point }
}

public enum ShowSnapshot {
    public static let currentVersion = 1

    /// Tokens are handed out one per start or end guard: at 1,000 a second this takes over 280,000 years.
    /// A larger one is damage, and counting on from it could overflow.
    static let maxToken: UInt64 = 1 << 53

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
        guard let file = try? decoder.decode(File.self, from: data), file.state.lastToken <= maxToken else { throw .corrupt }
        return restore(file)
    }

    private static func restore(_ file: File) -> RestoredShow {
        let saved = file.state
        var state = ShowState(show: saved.show)
        state.queueAnchor = saved.queueAnchor
        state.lastPresented = saved.lastPresented
        state.lastToken = saved.lastToken
        state.interruption = saved.interruption // not answered yet; a deck below replaces it
        let wasStarting = if case .transitioning = saved.content { true } else { false }
        if let playback = saved.playback, playback.source == .item {
            let point = ResumePoint(item: playback.item, slide: playback.position.slide)
            state.interruption = Interruption(point: point, savedAt: file.savedAt, wasStarting: wasStarting)
            switch saved.content {
            // A deck that was only starting was never seen, so it does not count as presented.
            case .transitioning(let transition): state.queueAnchor = transition.anchorBefore
            default: state.lastPresented = point
            }
        }
        return RestoredShow(state: state, savedAt: Date(timeIntervalSince1970: file.savedAt), source: saved.playback?.source,
                            wasStarting: wasStarting, cover: saved.cover)
    }
}
