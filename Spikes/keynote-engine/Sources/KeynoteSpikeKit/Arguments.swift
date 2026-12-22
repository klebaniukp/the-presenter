import Foundation

/// `next` and `previous`: one event per press.
public struct Presses: Equatable, Sendable {
    public var count: Int
    /// Time from one press to the next, if waiting for the effect took less.
    public var every: Duration
    public var via: Via

    public init(count: Int = 1, every: Duration = .seconds(1), via: Via = .document) {
        self.count = count
        self.every = every
        self.via = via
    }
}

public enum Subcommand: Equatable, Sendable {
    case probe(ask: Bool)
    case open(deck: URL)
    case start(from: Int)
    case status
    case next(Presses)
    case previous(Presses)
    case burst(count: Int, via: Via)
    case goTo(slide: Int)
    case notes(slide: Int?)
    case endTest(via: Via)
    case export(format: ExportFormat, out: URL, allStages: Bool)
    case watch(seconds: Int)
    case stop(via: Via)
    case freeze(on: Bool)
    case table
}

public enum ParsedArguments: Equatable, Sendable {
    case help
    case run(Subcommand, timeout: Duration?)
}

public struct UsageError: Error, Equatable {
    public let message: String
}

public let usage = """
    keynote-spike: spike S2, drives Keynote by Apple Events and measures it.
    It launches Keynote only in `open`, and never quits it, saves or closes a document.

    Usage: keynote-spike <subcommand> [options]

      probe [--ask]                        version, running and consent state (only --ask can prompt)
      open <deck>                          open without activation (needs no other open document)
      start [--from N]                     start the show from slide N (default 1)
      status                               read every position and state property
      next [--count N] [--every ms] [--via document|application]
      previous [--count N] [--every ms] [--via document|application]
      burst [--count N] [--via ...]        N presses back to back (default 5)
          next, previous, burst and goto need a running show: `playing` true, or a window covering
          a whole display. next, previous and burst stop when it is seen to end.
          A press that moved the slide is watched for 1 s for that, so --every below that is not met.
      goto N                               try each way of jumping to slide N during a show
      notes [N]                            presenter notes of slide N (default: the current slide)
      end-test [--via ...]                 start at the last slide, send Next until the show ends
      export --as png|pdf --out <dir> [--all-stages]
      watch --seconds N                    print changes of windows and state
      stop [--via ...]                     stop the show, leave the document open
      freeze on|off                        set the hidden `frozen` property
      table                                merge the run logs into the results table

    Options: --timeout <seconds> replaces the default timeout of every event
    (2 s reads and commands, 30 s open and start, 300 s export).
    A command that timed out is never sent again.

    Exit codes: 0 done, 1 command failed, 2 usage error, 3 permission missing.
    """

public let subcommandNames = [
    "probe", "open", "start", "status", "next", "previous", "burst", "goto", "notes", "end-test",
    "export", "watch", "stop", "freeze", "table",
]

private let maxPresses = 500

public func parseArguments(
    _ arguments: [String], directory: URL,
    fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
) throws(UsageError) -> ParsedArguments {
    if arguments.contains("--help") || arguments.contains("-h") || arguments.first == "help" { return .help }
    guard let name = arguments.first else { throw UsageError(message: "no subcommand") }
    guard subcommandNames.contains(name) else { throw UsageError(message: "unknown subcommand: \(name)") }

    var rest = try Options(arguments.dropFirst())
    let timeout = try rest.number("--timeout", as: Double.self, in: 0.001...3600).map { Duration.seconds($0) }

    func via() throws(UsageError) -> Via {
        try rest.choice("--via", of: Via.self) ?? .document
    }
    func presses() throws(UsageError) -> Presses {
        var presses = Presses(via: try via())
        if let count = try rest.number("--count", as: Int.self, in: 1...maxPresses) { presses.count = count }
        if let every = try rest.number("--every", as: Int.self, in: 0...60_000) { presses.every = .milliseconds(every) }
        return presses
    }
    func path(_ text: String) -> URL {
        URL(filePath: text, relativeTo: directory).absoluteURL.standardizedFileURL
    }

    let command: Subcommand
    switch name {
    case "probe": command = .probe(ask: rest.flag("--ask"))
    case "open":
        let text = try rest.positional("a deck file")
        let deck = path(text)
        guard fileExists(deck) else { throw UsageError(message: "no such file: \(text)") }
        command = .open(deck: deck)
    case "start": command = .start(from: try rest.number("--from", as: Int.self, in: 1...100_000) ?? 1)
    case "status": command = .status
    case "next": command = .next(try presses())
    case "previous": command = .previous(try presses())
    case "burst":
        command = .burst(
            count: try rest.number("--count", as: Int.self, in: 1...maxPresses) ?? 5, via: try via())
    case "goto":
        command = .goTo(slide: try slideNumber(rest.positional("a slide number")))
    case "notes":
        if let text = rest.optionalPositional() {
            command = .notes(slide: try slideNumber(text))
        } else {
            command = .notes(slide: nil)
        }
    case "end-test": command = .endTest(via: try via())
    case "export":
        guard let format = try rest.choice("--as", of: ExportFormat.self) else {
            throw UsageError(message: "export needs --as png|pdf")
        }
        guard let out = rest.value("--out") else { throw UsageError(message: "export needs --out <dir>") }
        command = .export(format: format, out: path(out), allStages: rest.flag("--all-stages"))
    case "watch":
        guard let seconds = try rest.number("--seconds", as: Int.self, in: 1...3600) else {
            throw UsageError(message: "watch needs --seconds N")
        }
        command = .watch(seconds: seconds)
    case "stop": command = .stop(via: try via())
    case "freeze":
        let state = try rest.positional("on or off")
        guard state == "on" || state == "off" else { throw UsageError(message: "freeze takes on or off") }
        command = .freeze(on: state == "on")
    default: command = .table
    }
    try rest.rejectLeftovers()
    return .run(command, timeout: timeout)
}

private func slideNumber(_ text: String) throws(UsageError) -> Int {
    guard let number = Int(text), number >= 1 else { throw UsageError(message: "not a slide number: \(text)") }
    return number
}

/// What follows the subcommand. Each reader takes what it uses; anything left over is an error.
private struct Options {
    private static let flagNames: Set = ["--ask", "--all-stages"]
    private static let valueNames: Set = [
        "--timeout", "--from", "--count", "--every", "--via", "--as", "--out", "--seconds",
    ]

    private var values: [String: String] = [:]
    private var flags: Set<String> = []
    private var positionals: [String] = []

    init(_ arguments: ArraySlice<String>) throws(UsageError) {
        var iterator = arguments.makeIterator()
        while let argument = iterator.next() {
            if Self.flagNames.contains(argument) {
                flags.insert(argument)
            } else if Self.valueNames.contains(argument) {
                guard let value = iterator.next(), !value.hasPrefix("--") else {
                    throw UsageError(message: "\(argument) needs a value")
                }
                guard values.updateValue(value, forKey: argument) == nil else {
                    throw UsageError(message: "\(argument) given twice")
                }
            } else if argument.hasPrefix("--") {
                throw UsageError(message: "unknown option: \(argument)")
            } else {
                positionals.append(argument)
            }
        }
    }

    mutating func flag(_ name: String) -> Bool {
        flags.remove(name) != nil
    }

    mutating func value(_ name: String) -> String? {
        values.removeValue(forKey: name)
    }

    mutating func number<N: LosslessStringConvertible & Comparable>(
        _ name: String, as type: N.Type, in range: ClosedRange<N>
    ) throws(UsageError) -> N? {
        guard let text = value(name) else { return nil }
        guard let number = N(text), range.contains(number) else {
            throw UsageError(message: "\(name) takes a number from \(range.lowerBound) to \(range.upperBound), not \(text)")
        }
        return number
    }

    mutating func choice<C: RawRepresentable & CaseIterable>(_ name: String, of type: C.Type) throws(UsageError) -> C?
    where C.RawValue == String {
        guard let text = value(name) else { return nil }
        guard let choice = C(rawValue: text) else {
            let choices = C.allCases.map(\.rawValue).joined(separator: "|")
            throw UsageError(message: "\(name) takes \(choices), not \(text)")
        }
        return choice
    }

    mutating func optionalPositional() -> String? {
        positionals.isEmpty ? nil : positionals.removeFirst()
    }

    mutating func positional(_ what: String) throws(UsageError) -> String {
        guard let value = optionalPositional() else { throw UsageError(message: "missing \(what)") }
        return value
    }

    func rejectLeftovers() throws(UsageError) {
        if let name = (Array(values.keys) + Array(flags)).sorted().first {
            throw UsageError(message: "\(name) does not apply to this subcommand")
        }
        if let extra = positionals.first { throw UsageError(message: "unexpected argument: \(extra)") }
    }
}
