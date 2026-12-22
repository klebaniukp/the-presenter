import PresenterCore

/// What goes on stage at launch. Never the interrupted deck: that is offered, and the operator decides.
struct StagePlan: Equatable, Sendable {
    /// Nil: the stage stays empty, which is black.
    let start: OperatorCommand?
    /// The operator had the output black, so it stays black over what runs.
    let isBlack: Bool

    /// Nil: there is no show to go on with.
    init(after restored: RestoredShow?) {
        start = restored.flatMap(Self.start)
        isBlack = restored?.cover == .black && start != nil // an empty stage is black without it
    }

    /// To be sent in one turn, so that nothing is seen in between.
    var events: [ShowEvent] {
        guard let start else { return [] }
        return isBlack ? [.command(start), .input(.black)] : [.command(start)]
    }

    private static func start(after restored: RestoredShow) -> OperatorCommand? {
        let show = restored.state.show
        let loop: OperatorCommand? = show.loop == nil ? nil : .goLoop
        let situational: OperatorCommand? = show.situational == nil ? nil : .goSituational
        return switch (restored.source, restored.wasStarting) {
        // What was still starting may be what ended the app, so it is not started again.
        case (.loop, true): nil
        case (.situational, true): loop
        case (.situational, false): situational ?? loop
        case (.item, _): show.isSituationalArmed ? situational ?? loop : loop
        case (.loop, false), (nil, _): loop
        }
    }
}
