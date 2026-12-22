// `safety`, `pin`, `ladder`, `cover`, `reveal` and `capture` show a window (WindowCommands.swift); the
// others never do. No command sends an Apple Event. Only `capture` needs a permission: Screen Recording.
import CoreGraphics
import Foundation
import OutputWindowKit

/// `runs/` next to Package.swift, wherever the tool is started from.
let runs = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "runs", directoryHint: .isDirectory)

let commandName = CommandLine.arguments.dropFirst().first ?? ""

func printError(_ text: String) {
    // Fails without a crash if Terminal is gone.
    try? FileHandle.standardError.write(contentsOf: Data((text + "\n").utf8))
}

@MainActor
func run(_ command: Command) throws -> Int32 {
    switch command {
    case .help:
        print(usage)
    case .displays:
        return listDisplays()
    case .selfCheck:
        return selfCheck()
    case .safety, .pin, .ladder, .cover, .reveal, .capture:
        return try runWindowCommand(command)
    case .note(let row, let yes, let text, let judged, let space):
        let record: Record
        let records = try RunLog.read(directory: runs).records
        do {
            record = try ownerNote(row: row, run: judged, yes: yes, space: space, text: text, records: records)
        } catch NoteRefusal.noRun {
            printError("row \(row) has no run yet: measure first, then note")
            return 1
        } catch NoteRefusal.unknownRun {
            printError("row \(row) has no run with that id")
            return 1
        }
        // Row 0: the tool's result comes from this process, once the one with the window has ended.
        // All windows are asked for, not only visible ones: a dead process has none.
        let proof =
            row == "0"
            ? exitResult(run: record.run, records: records) { id in windowList(.optionAll).contains { $0.id == id } }
            : nil
        let log = try RunLog(directory: runs, command: "note")
        if let proof { try log.append(proof) }
        try log.append(record)
        let condition = record.condition.name.isEmpty ? "none" : record.condition.name
        let level = record.condition.level.map { " @\($0)" } ?? ""
        print("noted row \(row), condition \(condition)\(level), run \(record.run): \(yes ? "yes" : "no")")
        if let proof, let passed = proof.tool { print("tool: \(passed ? "passed" : "failed"), \(proof.note)") }
        if proof == nil, !hasResult(row: row, run: record.run, records: records) {
            printError("warning: that run gave no result, so this answer does not count; name another with --run")
        }
    case .table:
        let (records, unreadableLines) = try RunLog.read(directory: runs)
        print(resultsTable(records), terminator: "")
        if unreadableLines > 0 { printError("\(unreadableLines) unreadable log lines were skipped") }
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
