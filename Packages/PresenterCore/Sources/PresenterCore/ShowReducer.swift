public struct ShowStep: Equatable, Sendable {
    public let state: ShowState
    public let effects: [ShowEffect]
    public let outcome: Outcome
}

public enum ShowReducer {
    public static func reduce(_ old: ShowState, _ event: ShowEvent) -> ShowStep {
        var draft = ShowDraft(state: old)
        switch event {
        case .input(let action): draft.handle(action)
        case .command(let command): draft.handle(command)
        case .player(let id, let playerEvent): draft.handle(playerEvent, from: id)
        case .timerFired(let timer): draft.handleTimer(timer)
        case .showEdited(let show, let resumable):
            draft.replaceShow(with: show, resumable: resumable)
            draft.refreshResumePoints(from: resumable)
        case .preloadFailed(let id, let reason): draft.preloadFailed(id, reason: reason)
        }
        draft.updatePreload()
        return draft.finish(from: old, event: event)
    }
}

/// The working copy one event is applied to.
struct ShowDraft {
    var state: ShowState
    var effects: [ShowEffect] = []
    var outcome: Outcome = .handled

    mutating func ignore(_ reason: IgnoreReason) { outcome = .ignored(reason) }

    func finish(from old: ShowState, event: ShowEvent) -> ShowStep {
        var all = effects
        let cover = state.outputCover
        if cover != old.outputCover {
            // Cover first when hiding, last when revealing, so nothing in between is ever seen.
            all.insert(.setCover(cover), at: cover == .none ? all.endIndex : 0)
        }
        if state != old { all.append(.persist) }
        all.append(.log(LogEntry(event: event, from: old.phase, to: state.phase, outcome: outcome)))
        return ShowStep(state: state, effects: all, outcome: outcome)
    }
}
