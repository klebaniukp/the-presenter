import os
import PresenterCore

enum SessionLog {
    /// Ids, names of cases and numbers only: never a title, a path or a failure reason.
    static let logger = Logger(subsystem: "app.presenter", category: "session")

    static func record(_ entry: LogEntry) {
        let line = line(for: entry)
        logger.notice("\(line, privacy: .public)")
    }

    static func line(for entry: LogEntry) -> String {
        let outcome = switch entry.outcome {
        case .handled: "handled"
        case .ignored(let reason): "ignored(\(reason.rawValue))"
        }
        return "\(describe(entry.event)): \(entry.from.rawValue) -> \(entry.to.rawValue), \(outcome)"
    }

    private static func describe(_ event: ShowEvent) -> String {
        switch event {
        case .input(let action): "input \(action.rawValue)"
        case .command(let command): "command \(describe(command))"
        case .player(let id, let event): "player playback=\(id.rawValue) \(describe(event))"
        case .timerFired(.transition(let id)): "timer transition playback=\(id.rawValue)"
        case .timerFired(.endGuard(let token)): "timer endGuard token=\(token)"
        case .showEdited: "edit"
        case .preloadFailed(let item, _): "preloadFailed item=\(item.rawValue)"
        }
    }

    private static func describe(_ command: OperatorCommand) -> String {
        // The name of the case by reflection: a new command needs no line here, and none of its values gets in.
        let name = Mirror(reflecting: command).children.first?.label ?? String(describing: command)
        return switch command {
        case .goItem(let item): "\(name) item=\(item.rawValue)"
        case .returnTo(let item, let slide): "\(name) item=\(item.rawValue) slide=\(slide)"
        default: name
        }
    }

    private static func describe(_ event: PlayerEvent) -> String {
        switch event {
        case .started(let position): "started slide=\(position.slide)"
        case .positionChanged(let position): "positionChanged slide=\(position.slide)"
        case .ended: "ended"
        case .failed: "failed"
        }
    }
}
