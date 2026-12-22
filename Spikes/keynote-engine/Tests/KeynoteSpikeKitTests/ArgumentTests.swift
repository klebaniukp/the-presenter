import Foundation
import Testing

@testable import KeynoteSpikeKit

private let directory = URL(filePath: "/work/", directoryHint: .isDirectory)

private func parse(_ line: String) throws -> ParsedArguments {
    try parseArguments(
        line.split(separator: " ").map(String.init), directory: directory,
        fileExists: { $0.lastPathComponent == "K1.key" })
}

private func inWork(_ path: String) -> URL {
    URL(filePath: path, relativeTo: directory).absoluteURL.standardizedFileURL
}

@Test("Valid command lines", arguments: [
    ("probe", Subcommand.probe(ask: false)),
    ("probe --ask", .probe(ask: true)),
    ("open K1.key", .open(deck: inWork("K1.key"))),
    ("start", .start(from: 1)),
    ("start --from 4", .start(from: 4)),
    ("status", .status),
    ("next", .next(Presses())),
    ("next --count 12 --every 1500 --via application",
     .next(Presses(count: 12, every: .milliseconds(1500), via: .application))),
    ("previous --count 3", .previous(Presses(count: 3))),
    ("burst", .burst(count: 5, via: .document)),
    ("burst --count 8 --via application", .burst(count: 8, via: .application)),
    ("goto 4", .goTo(slide: 4)),
    ("notes", .notes(slide: nil)),
    ("notes 2", .notes(slide: 2)),
    ("end-test", .endTest(via: .document)),
    ("export --as png --out out", .export(format: .png, out: inWork("out"), allStages: false)),
    ("export --out out --as pdf --all-stages", .export(format: .pdf, out: inWork("out"), allStages: true)),
    ("watch --seconds 30", .watch(seconds: 30)),
    ("stop", .stop(via: .document)),
    ("stop --via application", .stop(via: .application)),
    ("freeze on", .freeze(on: true)),
    ("freeze off", .freeze(on: false)),
    ("table", .table),
])
func validArguments(line: String, expected: Subcommand) throws {
    #expect(try parse(line) == .run(expected, timeout: nil))
}

@Test func timeoutOptionIsInSeconds() throws {
    #expect(try parse("next --timeout 0.5") == .run(.next(Presses()), timeout: .milliseconds(500)))
}

@Test("Help", arguments: ["--help", "-h", "help", "next --help"])
func help(line: String) throws {
    #expect(try parse(line) == .help)
}

@Test("Usage errors", arguments: [
    ("", "no subcommand"),
    ("jump", "unknown subcommand: jump"),
    ("start --from zero", "--from takes a number"),
    ("start --from 0", "--from takes a number"),
    ("next --count -1", "--count takes a number"),
    ("next --count 501", "--count takes a number"),
    ("next --every 1.5", "--every takes a number"),
    ("next --timeout inf", "--timeout takes a number"),
    ("next --timeout", "--timeout needs a value"),
    ("next --count --every 5", "--count needs a value"),
    ("next --count 1 --count 2", "--count given twice"),
    ("next --via window", "--via takes document|application"),
    ("next --fast", "unknown option: --fast"),
    ("status --count 2", "--count does not apply"),
    ("status now", "unexpected argument: now"),
    ("open", "missing a deck file"),
    ("open missing.key", "no such file: missing.key"),
    ("goto", "missing a slide number"),
    ("goto x", "not a slide number: x"),
    ("notes 0", "not a slide number: 0"),
    ("export --out out", "export needs --as"),
    ("export --as png", "export needs --out"),
    ("export --as jpg --out out", "--as takes png|pdf"),
    ("watch", "watch needs --seconds"),
    ("freeze", "missing on or off"),
    ("freeze yes", "freeze takes on or off"),
])
func usageErrors(line: String, message: String) {
    #expect { try parse(line) } throws: { ($0 as? UsageError)?.message.contains(message) == true }
}

@Test func missingFileIsCheckedOnDisk() {
    let folder = Folder()
    _ = folder.file("K1.key")
    #expect(throws: Never.self) { try parseArguments(["open", "K1.key"], directory: folder.url) }
    #expect(throws: UsageError.self) { try parseArguments(["open", "K2.key"], directory: folder.url) }
}

@Test func helpNamesEverySubcommandAndSendsNothing() {
    let keynote = FakeKeynote()
    #expect(keynote.run("--help") == ExitCode.done)
    #expect(subcommandNames.allSatisfy { keynote.text.contains("\n  \($0)") })
    #expect(keynote.sender.sent.isEmpty)
}

@Test func usageErrorExitsWith2AndSendsNothing() {
    let keynote = FakeKeynote()
    #expect(keynote.run("next", "--count", "many") == ExitCode.usage)
    #expect(keynote.sender.sent.isEmpty)
}
