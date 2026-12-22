/// The ways out of a run that `exits` proves (row 0).
public enum Exit: String, Codable, CaseIterable, Sendable {
    case time
    case controlC = "control-c"
    case terminate, hangup, stuck, crash

    /// The exits proven again while the clicker is seized, as the user and as root.
    public static let underSeize: [Exit] = [.time, .stuck, .controlC, .hangup]
    /// The exits proven again under a swallowing tap.
    public static let underTap: [Exit] = [.time, .stuck]
}

/// What else runs on the Mac: a label for the condition, checked by the owner.
public enum Environment: String, Codable, CaseIterable, Sendable {
    case plain = "none"
    case options, karabiner
}

/// Options of every command that opens a device.
public struct RunOptions: Equatable, Sendable {
    public static let allowedSeconds = 5...300
    public static let standardSeconds = 60
    /// The longest seize or swallowing tap before its own exits are proven, and of any `--exit` run.
    public static let unprovenSeconds = 10

    public let seconds: Int
    public let env: Environment

    public init(seconds: Int = standardSeconds, env: Environment = .plain) {
        self.seconds = seconds
        self.env = env
    }
}

public enum Command: Equatable, Sendable {
    case help, table, selfCheck
    case list(elements: Bool)
    case access(ask: Bool)
    case learn(alias: String, RunOptions)
    case exits(alias: String, Exit, RunOptions)
    case listen(alias: String, mapped: Bool, RunOptions)
    case seize(alias: String, exit: Exit?, RunOptions)
    case tap(alias: String, swallow: Bool, exit: Exit?, RunOptions)
    case note(row: String, yes: Bool, run: String?, pressed: Int?, text: String)

    /// Only `seize` may run under `sudo`.
    public var allowedAsRoot: Bool {
        if case .seize = self { true } else { false }
    }
}

public struct UsageError: Error, Equatable {
    public let message: String
}

public let usage = """
    usage: clicker-spike <command>
      list [--elements]               the HID devices, grouped, and what the guard says about each
      self-check                      run the guard on the real devices and read the settings back
      access [--ask]                  show the Input Monitoring state; only --ask may prompt for it
      learn <alias>                   prove your keyboard, then teach the clicker's buttons (rows 1, 2)
      exits <alias> --exit time|control-c|terminate|hangup|stuck|crash
                                      prove one way out while the clicker is open shared (row 0)
      listen <alias> [--mapped]       print the actions; the control run for the witness. --mapped: a key
                                      mapping is set (row 11)
      seize <alias> [--exit time|stuck|control-c|hangup]
                                      take the clicker exclusively and print the actions. --exit: prove
                                      that exit while seized (row 0)
      tap <alias> [--swallow [--exit time|stuck]]
                                      listen-only event tap; --swallow tries the fallback
      note <row> [--run <id>] yes|no [--pressed N] ["text"]
                                      record what you saw in a run of a row; the latest, unless --run
                                      names another. --pressed: how often you pressed (rows 6, 8)
      table                           print the results table from the run logs
      --help                          print this text

    Aliases are C1, C2 and so on. learn, exits, listen, seize and tap take
    --seconds N (5 to 300, default 60) and --env none|options|karabiner (default none).
    With --exit, seize and tap run at most 10 seconds, which is then the default.
    Only seize may run under sudo.

    Exit codes: 0 done, 1 failed, 2 usage or refused, 3 permission missing.
    """

/// `arguments` without the program name.
public func parseArguments(_ arguments: [String]) throws(UsageError) -> Command {
    guard let name = arguments.first else { throw UsageError(message: "no command") }
    let rest = Array(arguments.dropFirst())
    switch name {
    case "--help", "table", "self-check":
        guard rest.isEmpty else { throw UsageError(message: "\(name) takes no arguments") }
        return name == "--help" ? .help : name == "table" ? .table : .selfCheck
    case "list":
        return .list(elements: try Options(rest, flags: ["--elements"]).has("--elements"))
    case "access":
        return .access(ask: try Options(rest, flags: ["--ask"]).has("--ask"))
    case "learn":
        let (alias, options) = try aliasAndOptions(rest)
        return .learn(alias: alias, try options.run())
    case "exits":
        let (alias, options) = try aliasAndOptions(rest, allowed: ["--exit"])
        return .exits(alias: alias, try options.choice("--exit"), try options.run())
    case "listen":
        let (alias, options) = try aliasAndOptions(rest, flags: ["--mapped"])
        return .listen(alias: alias, mapped: options.has("--mapped"), try options.run())
    case "seize":
        let (alias, options) = try aliasAndOptions(rest, allowed: ["--exit"])
        let exit = try options.exit(among: Exit.underSeize)
        return .seize(alias: alias, exit: exit, try options.run(provingExit: exit != nil))
    case "tap":
        let (alias, options) = try aliasAndOptions(rest, allowed: ["--exit"], flags: ["--swallow"])
        let swallow = options.has("--swallow")
        let exit = try options.exit(among: Exit.underTap)
        guard swallow || exit == nil else { throw UsageError(message: "--exit needs --swallow") }
        return .tap(alias: alias, swallow: swallow, exit: exit, try options.run(provingExit: exit != nil))
    case "note":
        return try parseNote(rest)
    default:
        throw UsageError(message: "unknown command \(name)")
    }
}

/// The alias comes first. It names a file, so nothing but `C` and a number is accepted.
private func aliasAndOptions(
    _ arguments: [String], allowed: [String] = [], flags: [String] = []
) throws(UsageError) -> (String, Options) {
    guard let alias = arguments.first, alias.wholeMatch(of: /C[1-9][0-9]{0,2}/) != nil else {
        throw UsageError(message: "an alias is needed: C1, C2 and so on")
    }
    let options = try Options(Array(arguments.dropFirst()), allowed: ["--seconds", "--env"] + allowed, flags: flags)
    return (alias, options)
}

/// `--name value` pairs and flags without a value, each at most once, and the remaining values.
private struct Options {
    var values: [String] = []
    private var options: [String: String] = [:]
    private var set: Set<String> = []

    init(
        _ arguments: [String], allowed: [String] = [], flags: [String] = [], values allowsValues: Bool = false
    ) throws(UsageError) {
        var remaining = arguments[...]
        while let argument = remaining.popFirst() {
            if flags.contains(argument) {
                guard set.insert(argument).inserted else { throw UsageError(message: "\(argument) only once") }
                continue
            }
            guard allowed.contains(argument) else {
                guard allowsValues else { throw UsageError(message: "unknown argument \(argument)") }
                values.append(argument)
                continue
            }
            guard options[argument] == nil, let value = remaining.popFirst() else {
                throw UsageError(message: "\(argument) needs one value, once")
            }
            options[argument] = value
        }
    }

    subscript(name: String) -> String? { options[name] }

    func has(_ flag: String) -> Bool { set.contains(flag) }

    func choice<T: RawRepresentable & CaseIterable>(_ name: String) throws(UsageError) -> T where T.RawValue == String {
        guard let value = options[name].flatMap(T.init(rawValue:)) else {
            throw UsageError(message: "\(name) must be one of: \(T.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        return value
    }

    func number(_ name: String, in range: ClosedRange<Int>, or message: String) throws(UsageError) -> Int? {
        guard let text = options[name] else { return nil }
        guard let value = Int(text), range.contains(value) else { throw UsageError(message: "\(name) \(message)") }
        return value
    }

    func exit(among exits: [Exit]) throws(UsageError) -> Exit? {
        guard let value = options["--exit"] else { return nil }
        guard let exit = Exit(rawValue: value), exits.contains(exit) else {
            throw UsageError(message: "--exit must be one of: \(exits.map(\.rawValue).joined(separator: ", "))")
        }
        return exit
    }

    /// A run that proves an exit is short: a longer `--seconds` is refused, not shortened.
    func run(provingExit: Bool = false) throws(UsageError) -> RunOptions {
        let allowed = RunOptions.allowedSeconds
        let seconds = try number(
            "--seconds", in: allowed, or: "must be a number from \(allowed.lowerBound) to \(allowed.upperBound)")
        if provingExit, let seconds, seconds > RunOptions.unprovenSeconds {
            throw UsageError(message: "--exit runs take at most \(RunOptions.unprovenSeconds) seconds")
        }
        return RunOptions(
            seconds: seconds ?? (provingExit ? RunOptions.unprovenSeconds : RunOptions.standardSeconds),
            env: options["--env"] == nil ? .plain : try choice("--env"))
    }
}

private func parseNote(_ arguments: [String]) throws(UsageError) -> Command {
    let options = try Options(arguments, allowed: ["--run", "--pressed"], values: true)
    let values = options.values
    guard (2...3).contains(values.count) else {
        throw UsageError(message: "note needs a row, yes or no, and at most one quoted text")
    }
    let row = values[0]
    guard resultRows.contains(where: { $0.id == row }) else {
        let ids = resultRows.map(\.id).joined(separator: " ")
        throw UsageError(message: "unknown row \(row); rows: \(ids)")
    }
    guard values[1] == "yes" || values[1] == "no" else {
        throw UsageError(message: "answer yes or no, not \(values[1])")
    }
    return .note(
        row: row, yes: values[1] == "yes", run: options["--run"],
        pressed: try options.number("--pressed", in: 0...100_000, or: "must be a number from 0 to 100000"),
        text: values.count == 3 ? values[2] : "")
}
