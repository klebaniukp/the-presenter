import Foundation
import Testing

@testable import OutputWindowKit

private let madeUpUUID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"

private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "output-window-tests-\(UUID().uuidString)")
}

@Test(arguments: [
    (NSHomeDirectory() + "/Decks/talk.key", "talk.key"),
    ("opened /Volumes/Stick/Client Name/talk.key", "opened talk.key"),
    ("file:///private/tmp/secret/talk.key", "talk.key"),
    ("Macintosh HD:Users:someone:talk.key", "talk.key"),
    ("display \(madeUpUUID) left", "display (uuid) left"),
    ("\(madeUpUUID.lowercased())", "(uuid)"),
    ("slide 1/2 on D2", "slide 1/2 on D2"),
])
func recordsKeepNoDirectoryAndNoUUID(text: String, expected: String) throws {
    let record = Record(row: "1", run: "a", condition: Condition(name: text), numbers: [text: 1], note: text)
    #expect(record.note == expected)
    #expect(record.condition.name == expected)
    #expect(record.numbers == [expected: 1])
}

/// The table groups by condition name, so scrubbing must not change a real one.
@Test(arguments: resultRows.flatMap(\.conditions))
func conditionNamesSurviveScrubbing(name: String) {
    #expect(Record(row: "1", run: "a", condition: Condition(name: name)).condition.name == name)
}

@Test func theLogLineKeepsNoDirectoryAndNoUUID() throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let log = try RunLog(directory: directory, command: "note")
    let text = "\(NSHomeDirectory())/Decks/talk.key \(madeUpUUID)"
    try log.append(Record(row: text, run: text, condition: Condition(name: text), owner: true, note: text))
    let line = try String(contentsOf: directory.appending(path: "\(log.id).jsonl"), encoding: .utf8)
    #expect(!line.contains("Decks"))
    #expect(!line.contains(NSHomeDirectory()))
    #expect(!line.contains(madeUpUUID))
}

@Test func theLogReadsBackAndCountsACutLine() throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    #expect(try RunLog.read(directory: directory).records.isEmpty)

    let log = try RunLog(directory: directory, command: "note")
    let record = Record(
        time: Date(timeIntervalSince1970: 1_800_000_000.125), row: "8K", run: log.id,
        condition: Condition(name: "accessory/order", level: 1000), tool: true, space: .own,
        numbers: ["ms": 12.5], note: "back")
    try log.append(record)
    try Data("{\"row\":".utf8).write(to: directory.appending(path: "zz-cut.jsonl"))

    let read = try RunLog.read(directory: directory)
    #expect(read.records == [record])
    #expect(read.unreadableLines == 1)
}

private func note(
    _ row: String, _ yes: Bool, _ text: String = "", run: String? = nil, space: Space? = nil
) -> Command {
    .note(row: row, yes: yes, text: text, run: run, space: space)
}

@Test(arguments: [
    (["--help"], Command.help),
    (["displays"], .displays),
    (["table"], .table),
    (["note", "0", "yes"], note("0", true)),
    (["note", "10P", "no", "a flash | twice"], note("10P", false, "a flash | twice")),
    (["note", "3", "--run", "r1", "yes"], note("3", true, run: "r1")),
    (["note", "3", "yes", "fine", "--run", "r1"], note("3", true, "fine", run: "r1")),
    (["note", "8K", "yes", "--space", "own"], note("8K", true, space: .own)),
    (["note", "8P", "--space", "unsure", "no", "small"], note("8P", false, "small", space: .unsure)),
])
func argumentsAreParsed(arguments: [String], expected: Command) throws {
    #expect(try parseArguments(arguments) == expected)
}

@Test(arguments: [
    [], ["help"], ["self-check"], ["safety"], ["capture"],
    ["displays", "--all"], ["table", "x"], ["--help", "x"],
    ["note"], ["note", "1"], ["note", "12", "yes"], ["note", "8k", "yes"], ["note", "1", "maybe"],
    ["note", "1", "yes", "two", "texts"], ["note", "1", "yes", "--run"],
    ["note", "1", "--run", "a", "--run", "b", "yes"],
    ["note", "8K", "yes"], ["note", "8P", "no"], ["note", "8K", "yes", "--space", "both"],
    ["note", "8K", "yes", "--space"], ["note", "9K", "yes", "--space", "own"], ["note", "1", "yes", "--space", "x"],
])
func wrongArgumentsAreRefused(arguments: [String]) {
    #expect(throws: UsageError.self) { try parseArguments(arguments) }
}
