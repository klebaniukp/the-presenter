/// Identifies one start of one player. Never reused within a show.
public struct PlaybackID: Hashable, Codable, Sendable {
    public let rawValue: UInt64
    public init(_ rawValue: UInt64) { self.rawValue = rawValue }
}

public enum ContentSource: String, Codable, Sendable { case loop, situational, item }
public enum PlaybackMode: String, Codable, Sendable { case primary, safeMode }

public struct Position: Codable, Equatable, Sendable {
    public var slide: Int // 1-based, in file order
    public var count: Int?
    public var isAtEnd: Bool // the player decides: the next `next` would end the deck
    public init(slide: Int, count: Int? = nil, isAtEnd: Bool = false) { self.slide = slide; self.count = count; self.isAtEnd = isAtEnd }
}

public struct Playback: Codable, Equatable, Sendable {
    public let id: PlaybackID
    public let source: ContentSource
    public var item: Item // a copy, so an item removed from the show can still play and recover
    public let mode: PlaybackMode
    public var position: Position
    public var hasEnded = false
    public var endGuard: UInt64? // token of the open end-guard window
    var loaded: PlayerInputs? // what the player was made from; edits change `item`, never this

    /// The item has been edited since, so the player does not show what it now says.
    public var isOutdated: Bool { loaded.map { $0 != item.playerInputs(for: mode) } ?? false }
}

public struct Transition: Codable, Equatable, Sendable {
    public let from: ShowPhase
    public var to: Playback
    public var anchorBefore: ItemID? // the queue anchor before this start, for when the operator cancels it unseen
}

public enum Content: Codable, Equatable, Sendable {
    case empty // nothing to play: output is black
    case transitioning(Transition)
    case showing(Playback)
}

public enum Cover: String, Codable, Sendable { case none, black, frozen }
public enum ShowPhase: String, Codable, Sendable { case loop, situational, presenting, transitioning, black, frozen }

public struct ResumePoint: Codable, Equatable, Sendable {
    public var item: Item
    public var slide: Int
}

/// A deck that was on stage or starting when the last run ended. Saved until a deck starts or it is dismissed.
public struct Interruption: Codable, Equatable, Sendable {
    public var point: ResumePoint
    public var savedAt: Double // seconds since 1970: the last save of the run that ended
    public var wasStarting: Bool // still behind the curtain at that save
}

public struct PreloadSlot: Codable, Equatable, Sendable {
    public var itemID: ItemID
    public var libraryPath: String // kept for the saved file's format
    var inputs: PlayerInputs? // what the player was prepared from; nil only in files saved before it existed
}

public struct ShowState: Codable, Equatable, Sendable {
    public internal(set) var show: Show
    public internal(set) var content: Content = .empty
    public internal(set) var cover: Cover = .none
    public internal(set) var queueAnchor: ItemID? // last queue item started, unless cancelled unseen; nil: before the first
    public internal(set) var lastPresented: ResumePoint?
    public internal(set) var interruption: Interruption? // set by restoring only; never while a deck is on
    public internal(set) var preload: PreloadSlot?
    var lastToken: UInt64 = 0

    public init(show: Show) { self.show = show.normalized() }

    public var playback: Playback? {
        switch content {
        case .empty: nil
        case .transitioning(let transition): transition.to
        case .showing(let playback): playback
        }
    }

    /// What the audience's output is covered with.
    public var outputCover: Cover { content == .empty ? .black : cover }

    public var phase: ShowPhase {
        switch (outputCover, content) {
        case (.black, _), (.none, .empty): .black
        case (.frozen, _): .frozen
        case (.none, .transitioning): .transitioning
        case (.none, .showing(let playback)):
            switch playback.source {
            case .loop: .loop
            case .situational: .situational
            case .item: .presenting
            }
        }
    }
}
