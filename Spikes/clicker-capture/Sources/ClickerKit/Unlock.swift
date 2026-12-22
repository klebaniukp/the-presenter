import Foundation

// The exits are proven before anything is held longer than a few seconds (row 0).

/// One line of row 0 that stands in the way.
public struct Lock: Equatable, Sendable {
    public let route: String
    /// Where the run was. Nil for a `shared` line that was never run: any clicker will do.
    public let condition: Condition?
    /// The latest run of the line. Nil, as `state`: never run.
    public let run: String?
    public let state: ExitRunState?
}

/// The lines of row 0 that must be proven, and are not, before `command` may run for this clicker.
/// Empty: go. Ask before the first open.
///
/// A line is proven only if the run that started last has passed. A run without a start record held
/// nothing and changes no line. The `shared` lines prove the tool's own exit code, so any clicker,
/// transport and env will do, but each in which a line was ever started must have passed. The other
/// lines count only for this clicker, transport and env.
public func locked(
    _ command: Command, asRoot: Bool, clicker: String, transport: String, records: [Record]
) -> [Lock] {
    let options: RunOptions
    let own: [String]
    switch command {
    case .seize(_, _, let given):
        options = given
        own = Exit.underSeize.map { "seized-\(asRoot ? "root" : "user")/\($0.rawValue)" }
    case .tap(_, true, _, let given):
        options = given
        own = Exit.underTap.map { "tap/\($0.rawValue)" }
    default:
        return []
    }
    let exitRecords = records.filter { $0.row == "0" }
    let starts = runStarts(exitRecords)
    let runs = Dictionary(grouping: exitRecords, by: \.run)
    let started = exitRecords.filter { $0.numbers[Record.startedKey] == 1 }
    let lines = Dictionary(grouping: started, by: \.condition)

    /// Nil: the latest run of this line has passed.
    func lock(_ condition: Condition) -> Lock? {
        guard let last = lastStarted(lines[condition] ?? [], starts: starts) else {
            return Lock(route: condition.route, condition: condition, run: nil, state: nil)
        }
        let state = exitRunState(runs[last.run, default: []].filter { $0.condition == condition })
        return state == .passed ? nil : Lock(route: condition.route, condition: condition, run: last.run, state: state)
    }

    var locks = Exit.allCases.map { "shared/\($0.rawValue)" }.flatMap { route -> [Lock] in
        let conditions = lines.keys.filter { $0.route == route }.sorted { $0.name < $1.name }
        if conditions.isEmpty { return [Lock(route: route, condition: nil, run: nil, state: nil)] }
        return conditions.compactMap(lock)
    }
    if options.seconds > RunOptions.unprovenSeconds {
        locks += own.compactMap {
            lock(Condition(clicker: clicker, transport: transport, route: $0, env: options.env.rawValue))
        }
    }
    return locks
}

/// What a refusal prints: each line that is not proven, its run, why, and the one command that settles
/// it. `alias` is the clicker asked for.
public func lockMessage(_ locks: [Lock], alias: String) -> String {
    let width = (locks.map(\.route.count).max() ?? 0) + 2
    let indent = String(repeating: " ", count: width + 2)
    let blocks = locks.map { lock in
        let route = lock.route.padding(toLength: width, withPad: " ", startingAt: 0)
        let place = lock.condition.map { "\($0.clicker)/\($0.transport)/\($0.env)  " } ?? ""
        let why: String
        if let run = lock.run, let state = lock.state {
            let next =
                switch state {
                case .noAnswer: "Did it end as it should?"
                case .noEnd: "Wait until it has ended, then:"
                case .failed: "Run it again; if it fails again, stop and report:"
                case .notMeasured, .passed: "Run it again:"
                }
            why = "run \(run): \(state.reason). \(next)"
        } else {
            why = "never run:"
        }
        return "  \(route)\(place)\(why)\n\(indent)\(settles(lock, alias: alias))"
    }
    return (["refused: these exits are not proven by their latest run"] + blocks).joined(separator: "\n")
}

private func settles(_ lock: Lock, alias: String) -> String {
    if lock.state == .noAnswer, let run = lock.run { return "clicker-spike note 0 --run \(run) yes|no" }
    let parts = lock.route.split(separator: "/")
    let kind = parts.first.map(String.init) ?? ""
    let exit = parts.last.map(String.init) ?? ""
    let clicker = lock.condition?.clicker ?? alias
    let command =
        switch kind {
        case "seized-user": "clicker-spike seize \(clicker) --exit \(exit)"
        case "seized-root": "sudo clicker-spike seize \(clicker) --exit \(exit)"
        case "tap": "clicker-spike tap \(clicker) --swallow --exit \(exit)"
        default: "clicker-spike exits \(clicker) --exit \(exit)"
        }
    let env = lock.condition?.env ?? Environment.plain.rawValue
    return env == Environment.plain.rawValue ? command : "\(command) --env \(env)"
}
