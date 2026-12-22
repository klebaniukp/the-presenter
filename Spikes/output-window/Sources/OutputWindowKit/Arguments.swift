public enum Command: Equatable, Sendable {
    case help, displays, table, selfCheck
    case note(row: String, yes: Bool, text: String, run: String?, space: Space?)
    case safety(exit: Exit, WindowOptions)
    case pin(step: PinStep, WindowOptions)
    case ladder(Engine, level: Int?, WindowOptions)
    case cover(Engine, level: Int, WindowOptions)
    case reveal(Engine, level: Int, RevealMethod, cycles: Int, WindowOptions)
    case capture(Engine, level: Int, CaptureOutput, ask: Bool, WindowOptions)
}

/// Options of every command that shows a window.
public struct WindowOptions: Equatable, Sendable {
    /// A UUID or an alias such as `D1`.
    public let display: String
    public let limit: TimeLimit
    public let policy: Policy
}

public struct UsageError: Error, Equatable {
    public let message: String
}

public let usage = """
    usage: output-spike <command>
      displays                        list the connected displays
      self-check                      build the window without showing it, print its settings and the levels
      safety --exit key|mouse|time|control-c|hangup|stuck
                                      small window, to prove one way out (row 0)
      pin --step still|cmdtab|mission|spaces|fullscreen|finder|replug|replug-port|sleep|lid|mirror
                                      full-display window while you do the named action (rows 1 to 7)
      ladder --engine keynote|powerpoint [--level L]
                                      wait for the show, then find the level that covers it (rows 8, 9)
      cover --engine E --level L      curtain first, then you start and end the show (row 11)
      reveal --engine E --level L --method order|alpha|fade [--cycles 10]
                                      wait for the show, then hide and show the curtain over it (row 10)
      capture --engine E --level L [--output window|cover] [--ask]
                                      wait for the show, then capture it into our window: a corner one
                                      (default) or a full one (rows 13 to 15). Needs Screen Recording;
                                      only --ask may prompt for it (row 16)
      note <row> [--run <id>] yes|no ["text"]
                                      record what you saw in a run of a row; the latest, unless --run
                                      names another. Rows 8K and 8P also need --space own|shared|unsure
      table                           print the results table from the run logs
      --help                          print this text

    safety, pin, ladder, cover, reveal and capture show a window. They need --display <uuid|D1|D2> and
    take --seconds N (5 to 300, default 60) and --policy accessory|regular (default accessory).
    Ways out: Control-Option-Command-Q, double-click, the time limit, Control-C, closing Terminal.

    Exit codes: 0 done, 1 failed or not measured, 2 usage or refused for safety, 3 permission missing.
    """

/// `arguments` without the program name.
public func parseArguments(_ arguments: [String]) throws(UsageError) -> Command {
    guard let name = arguments.first else { throw UsageError(message: "no command") }
    let rest = Array(arguments.dropFirst())
    switch name {
    case "--help", "displays", "table", "self-check":
        guard rest.isEmpty else { throw UsageError(message: "\(name) takes no arguments") }
        return name == "--help" ? .help : name == "displays" ? .displays : name == "table" ? .table : .selfCheck
    case "note":
        return try parseNote(rest)
    case "safety":
        let options = try Options(rest, allowed: ["--exit"] + windowOptions)
        return .safety(exit: try options.choice("--exit"), try options.window())
    case "pin":
        let options = try Options(rest, allowed: ["--step"] + windowOptions)
        return .pin(step: try options.choice("--step"), try options.window())
    case "ladder":
        let options = try Options(rest, allowed: ["--engine", "--level"] + windowOptions)
        return .ladder(
            try options.choice("--engine"), level: try options.number("--level", in: levels), try options.window())
    case "cover":
        let options = try Options(rest, allowed: ["--engine", "--level"] + windowOptions)
        return .cover(try options.choice("--engine"), level: try options.level(), try options.window())
    case "reveal":
        let options = try Options(rest, allowed: ["--engine", "--level", "--method", "--cycles"] + windowOptions)
        return .reveal(
            try options.choice("--engine"), level: try options.level(), try options.choice("--method"),
            cycles: try options.number("--cycles", in: 1...100) ?? 10, try options.window())
    case "capture":
        let options = try Options(
            rest, allowed: ["--engine", "--level", "--output"] + windowOptions, flags: ["--ask"])
        return .capture(
            try options.choice("--engine"), level: try options.level(),
            options["--output"] == nil ? .window : try options.choice("--output"), ask: options.has("--ask"),
            try options.window())
    default:
        throw UsageError(message: "unknown command \(name)")
    }
}

private let windowOptions = ["--display", "--seconds", "--policy"]
private let levels = 0...Int(Int32.max)

/// `--name value` pairs and flags without a value, each at most once, and the remaining values.
private struct Options {
    var values: [String] = []
    private var options: [String: String] = [:]
    private var set: Set<String> = []

    init(
        _ arguments: [String], allowed: [String], flags: [String] = [], values allowsValues: Bool = false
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

    func number(_ name: String, in range: ClosedRange<Int>) throws(UsageError) -> Int? {
        guard let text = options[name] else { return nil }
        guard let value = Int(text), range.contains(value) else {
            throw UsageError(message: "\(name) must be a number from \(range.lowerBound) to \(range.upperBound)")
        }
        return value
    }

    func level() throws(UsageError) -> Int {
        guard let level = try number("--level", in: levels) else { throw UsageError(message: "--level is required") }
        return level
    }

    func window() throws(UsageError) -> WindowOptions {
        guard let display = options["--display"] else { throw UsageError(message: "--display is required") }
        var limit = TimeLimit.standard
        if let seconds = try number("--seconds", in: TimeLimit.allowed) {
            guard let given = TimeLimit(seconds: seconds) else { throw UsageError(message: "--seconds out of range") }
            limit = given
        }
        return WindowOptions(
            display: display, limit: limit, policy: options["--policy"] == nil ? .accessory : try choice("--policy"))
    }
}

/// The UUID of the display named by `name`: an alias counts in the order of `displays`.
public func displayUUID(_ name: String, in displays: [Display]) -> String? {
    displays.enumerated().first { "D\($0.offset + 1)" == name || $0.element.uuid == name.uppercased() }?.element.uuid
}

private func parseNote(_ arguments: [String]) throws(UsageError) -> Command {
    let options = try Options(arguments, allowed: ["--run", "--space"], values: true)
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
    let space = options["--space"].flatMap(Space.init(rawValue:))
    if row == "8K" || row == "8P" {
        guard space != nil else { throw UsageError(message: "row \(row) needs --space own, shared or unsure") }
    } else if options["--space"] != nil {
        throw UsageError(message: "--space is for rows 8K and 8P only")
    }
    return .note(
        row: row, yes: values[1] == "yes", text: values.count == 3 ? values[2] : "", run: options["--run"],
        space: space)
}
