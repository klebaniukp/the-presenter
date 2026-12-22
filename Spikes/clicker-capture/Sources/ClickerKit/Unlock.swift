// The exits are proven before anything is held longer than a few seconds (row 0).

/// The routes of row 0 that must be proven, and are not, before `command` may run for this clicker.
/// Empty: go. Ask before the first open.
///
/// The `shared` lines prove the tool's own exit code, so those of any clicker count, and one that fails
/// locks. The others count only for this clicker, transport and env.
public func locked(
    _ command: Command, asRoot: Bool, clicker: String, transport: String, records: [Record]
) -> [String] {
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
    let controls = Controls(records)
    let verdicts = Dictionary(grouping: records.filter { $0.row == "0" }, by: \.condition)
        .mapValues { Evidence($0, controls: controls).verdict(row: "0") }
    let proven: Set<Verdict> = [.works, .caveat]

    var missing = Exit.allCases.map { "shared/\($0.rawValue)" }.filter { route in
        let found = Set(verdicts.filter { $0.key.route == route }.values)
        return found.isDisjoint(with: proven) || found.contains(.no)
    }
    if options.seconds > RunOptions.unprovenSeconds {
        missing += own.filter { route in
            let line = Condition(clicker: clicker, transport: transport, route: route, env: options.env.rawValue)
            return !(verdicts[line].map(proven.contains) ?? false)
        }
    }
    return missing
}
