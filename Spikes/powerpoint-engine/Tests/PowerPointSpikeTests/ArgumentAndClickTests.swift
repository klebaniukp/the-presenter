import Foundation
import Testing

@testable import powerpoint_spike

private let here = URL(filePath: #filePath).deletingLastPathComponent()
private let fixture = here.appending(path: "Fixtures/clicks")
/// Any existing file stands in for a deck.
private let existing = "ArgumentAndClickTests.swift"

// MARK: - Arguments

private let valid: [([String], Command)] = [
    (["--help"], .help),
    (["next", "--help"], .help),
    (["probe"], .probe(ask: false)),
    (["probe", "--ask"], .probe(ask: true)),
    (["open", existing], .open(deck: here.appending(path: existing))),
    (["start"], .start(from: 1, type: .speaker, moveTo: nil)),
    (["start", "--from", "3", "--type", "window", "--move-to", "2"], .start(from: 3, type: .window, moveTo: 2)),
    (["status"], .status),
    (["next"], .next(count: 1, every: .zero)),
    (["next", "--count", "12", "--every", "1500"], .next(count: 12, every: .milliseconds(1500))),
    (["previous", "--count", "3"], .previous(count: 3, every: .zero)),
    (["burst"], .burst(count: 5)),
    (["burst", "--count", "7"], .burst(count: 7)),
    (["goto", "4"], .goto(4)),
    (["notes"], .notes(nil)),
    (["notes", "2"], .notes(2)),
    (["end-test"], .endTest),
    (["export", "--as", "pdf", "--out", "out"], .export(format: .pdf, out: here.appending(path: "out"))),
    (["watch", "--seconds", "30"], .watch(seconds: 30)),
    (["stop"], .stop),
    (["table"], .table),
    (["clicks", existing], .clicks(deck: here.appending(path: existing))),
]

@Test(arguments: valid) func parsesAValidLine(_ arguments: [String], _ expected: Command) throws {
    let parsed = try parse(arguments, directory: here.appending(path: "", directoryHint: .isDirectory))
    #expect(parsed.timeout == nil)
    // Paths are compared as text: the URLs differ in how they remember their base.
    switch (parsed.command, expected) {
    case (.open(let got), .open(let want)), (.clicks(let got), .clicks(let want)):
        #expect(got.path == want.path)
    case (.export(let format, let got), .export(let wantedFormat, let want)):
        #expect(format == wantedFormat)
        #expect(got.path == want.path)
    default:
        #expect(parsed.command == expected)
    }
}

@Test func parsesTheTimeoutInSeconds() throws {
    #expect(try parse(["status", "--timeout", "0.5"], directory: here).timeout == .milliseconds(500))
}

@Test(arguments: [
    [], ["jump"], ["next", "--count"], ["next", "--count", "0"], ["next", "--count", "two"],
    ["next", "--every", "-1"], ["next", "3"], ["goto"], ["goto", "0"], ["goto", "x"], ["notes", "1", "2"],
    ["start", "--from", "1.5"], ["start", "--type", "presenter"], ["start", "--move-to", "0"],
    ["status", "--ask"], ["export", "--as", "png"], ["export", "--out", "o"],
    ["export", "--as", "gif", "--out", "o"], ["watch"], ["watch", "--seconds", "soon"],
    ["status", "--timeout", "0"], ["status", "--timeout", "-2"], ["status", "--timeout", "inf"],
])
func rejectsABadLine(_ arguments: [String]) {
    #expect(throws: UsageError.self) { try parse(arguments, directory: here) }
}

@Test(arguments: [["open", "missing.pptx"], ["clicks", "missing.pptx"], ["open", "Fixtures"]])
func rejectsAMissingFile(_ arguments: [String]) {
    #expect(throws: UsageError("no such file: \(arguments[1])")) { try parse(arguments, directory: here) }
}

// MARK: - clicks

private let expectedSlides = [
    SlideClicks(number: 1, clicks: 3, hidden: false),  // and one on a shape trigger
    SlideClicks(number: 2, clicks: 0, hidden: false),  // no timing at all
    SlideClicks(number: 3, clicks: 0, hidden: false),  // only "with previous" and "after previous"
    SlideClicks(number: 4, clicks: 2, hidden: true),
    SlideClicks(number: 5, clicks: 1, hidden: false),  // written twice, as Choice and Fallback
]

@Test func countsClickEffectsInPresentationOrder() throws {
    #expect(try ClickCounter.count(package: fixture) == expectedSlides)
}

/// The fixture zipped into a deck with a name that a wildcard-matching tool would trip over.
private func zippedFixture(in folder: URL) throws -> URL {
    let deck = folder.appending(path: "Talk [final] *.pptx")
    let zip = Process()
    zip.executableURL = URL(filePath: "/usr/bin/zip")
    zip.currentDirectoryURL = fixture
    zip.arguments = ["-q", "-r", deck.path(percentEncoded: false), "ppt"]
    try zip.run()
    zip.waitUntilExit()
    #expect(zip.terminationStatus == 0)
    return deck
}

@Test func countsFromAPptxFile() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ppt-spike-clicks-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let deck = try zippedFixture(in: folder)

    #expect(try ClickCounter.count(deck: deck) == expectedSlides)

    let app = FakePowerPoint()
    #expect(app.run(.clicks(deck: deck)) == 0)
    #expect(app.output.first == "slide 1: 3 click effect(s)")
    #expect(app.printed.contains("slide 4: 2 click effect(s) (hidden)"))
    #expect(app.printed.contains("visible slides: 4, click effects on them: 4"))
    #expect(app.note("14", "clicks").contains("1: 3, 2: 0, 3: 0, 4 (hidden): 2, 5: 1"))
    #expect(app.sender.sent.isEmpty)
}

@Test func aFileThatIsNotAPresentationIsAnError() {
    let app = FakePowerPoint()
    #expect(app.run(.clicks(deck: here.appending(path: existing))) == 1)
    #expect(app.printed.contains("error: cannot count clicks"))
}
