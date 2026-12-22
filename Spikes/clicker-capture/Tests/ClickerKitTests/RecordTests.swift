import Foundation
import Testing

@testable import ClickerKit

private let madeUpUUID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"

private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "clicker-capture-tests-\(UUID().uuidString)")
}

private let plain = Condition(clicker: "C1", transport: "USB", route: "seized/control-c", env: "none")

@Test(arguments: [
    (NSHomeDirectory() + "/Decks/talk.key", "talk.key"),
    ("opened /Volumes/Stick/Client Name/talk.key", "opened talk.key"),
    ("file:///private/tmp/secret/talk.key", "talk.key"),
    ("Macintosh HD:Users:someone:talk.key", "talk.key"),
    ("device \(madeUpUUID) left", "device (uuid) left"),
    ("\(madeUpUUID.lowercased())", "(uuid)"),
    ("pressed 1/2 times", "pressed 1/2 times"),
])
func recordsKeepNoDirectoryAndNoUUID(text: String, expected: String) {
    let record = Record(
        row: "1", run: "a", condition: Condition(clicker: text, transport: text, route: text, env: text),
        numbers: [text: 1], note: text)
    #expect(record.note == expected)
    #expect(record.condition == Condition(clicker: expected, transport: expected, route: expected, env: expected))
    #expect(record.numbers == [expected: 1])
}

/// The table groups by condition, so scrubbing must not change a real one.
@Test(arguments: resultRows.flatMap(\.routes) + ["Bluetooth Low Energy", "karabiner"])
func conditionNamesSurviveScrubbing(name: String) {
    let condition = Condition(clicker: name, transport: name, route: name, env: name)
    #expect(Record(row: "1", run: "a", condition: condition).condition == condition)
}

@Test func theLogLineKeepsNoDirectoryAndNoUUID() throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let log = try RunLog(directory: directory, command: "note")
    let text = "\(NSHomeDirectory())/Decks/talk.key \(madeUpUUID)"
    try log.append(
        Record(
            row: text, run: text, condition: Condition(clicker: text, transport: text, route: text, env: text),
            owner: true, note: text))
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
        time: Date(timeIntervalSince1970: 1_800_000_000.125), row: "0", run: log.id, condition: plain, tool: true,
        fired: .controlC, numbers: ["ms": 12.5], note: "back")
    try log.append(record)
    try Data("{\"row\":".utf8).write(to: directory.appending(path: "zz-cut.jsonl"))

    let read = try RunLog.read(directory: directory)
    #expect(read.records == [record])
    #expect(read.unreadableLines == 1)
}

@Test func theLogRefusesALinkedFolder() throws {
    let base = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: base) }
    let target = base.appending(path: "elsewhere")
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    let link = base.appending(path: "runs", directoryHint: .isDirectory)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

    #expect(throws: (any Error).self) { try RunLog(directory: link, command: "seize") }
    #expect(try FileManager.default.contentsOfDirectory(atPath: target.path(percentEncoded: false)).isEmpty)
}

struct SudoCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var user: uid_t = 0
    var environment = ["SUDO_UID": "501", "SUDO_GID": "20"]
    var expected: [UInt32]?
}

@Test(arguments: [
    SudoCase(testDescription: "under sudo", expected: [501, 20]),
    SudoCase(testDescription: "not root", user: 501),
    SudoCase(testDescription: "root without sudo", environment: [:]),
    SudoCase(testDescription: "sudo from root", environment: ["SUDO_UID": "0"]),
    SudoCase(testDescription: "not a number", environment: ["SUDO_UID": "owner"]),
    SudoCase(testDescription: "no group", environment: ["SUDO_UID": "501"], expected: [501, .max]),
])
func logsBelongToWhoRanSudo(_ test: SudoCase) {
    let owner = sudoOwner(effectiveUser: test.user, environment: test.environment)
    #expect(owner.map { [$0.user, $0.group] } == test.expected)
}
