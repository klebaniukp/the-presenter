import Foundation
import Testing
@testable import EngineKit

@Test func tableEscapesPipesBackslashesAndLineBreaks() {
    let rows = [
        ResultRow(id: "4", capability: "Next | previous", verdict: .caveat, numbers: "n=1", note: "a\\|b\nc"),
        ResultRow(id: "8", capability: "Stop"),
    ]
    #expect(markdownTable(rows) == #"""
        | Id | Capability | Verdict | Numbers | Note |
        |---|---|---|---|---|
        | 4 | Next \| previous | works with caveat | n=1 | a\\\|b c |
        | 8 | Stop | not run |  |  |

        """#)
}

@Test(arguments: [
    ("/Users/someone/Client Decks/K1.key", "K1.key"),
    ("can't open “/Users/someone/Client Decks/K1.key”.", "can't open “K1.key”."),
    ("file:///Users/someone/Client%20Decks/K1.key", "K1.key"),
    ("~/Client/K1.key", "K1.key"),
    ("Macintosh HD:Users:someone:Client:K1.key", "K1.key"),
    ("/Users/someone/a b/K1.key to /Volumes/USB/out", "out"),
    ("slide 1/2, 3 ms", "slide 1/2, 3 ms"),
    ("error -1728: no such slide", "error -1728: no such slide"),
])
func directoriesAreRemovedFromText(text: String, expected: String) {
    #expect(withoutDirectories(text) == expected)
}

@Test func homeDirectoryNameIsRemoved() {
    #expect(withoutDirectories("in \(NSHomeDirectory())") == "in ~")
    #expect(withoutDirectories("\(NSHomeDirectory())/Decks/K1.key") == "K1.key")
}

@Test func logKeepsRecordsButNoDirectories() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "engine-kit-\(UUID().uuidString)/runs")
    defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
    #expect(try RunLog.read(directory: directory).records.isEmpty)

    let deck = URL(filePath: "/Users/someone/Client Decks/K1.key")
    let failure = AEFailure(code: -1728, message: "can't open \(deck.path())")
    let failed = LogRecord(
        sample: Sample(command: "open \(deck.path())", reply: .milliseconds(12), failure: failure),
        row: "1", verdict: .no, file: deck, details: ["out": "/Users/someone/Client Decks/out"])
    let moved = LogRecord(command: "show next", row: "4", effectLag: .milliseconds(40), details: ["slide": "3"])
    let log = try RunLog(directory: directory, name: "open")
    try log.append(failed)
    try log.append(moved)

    let text = try String(contentsOf: log.url, encoding: .utf8)
    #expect(!text.contains("/") && !text.contains("someone") && !text.contains("Client"))

    // A run interrupted in the middle of a line loses only that line.
    let handle = try FileHandle(forWritingTo: log.url)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data("{\"comm".utf8))
    try handle.close()
    let (records, unreadableLines) = try RunLog.read(directory: directory)
    #expect(unreadableLines == 1)
    #expect(records.map(\.command) == ["open K1.key", "show next"])
    #expect(records.first?.file == "K1.key")
    #expect(records.first?.verdict == .no)
    #expect(records.first?.replyMilliseconds == 12)
    #expect(records.first?.failure?.code == -1728)
    #expect(records.last?.effectLagMilliseconds == 40)
    #expect(records.last?.details == ["slide": "3"])
}
