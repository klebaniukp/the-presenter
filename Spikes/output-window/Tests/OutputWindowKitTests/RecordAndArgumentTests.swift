import CoreGraphics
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

private func window(_ display: String, seconds: Int = 60, policy: Policy = .accessory) -> WindowOptions {
    WindowOptions(display: display, limit: TimeLimit(seconds: seconds) ?? .standard, policy: policy)
}

@Test(arguments: [
    (["--help"], Command.help),
    (["displays"], .displays),
    (["table"], .table),
    (["self-check"], .selfCheck),
    (
        ["safety", "--exit", "control-c", "--display", "D1", "--seconds", "5"],
        .safety(exit: .controlC, window("D1", seconds: 5))
    ),
    (
        ["pin", "--display", "D2", "--policy", "regular", "--step", "replug-port"],
        .pin(step: .replugPort, window("D2", policy: .regular))
    ),
    (["ladder", "--engine", "keynote", "--display", "D1"], .ladder(.keynote, level: nil, window("D1"))),
    (
        ["ladder", "--engine", "powerpoint", "--level", "1000", "--display", "D1", "--seconds", "300"],
        .ladder(.powerpoint, level: 1000, window("D1", seconds: 300))
    ),
    (["cover", "--engine", "keynote", "--level", "25", "--display", "D1"], .cover(.keynote, level: 25, window("D1"))),
    (
        ["reveal", "--engine", "keynote", "--level", "25", "--method", "fade", "--display", "D1"],
        .reveal(.keynote, level: 25, .fade, cycles: 10, window("D1"))
    ),
    (
        ["reveal", "--engine", "keynote", "--level", "25", "--method", "order", "--cycles", "2", "--display", "D1"],
        .reveal(.keynote, level: 25, .order, cycles: 2, window("D1"))
    ),
    (
        ["capture", "--engine", "keynote", "--level", "1000", "--display", "D1"],
        .capture(.keynote, level: 1000, .window, ask: false, window("D1"))
    ),
    (
        ["capture", "--ask", "--engine", "powerpoint", "--output", "cover", "--level", "25", "--display", "D2"],
        .capture(.powerpoint, level: 25, .cover, ask: true, window("D2"))
    ),
    (
        ["capture", "--engine", "keynote", "--level", "25", "--output", "window", "--display", "D1", "--ask"],
        .capture(.keynote, level: 25, .window, ask: true, window("D1"))
    ),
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
    [], ["help"], ["safety"], ["capture"],
    ["displays", "--all"], ["table", "x"], ["--help", "x"],
    ["self-check", "x"], ["safety", "--display", "D1"], ["safety", "--exit", "door", "--display", "D1"],
    ["pin", "--step", "still"], ["pin", "--step", "still", "--display", "D1", "x"],
    ["pin", "--step", "still", "--display", "D1", "--seconds"],
    ["pin", "--step", "still", "--display", "D1", "--seconds", "never"],
    ["pin", "--step", "still", "--display", "D1", "--policy", "hidden"],
    ["ladder", "--display", "D1"], ["ladder", "--engine", "keynote", "--display", "D1", "--level", "-1"],
    ["cover", "--engine", "keynote", "--display", "D1"],
    ["reveal", "--engine", "keynote", "--level", "25", "--display", "D1"],
    ["reveal", "--engine", "keynote", "--level", "25", "--method", "fade", "--display", "D1", "--cycles", "0"],
    ["capture", "--engine", "keynote", "--display", "D1"], ["capture", "--level", "25", "--display", "D1"],
    ["capture", "--engine", "keynote", "--level", "25"],
    ["capture", "--engine", "keynote", "--level", "25", "--display", "D1", "--output", "screen"],
    ["capture", "--engine", "keynote", "--level", "25", "--display", "D1", "--ask", "yes"],
    ["capture", "--engine", "keynote", "--level", "25", "--display", "D1", "--ask", "--ask"],
    ["cover", "--engine", "keynote", "--level", "25", "--display", "D1", "--ask"],
    ["note"], ["note", "1"], ["note", "12", "yes"], ["note", "8k", "yes"], ["note", "1", "maybe"],
    ["note", "1", "yes", "two", "texts"], ["note", "1", "yes", "--run"],
    ["note", "1", "--run", "a", "--run", "b", "yes"],
    ["note", "8K", "yes"], ["note", "8P", "no"], ["note", "8K", "yes", "--space", "both"],
    ["note", "8K", "yes", "--space"], ["note", "9K", "yes", "--space", "own"], ["note", "1", "yes", "--space", "x"],
])
func wrongArgumentsAreRefused(arguments: [String]) {
    #expect(throws: UsageError.self) { try parseArguments(arguments) }
}

@Test func displaysAreNamedByAliasOrUUID() {
    let displays = [
        Display(id: 1, uuid: madeUpUUID, bounds: .zero, mirrored: false),
        Display(id: 2, uuid: "B", bounds: .zero, mirrored: false),
    ]
    #expect(displayUUID("D1", in: displays) == madeUpUUID)
    #expect(displayUUID("D2", in: displays) == "B")
    #expect(displayUUID(madeUpUUID.lowercased(), in: displays) == madeUpUUID)
    #expect(displayUUID("D3", in: displays) == nil)
    #expect(displayUUID("", in: displays) == nil)
}
