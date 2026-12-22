import PresenterCore

/// Stands between the coordinator and the caller's output. Keeps what is the session's: saving and the log.
@MainActor final class SessionOutput: StageOutput {
    /// Nil: nothing is saved.
    var saver: ShowSaver?
    /// Every event ends with this, also one that changed nothing.
    var logged: ((LogEntry, ShowState) -> Void)?
    private let target: any StageOutput

    init(target: any StageOutput) { self.target = target }

    func attach(_ player: any Player, as id: PlaybackID) { target.attach(player, as: id) }
    func detach(_ id: PlaybackID) { target.detach(id) }

    func handle(_ effect: ShowEffect, state: ShowState) {
        switch effect {
        case .persist: saver?.save(state)
        case .log(let entry): logged?(entry, state)
        default: target.handle(effect, state: state)
        }
    }
}
