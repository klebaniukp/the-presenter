// `learn`, `exits`, `listen` and `seize` open devices (Commands.swift); the others never do. `tap` is not
// built yet. Only `access --ask` can prompt for a permission.
import ClickerKit
import Foundation
import SpikeRun

/// `runs/` next to Package.swift, wherever the tool is started from.
let runs = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "runs", directoryHint: .isDirectory)

func printError(_ text: String) {
    // Fails without a crash if Terminal is gone.
    try? FileHandle.standardError.write(contentsOf: Data((text + "\n").utf8))
}

@MainActor func run(_ command: Command) throws -> Int32 {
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
        // Row 0: the tool's result comes from this process, once the one with the clicker has ended.
        let proof = row == "0" ? checkExit(run: record.run, records: records) : nil
        let log = try RunLog(directory: runs, command: "note")
        if let proof { try log.append(proof) }
        try log.append(record)
        print("noted row \(row), condition \(record.condition.name), run \(record.run): \(yes ? "yes" : "no")")
        if let proof {
            let result = proof.tool.map { $0 ? "passed" : "failed" } ?? "not measured"
            print("tool: \(result), \(proof.note)")
        }
        if !hasResult(row: row, run: record.run, records: records + [proof].compactMap(\.self)) {
            printError("warning: that run gave no result, so this answer does not count; name another with --run")
        } else if row == "6", yes, pressed == nil {
            printError("warning: row 6 counts only with --pressed N")
        }
    case .list(let elements):
        listDevices(elements: elements)
    case .selfCheck:
        return selfCheck()
    case .access(let ask):
        return showAccess(ask: ask)
    case .learn, .exits, .listen, .seize:
        return try runCapture(command, runs: runs)
    case .tap:
        printError("this command is not built yet")
        return 2
    }
    return 0
}

// Before anything else: a crash must end the process at once.
SystemExits.endCrashesAtOnce()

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
