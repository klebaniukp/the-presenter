// Only `--help`, `table` and `note` are built. None of them opens a device or needs a permission.
import ClickerKit
import Foundation

/// `runs/` next to Package.swift, wherever the tool is started from.
let runs = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "runs", directoryHint: .isDirectory)

func printError(_ text: String) {
    // Fails without a crash if Terminal is gone.
    try? FileHandle.standardError.write(contentsOf: Data((text + "\n").utf8))
}

func run(_ command: Command) throws -> Int32 {
    if geteuid() == 0, !command.allowedAsRoot {
        printError("refused: only seize may run under sudo")
        return 2
    }
    switch command {
    case .help:
        print(usage)
    case .table:
        let (records, unreadableLines) = try RunLog.read(directory: runs)
        print(resultsTable(records), terminator: "")
        if unreadableLines > 0 { printError("\(unreadableLines) unreadable log lines were skipped") }
    case .note(let row, let yes, let judged, let pressed, let text):
        let records = try RunLog.read(directory: runs).records
        let record: Record
        do {
            record = try ownerNote(row: row, run: judged, yes: yes, pressed: pressed, text: text, records: records)
        } catch NoteRefusal.noRun {
            printError("row \(row) has no run yet: measure first, then note")
            return 1
        } catch NoteRefusal.unknownRun {
            printError("row \(row) has no run with that id")
            return 1
        }
        try RunLog(directory: runs, command: "note").append(record)
        print("noted row \(row), condition \(record.condition.name), run \(record.run): \(yes ? "yes" : "no")")
        if !hasResult(row: row, run: record.run, records: records) {
            printError("warning: that run gave no result, so this answer does not count; name another with --run")
        } else if row == "6", yes, pressed == nil {
            printError("warning: row 6 counts only with --pressed N")
        }
    case .list, .selfCheck, .access, .learn, .exits, .listen, .seize, .tap:
        printError("this command is not built yet")
        return 2
    }
    return 0
}

do {
    let command = try parseArguments(Array(CommandLine.arguments.dropFirst()))
    exit(try run(command))
} catch let error as UsageError {
    printError("\(error.message)\n\(usage)")
    exit(2)
} catch {
    printError("\(error)")
    exit(1)
}
