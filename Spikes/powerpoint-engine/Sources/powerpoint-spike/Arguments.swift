import Foundation

enum Command: Equatable {
    case help
    case probe(ask: Bool)
    case open(deck: URL)
    case start(from: Int, type: ShowType, moveTo: Int?)
    case status
    case next(count: Int, every: Duration)
    case previous(count: Int, every: Duration)
    case burst(count: Int)
    case goto(Int)
    case notes(Int?)
    case endTest
    case export(format: ExportFormat, out: URL)
    case watch(seconds: Int)
    case stop
    case table
    case clicks(deck: URL)

    /// The subcommand as the table names it; the two export formats are measured apart.
    var name: String {
        switch self {
        case .help: "help"
        case .probe: "probe"
        case .open: "open"
        case .start: "start"
        case .status: "status"
        case .next: "next"
        case .previous: "previous"
        case .burst: "burst"
        case .goto: "goto"
        case .notes: "notes"
        case .endTest: "end-test"
        case .export(let format, _): "export \(format.rawValue)"
        case .watch: "watch"
        case .stop: "stop"
        case .table: "table"
        case .clicks: "clicks"
        }
    }
}

struct Invocation: Equatable {
    var command: Command
    /// `--timeout`, which replaces the default for every event of the run.
    var timeout: Duration?
}

struct UsageError: Error, Equatable {
    let message: String

    init(_ message: String) { self.message = message }
}

let usage = """
    powerpoint-spike: drives PowerPoint for Mac by Apple Events and measures it.

    Usage: powerpoint-spike <subcommand> [options]

      probe [--ask]                 version, running, consent; only --ask can show the prompt
      open <deck>                   open without activating; needs no other document open
      start [--from N] [--type speaker|window|kiosk] [--move-to <display>]
                                    set the show range and presenter view off, then run the show
      status                        read every position and state property once
      next [--count N] [--every ms]
      previous [--count N] [--every ms]
      burst [--count N]             send Next N times without pauses (default 5)
      goto <N>                      try each way of jumping to slide N during a show, until one times out
      notes [N]                     notes of slide N, or of the slide on screen
      end-test                      go to the last slide and press Next until the show ends
      export --as png|pdf --out <dir>
      watch --seconds N             print changes of windows and state
      stop                          end the show, leave the document open
      clicks <deck>                 click effects per slide, read from the file without PowerPoint
      table                         merge the run logs into the results table

    Options: --timeout <seconds>    replaces the default (2 s; 30 s open and start; 300 s export)
             --help

    Exit codes: 0 done, 1 command failed, 2 usage error, 3 permission missing.
    """

/// - Parameter directory: what relative paths are relative to.
func parse(_ arguments: [String], directory: URL) throws(UsageError) -> Invocation {
    if arguments.contains("--help") || arguments.first == "help" { return Invocation(command: .help) }
    guard let name = arguments.first else { throw UsageError("no subcommand") }

    let allowed: [String: (flags: Set<String>, values: Set<String>, positionals: ClosedRange<Int>)] = [
        "probe": (["--ask"], [], 0...0),
        "open": ([], [], 1...1),
        "start": ([], ["--from", "--type", "--move-to"], 0...0),
        "status": ([], [], 0...0),
        "next": ([], ["--count", "--every"], 0...0),
        "previous": ([], ["--count", "--every"], 0...0),
        "burst": ([], ["--count"], 0...0),
        "goto": ([], [], 1...1),
        "notes": ([], [], 0...1),
        "end-test": ([], [], 0...0),
        "export": ([], ["--as", "--out"], 0...0),
        "watch": ([], ["--seconds"], 0...0),
        "stop": ([], [], 0...0),
        "table": ([], [], 0...0),
        "clicks": ([], [], 1...1),
    ]
    guard let shape = allowed[name] else { throw UsageError("unknown subcommand: \(name)") }

    var positionals: [String] = []
    var flags: Set<String> = []
    var values: [String: String] = [:]
    var rest = arguments.dropFirst().makeIterator()
    while let argument = rest.next() {
        if !argument.hasPrefix("--") {
            positionals.append(argument)
        } else if shape.flags.contains(argument) {
            flags.insert(argument)
        } else if shape.values.contains(argument) || argument == "--timeout" {
            guard let value = rest.next(), !value.hasPrefix("--") else {
                throw UsageError("\(argument) needs a value")
            }
            values[argument] = value
        } else {
            throw UsageError("unknown option for \(name): \(argument)")
        }
    }
    guard shape.positionals.contains(positionals.count) else {
        throw UsageError("wrong number of arguments for \(name)")
    }

    func number(_ text: String, _ what: String, atLeast minimum: Int = 1) throws(UsageError) -> Int {
        guard let number = Int(text), number >= minimum else {
            throw UsageError("\(what) must be a whole number of at least \(minimum), not \(text)")
        }
        return number
    }
    func option(_ key: String, default fallback: Int, atLeast minimum: Int = 1) throws(UsageError) -> Int {
        guard let text = values[key] else { return fallback }
        return try number(text, key, atLeast: minimum)
    }
    func required(_ key: String) throws(UsageError) -> String {
        guard let value = values[key] else { throw UsageError("\(name) needs \(key)") }
        return value
    }
    func path(_ text: String) -> URL {
        URL(filePath: text, relativeTo: directory).absoluteURL
    }
    func deck() throws(UsageError) -> URL {
        let url = path(positionals[0])
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(
            atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
        guard exists, !isDirectory.boolValue else { throw UsageError("no such file: \(positionals[0])") }
        return url
    }

    var timeout: Duration?
    if let text = values["--timeout"] {
        guard let seconds = Double(text), seconds > 0, seconds <= 3600 else {
            throw UsageError("--timeout must be seconds between 0 and 3600, not \(text)")
        }
        timeout = .seconds(seconds)
    }

    let command: Command
    switch name {
    case "probe": command = .probe(ask: flags.contains("--ask"))
    case "open": command = .open(deck: try deck())
    case "clicks": command = .clicks(deck: try deck())
    case "start":
        var type = ShowType.speaker
        if let text = values["--type"] {
            guard let chosen = ShowType(rawValue: text) else {
                throw UsageError("--type must be speaker, window or kiosk, not \(text)")
            }
            type = chosen
        }
        var moveTo: Int?
        if let text = values["--move-to"] { moveTo = try number(text, "--move-to") }
        command = .start(from: try option("--from", default: 1), type: type, moveTo: moveTo)
    case "status": command = .status
    case "next", "previous":
        let count = try option("--count", default: 1)
        let every = Duration.milliseconds(try option("--every", default: 0, atLeast: 0))
        command = name == "next" ? .next(count: count, every: every) : .previous(count: count, every: every)
    case "burst": command = .burst(count: try option("--count", default: 5))
    case "goto": command = .goto(try number(positionals[0], "the slide number"))
    case "notes":
        var slide: Int?
        if let text = positionals.first { slide = try number(text, "the slide number") }
        command = .notes(slide)
    case "end-test": command = .endTest
    case "export":
        let text = try required("--as")
        guard let format = ExportFormat(rawValue: text) else {
            throw UsageError("--as must be png or pdf, not \(text)")
        }
        command = .export(format: format, out: path(try required("--out")))
    case "watch": command = .watch(seconds: try number(try required("--seconds"), "--seconds"))
    case "stop": command = .stop
    default: command = .table
    }
    return Invocation(command: command, timeout: timeout)
}
