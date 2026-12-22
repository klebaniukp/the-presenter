public enum Command: Equatable, Sendable {
    case help, displays, table
    case note(row: String, yes: Bool, text: String, run: String?, space: Space?)
}

public struct UsageError: Error, Equatable {
    public let message: String
}

public let usage = """
    usage: output-spike <command>
      displays                        list the connected displays
      note <row> [--run <id>] yes|no ["text"]
                                      record what you saw in a run of a row; the latest, unless --run
                                      names another. Rows 8K and 8P also need --space own|shared|unsure
      table                           print the results table from the run logs
      --help                          print this text

    Exit codes: 0 done, 1 failed, 2 usage.
    """

/// `arguments` without the program name.
public func parseArguments(_ arguments: [String]) throws(UsageError) -> Command {
    guard let name = arguments.first else { throw UsageError(message: "no command") }
    let rest = arguments.dropFirst()
    switch name {
    case "--help", "displays", "table":
        guard rest.isEmpty else { throw UsageError(message: "\(name) takes no arguments") }
        return name == "--help" ? .help : name == "displays" ? .displays : .table
    case "note":
        return try parseNote(Array(rest))
    default:
        throw UsageError(message: "unknown command \(name)")
    }
}

private func parseNote(_ arguments: [String]) throws(UsageError) -> Command {
    var values: [String] = []
    var options: [String: String] = [:]
    var remaining = arguments[...]
    while let argument = remaining.popFirst() {
        guard argument == "--run" || argument == "--space" else {
            values.append(argument)
            continue
        }
        guard options[argument] == nil, let value = remaining.popFirst() else {
            throw UsageError(message: "\(argument) needs one value, once")
        }
        options[argument] = value
    }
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
