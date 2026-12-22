public struct PlaybackRequest: Equatable, Sendable {
    public let id: PlaybackID
    public let item: Item
    public let mode: PlaybackMode
    public let slide: Int
    public let loops: Bool
}

public enum PlayerCommand: Equatable, Sendable { case next, previous, goTo(slide: Int) }

public enum CurtainImage: Equatable, Sendable {
    case asSeen // a still of what the audience sees now, covers included
    case lastFrame(PlaybackID)
}

public enum OperatorNotice: Equatable, Sendable {
    case playbackFailed(ItemID, PlaybackMode, reason: String)
    case preloadFailed(ItemID, reason: String)
    case unknownItem(ItemID)
    case noLoop, noSituational, queueFinished
}

public enum IgnoreReason: String, Equatable, Sendable {
    case alreadyThere, frozen, heldAtEnd, noEndGuard, nothingToShow, notPresenting, stale, transitioning, unavailable
}

public enum Outcome: Equatable, Sendable { case handled, ignored(IgnoreReason) }

public struct LogEntry: Equatable, Sendable {
    public let event: ShowEvent
    public let from: ShowPhase
    public let to: ShowPhase
    public let outcome: Outcome
}

public enum ShowEffect: Equatable, Sendable {
    case setCover(Cover)
    case showCurtain(CurtainImage)
    case hideCurtain
    case start(PlaybackRequest)
    case send(PlaybackID, PlayerCommand)
    case stop(PlaybackID)
    case preload(Item)
    case cancelPreload(ItemID)
    case startTimer(TimerID, seconds: Double)
    case cancelTimer(TimerID)
    case notify(OperatorNotice)
    case persist // the state returned with this effect
    /// Carries the whole event. A log backend records ids only, never titles, paths or failure reasons.
    case log(LogEntry)
}
