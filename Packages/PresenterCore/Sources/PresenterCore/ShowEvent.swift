public enum InputAction: String, Codable, Sendable, CaseIterable { case next, previous, black }

public enum OperatorCommand: Equatable, Sendable {
    case goLoop, goSituational, goNextInQueue
    case goItem(ItemID)
    case returnTo(ItemID, slide: Int)
    case freeze
    case confirmEnd
    case dismissResume // the interrupted deck is not wanted any more
}

public enum PlayerEvent: Equatable, Sendable {
    case started(Position) // the requested slide is visible behind the curtain
    case positionChanged(Position)
    case ended
    case failed(reason: String)
}

public enum TimerID: Hashable, Sendable {
    case transition(PlaybackID)
    case endGuard(UInt64)
}

public enum ShowEvent: Equatable, Sendable {
    case input(InputAction)
    case command(OperatorCommand)
    case player(PlaybackID, PlayerEvent)
    case timerFired(TimerID)
    /// `resumable`: newer copies of decks that need not be in the show any more: on stage, interrupted, last presented.
    /// Of two with one id the first counts, and an item of the show counts before both.
    case showEdited(Show, resumable: [Item] = [])
    case preloadFailed(ItemID, reason: String)
}
