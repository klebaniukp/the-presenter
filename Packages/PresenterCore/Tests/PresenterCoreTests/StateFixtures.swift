@testable import PresenterCore

/// Columns of the spec's state table, built by sending events through the reducer.
enum Column: String, CaseIterable, Sendable {
    case N, L, S, T, TL, P, E, G, X, BP, BT, FP, FX

    var state: ShowState {
        let fresh = ShowState(show: .fixture)
        switch self {
        case .N: return fresh
        case .L: return fresh.after(.command(.goLoop)).started()
        case .S: return fresh.after(.command(.goSituational)).started()
        case .T: return Column.L.state.after(.command(.goNextInQueue))
        case .TL: return Column.P.state.after(.command(.goLoop))
        case .P: return Column.T.state.started().positionChanged(4)
        case .E: return Column.P.state.positionChanged(10, isAtEnd: true)
        case .G: return Column.E.state.after(.input(.next))
        case .X: return Column.E.state.player(.ended).guardRanOut()
        case .BP: return Column.P.state.after(.input(.black))
        case .BT: return Column.T.state.after(.input(.black))
        case .FP: return Column.P.state.after(.command(.freeze))
        case .FX: return Column.X.state.after(.command(.freeze))
        }
    }
}

extension ShowState {
    /// The reducer's full answer. Only the preload tests need it.
    func fullStep(_ event: ShowEvent) -> ShowStep { ShowReducer.reduce(self, event) }

    /// `fullStep` without the preload effects, which `PreloadTests` checks. The state is the real one.
    func step(_ event: ShowEvent) -> ShowStep {
        let full = fullStep(event)
        let effects = full.effects.filter {
            switch $0 {
            case .preload, .cancelPreload: false
            default: true
            }
        }
        return ShowStep(state: full.state, effects: effects, outcome: full.outcome)
    }

    /// For comparing whole states where the preload slot is not the point; `PreloadTests` checks it.
    var ignoringPreload: ShowState {
        var copy = self
        copy.preload = nil
        return copy
    }

    func after(_ event: ShowEvent) -> ShowState { step(event).state }

    /// An event from the current player. With nothing on, the id is one that was never used.
    func player(_ event: PlayerEvent) -> ShowState { after(.player(currentID, event)) }

    func started() -> ShowState { player(.started(Position(slide: playback?.position.slide ?? 1, count: 10))) }

    func positionChanged(_ slide: Int, isAtEnd: Bool = false) -> ShowState {
        player(.positionChanged(Position(slide: slide, count: 10, isAtEnd: isAtEnd)))
    }

    func failed() -> ShowState { player(.failed(reason: "boom")) }

    /// Fires the timer of the open end guard.
    func guardRanOut() -> ShowState { after(.timerFired(.endGuard(playback!.endGuard!))) }

    var currentID: PlaybackID { playback?.id ?? PlaybackID(1) }
}
