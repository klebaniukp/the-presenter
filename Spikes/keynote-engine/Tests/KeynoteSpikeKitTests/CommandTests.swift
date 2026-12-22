import EngineKit
import EngineKitTesting
import struct EngineKit.AppleEvent  // CoreServices has a type of the same name
import Foundation
import Testing

@testable import KeynoteSpikeKit

private let denied = AEFailure(code: -1743), notAsked = AEFailure(code: -1744)

private func row(_ id: String, in keynote: FakeKeynote) -> ResultRow {
    resultRows(from: keynote.records).first { $0.id == id }!
}

// MARK: Preconditions

@Test("Nothing is sent when Keynote is not running", arguments: [
    "probe", "start", "status", "next", "previous", "burst", "goto 2", "notes", "end-test",
    "export --as png --out out", "stop", "freeze on",
])
func notRunning(line: String) {
    let keynote = FakeKeynote()
    keynote.pid = nil
    #expect(keynote.run(with: line) == ExitCode.failed)
    #expect(keynote.sender.sent.isEmpty)
    #expect(keynote.opened.isEmpty)
}

@Test("Missing permission ends with exit 3 and the settings path, without a retry", arguments: [
    "probe", "open K1.key", "start", "status", "next", "previous", "burst", "goto 2", "notes", "end-test",
    "export --as png --out out", "watch --seconds 1", "stop", "freeze on",
])
func permissionMissing(line: String) {
    let keynote = FakeKeynote()
    for name in ["read version", "read document count", "set frozen"] {
        keynote.overrides[name] = { _ in .fail(notAsked) }
    }
    if line.hasPrefix("open") { keynote.pid = nil }
    let folder = Folder()
    _ = folder.file("K1.key")
    #expect(keynote.run(with: line, in: folder.url) == ExitCode.permission)
    #expect(keynote.sender.sent.count == 1)
    #expect(keynote.text.contains("Privacy & Security > Automation"))
}

extension FakeKeynote {
    fileprivate func run(with line: String, in directory: URL = URL(filePath: "/nowhere/")) -> Int32 {
        KeynoteSpikeKit.run(
            arguments: line.split(separator: " ").map(String.init), directory: directory, environment: environment)
    }
}

@Test("No document, no command", arguments: ["start", "next", "burst", "goto 2", "stop", "end-test", "notes"])
func noDocument(line: String) {
    let keynote = FakeKeynote()
    keynote.documents = 0
    #expect(keynote.run(with: line) == ExitCode.failed)
    #expect(keynote.commands.isEmpty)
}

// MARK: probe

@Test func probeGrantedAsksTheOwnerAboutAttribution() {
    let keynote = FakeKeynote()
    #expect(keynote.run("probe") == ExitCode.done)
    #expect(keynote.sentNames == ["read version"])
    #expect(keynote.askingSender.sent.isEmpty)
    #expect(row("0", in: keynote).verdict == .ask)
}

@Test func onlyProbeAskUsesTheSenderThatMayPrompt() {
    let keynote = FakeKeynote()
    #expect(keynote.run("probe", "--ask") == ExitCode.done)
    #expect(keynote.askingSender.sent == [Keynote.version])
    #expect(keynote.sender.sent.isEmpty)
}

@Test("Probe without permission", arguments: [(notAsked, Verdict.notRun), (denied, .no)])
func probeDenied(failure: AEFailure, verdict: Verdict) {
    let keynote = FakeKeynote()
    keynote.overrides["read version"] = { _ in .fail(failure) }
    #expect(keynote.run("probe") == ExitCode.permission)
    #expect(row("0", in: keynote).verdict == verdict)
}

// MARK: open

@Test func openLaunchesAndWaitsForTheDocument() {
    let keynote = FakeKeynote()
    (keynote.pid, keynote.documents) = (nil, 0)
    let folder = Folder()
    let deck = folder.file("K1.key")
    #expect(keynote.run("open", "K1.key", in: folder.url) == ExitCode.done)
    #expect(keynote.opened.map(\.lastPathComponent) == [deck.lastPathComponent])
    #expect(row("1", in: keynote).verdict == .works)
    #expect(row("11", in: keynote).verdict == .works)
    #expect(keynote.records(row: "1").first?.file == "K1.key")
}

@Test func openRefusesWhileAnotherDocumentIsOpen() {
    let keynote = FakeKeynote()
    let folder = Folder()
    _ = folder.file("K1.key")
    #expect(keynote.run("open", "K1.key", in: folder.url) == ExitCode.failed)
    #expect(keynote.opened.isEmpty)
}

@Test func openThatListsNothingGoesIntoRows1And12() {
    let keynote = FakeKeynote()
    (keynote.documents, keynote.documentAppearsOnOpen) = (0, false)
    let folder = Folder()
    _ = folder.file("K1.key")
    #expect(keynote.run("open", "K1.key", in: folder.url) == ExitCode.failed)
    #expect(row("1", in: keynote).verdict == .no)
    #expect(row("12", in: keynote).verdict == .ask)
}

// MARK: start and status

@Test func startSendsSlideOneAndFindsTheShowWindow() {
    let keynote = FakeKeynote()
    #expect(keynote.run("start") == ExitCode.done)
    #expect(keynote.commands == ["start"])
    #expect(keynote.sender.sent.contains(Keynote.start(from: 1)))
    #expect(row("2", in: keynote).verdict == .works)
    #expect(row("3", in: keynote).note.contains("display 1 of 1 (main)"))
    #expect(keynote.records(row: "5").count == 1)
}

@Test func startFromTheSavedSlideProvesNothing() {
    let keynote = FakeKeynote()
    keynote.position = 1
    #expect(keynote.run("start") == ExitCode.done)
    #expect(row("2", in: keynote).verdict == .ask)
}

@Test("Start is refused", arguments: [("start --from 9", false), ("start", true)])
func startRefused(line: String, playing: Bool) {
    let keynote = FakeKeynote()
    keynote.playing = playing
    #expect(keynote.run(with: line) == ExitCode.failed)
    #expect(keynote.commands.isEmpty)
}

@Test func timedOutStartIsNotSentAgain() {
    let keynote = FakeKeynote()
    keynote.overrides["start"] = { _ in .timeOut }
    #expect(keynote.run("start", "--timeout", "0.01") == ExitCode.failed)
    #expect(keynote.commands == ["start"])
    #expect(row("2", in: keynote).verdict == .ask)
    #expect(row("12", in: keynote).note.contains("no reply to start"))
}

@Test func statusReadsPastAnUnknownProperty() {
    let keynote = FakeKeynote()
    keynote.overrides["read playing"] = { _ in .fail(AEFailure(code: -1728)) }
    #expect(keynote.run("status") == ExitCode.done)
    #expect(keynote.sentNames.contains("read auto restart"))
    #expect(keynote.commands.isEmpty)
    #expect(row("5", in: keynote).note.contains("slide number 2, slide count 3"))
}

@Test func statusStopsAtATimeout() {
    let keynote = FakeKeynote()
    keynote.overrides["read slide number"] = { _ in .timeOut }
    #expect(keynote.run("status", "--timeout", "0.01") == ExitCode.failed)
    #expect(keynote.sentNames.last == "read slide number")
}

@Test func statusWithoutADocumentReadsOnlyTheApplication() {
    let keynote = FakeKeynote()
    keynote.documents = 0
    #expect(keynote.run("status") == ExitCode.done)
    #expect(keynote.sentNames == [
        "read document count", "read playing", "read slide switcher visible", "read frozen",
    ])
}

// MARK: next, previous, burst

@Test func nextRecordsTheChangeOfSlide() {
    let keynote = FakeKeynote()
    keynote.startShow(at: 1)
    #expect(keynote.run("next", "--count", "2", "--every", "1500") == ExitCode.done)
    #expect(keynote.commands == ["show next", "show next"])
    #expect(keynote.position == 3)
    #expect(keynote.pauses.count == 1)
    #expect(keynote.records(row: "4").map { $0.details["slides"] } == ["slide 1 to 2", "slide 2 to 3"])
    #expect(keynote.records(row: "4").allSatisfy { $0.effectLagMilliseconds != nil })
    #expect(keynote.records(row: "5").count == 2)
}

@Test func nextOnABuildReportsNoChangeAndNotSuccess() {
    let keynote = FakeKeynote()
    keynote.builds = [1, 0]
    keynote.startShow(at: 1)
    #expect(keynote.run("next") == ExitCode.done)
    #expect(keynote.text.contains("same slide 1, no change within"))
    #expect(keynote.records(row: "4").first?.effectLagMilliseconds == nil)
    #expect(row("4", in: keynote).verdict == .ask)
}

@Test("Both ways of addressing", arguments: [
    ("next --via application", Keynote.showNext(via: .application)),
    ("previous", Keynote.showPrevious(via: .document)),
    ("previous --via application", Keynote.showPrevious(via: .application)),
])
func addressing(line: String, event: AppleEvent) {
    let keynote = FakeKeynote()
    keynote.startShow(at: 2)
    #expect(keynote.run(with: line) == ExitCode.done)
    #expect(keynote.sender.sent.filter { !$0.name.hasPrefix("read ") } == [event])
}

@Test func timedOutNextStopsTheSequenceAndReadsThePosition() {
    let keynote = FakeKeynote()
    keynote.startShow(at: 1)
    keynote.overrides["show next"] = { _ in .timeOut }
    #expect(keynote.run("next", "--count", "3", "--timeout", "0.01") == ExitCode.failed)
    #expect(keynote.commands == ["show next"])
    #expect(keynote.sentNames.last == "read slide number")
    #expect(row("12", in: keynote).verdict == .ask)
}

@Test func focusTakenByKeynoteIsAFailureOfRow11() {
    let keynote = FakeKeynote()
    keynote.startShow(at: 1)
    keynote.overrides["show next"] = { [unowned keynote] _ in
        keynote.front = FrontmostApp(pid: FakeKeynote.pid, name: "Keynote")
        return .reply(.none)
    }
    #expect(keynote.run("next") == ExitCode.done)
    #expect(row("11", in: keynote).verdict == .no)
}

@Test func keynoteInFrontSaysNothingAboutFocus() {
    let keynote = FakeKeynote()
    keynote.front = FrontmostApp(pid: FakeKeynote.pid, name: "Keynote")
    keynote.startShow(at: 1)
    #expect(keynote.run("next") == ExitCode.done)
    #expect(row("11", in: keynote).verdict == .notRun)
}

@Test func burstSendsBackToBack() {
    let keynote = FakeKeynote()
    keynote.builds = Array(repeating: 0, count: 8)
    keynote.startShow(at: 1)
    #expect(keynote.run("burst") == ExitCode.done)
    let sent = keynote.sentNames
    let first = sent.firstIndex(of: "burst show next")!
    #expect(Array(sent[first..<(first + 5)]) == Array(repeating: "burst show next", count: 5))
    #expect(keynote.position == 6)
    #expect(row("4", in: keynote).note.contains("slide 1 to 6"))
    #expect(row("4", in: keynote).numbers.contains("n=5"))
}

@Test func burstStopsAtTheFirstFailure() {
    let keynote = FakeKeynote()
    keynote.overrides["burst show next"] = { _ in .fail(AEFailure(code: -1708)) }
    #expect(keynote.run("burst") == ExitCode.failed)
    #expect(keynote.commands == ["burst show next"])
    #expect(row("4", in: keynote).verdict == .no)
}

// MARK: goto

@Test func gotoWorksWithTheShowCommand() {
    let keynote = FakeKeynote()
    keynote.startShow(at: 1)
    #expect(keynote.run("goto", "3") == ExitCode.done)
    #expect(keynote.commands == ["show"])
    #expect(keynote.text.contains("Worked: `show`"))
    #expect(row("6", in: keynote).verdict == .works)
}

@Test("The switcher is the second way", arguments: [
    (1, 3, "move slide switcher forward"), (3, 1, "move slide switcher backward"),
])
func gotoUsesTheSwitcher(from: Int, to: Int, move: String) {
    let keynote = FakeKeynote()
    keynote.showCommandJumps = false
    keynote.startShow(at: from)
    #expect(keynote.run("goto", "\(to)") == ExitCode.done)
    #expect(keynote.commands == ["show", "show slide switcher", move, move, "accept slide switcher"])
    #expect(keynote.position == to)
    #expect(row("6", in: keynote).verdict == .caveat)
}

@Test func gotoCancelsTheSwitcherWhenAStepFails() {
    let keynote = FakeKeynote()
    keynote.showCommandJumps = false
    keynote.startShow(at: 1)
    keynote.overrides["move slide switcher forward"] = { _ in .fail(AEFailure(code: -1708)) }
    #expect(keynote.run("goto", "3") == ExitCode.failed)
    #expect(keynote.commands.last == "cancel slide switcher")
    #expect(keynote.switcher == nil)
}

@Test func aTimedOutSwitcherIsStillCancelled() {
    let keynote = FakeKeynote()
    keynote.showCommandJumps = false
    keynote.startShow(at: 1)
    keynote.overrides["show slide switcher"] = { _ in .timeOut }
    #expect(keynote.run("goto", "3", "--timeout", "0.01") == ExitCode.failed)
    #expect(keynote.commands == ["show", "show slide switcher", "cancel slide switcher"])
}

@Test func gotoTriesNothingElseAfterATimeout() {
    let keynote = FakeKeynote()
    keynote.startShow(at: 1)
    keynote.overrides["show"] = { _ in .timeOut }
    #expect(keynote.run("goto", "3", "--timeout", "0.01") == ExitCode.failed)
    #expect(keynote.commands == ["show"])
}

@Test("goto is refused", arguments: [("goto 2", false), ("goto 9", true), ("goto 1", true)])
func gotoRefused(line: String, playing: Bool) {
    let keynote = FakeKeynote()
    keynote.position = 1
    keynote.playing = playing
    #expect(keynote.run(with: line) == ExitCode.failed)
    #expect(keynote.commands.isEmpty)
}

// MARK: notes

@Test("Notes length and start, never logged", arguments: [
    ("notes 1", "Slide 1 notes: 0 characters: "),
    ("notes 2", "Slide 2 notes: 6 characters: note 2"),
    ("notes", "Slide 3 notes: 60 characters: secret line secret line secret line secr"),
])
func notes(line: String, output: String) {
    let keynote = FakeKeynote()
    keynote.position = 3
    keynote.notes = [2: "note 2", 3: String(repeating: "secret line\n", count: 5)]
    #expect(keynote.run(with: line) == ExitCode.done)
    #expect(keynote.output.contains(output))
    #expect(row("7", in: keynote).verdict == .works)
    #expect(!keynote.records.contains { $0.details.values.joined().contains("secret") })
}

@Test func aMissingNotesReplyIsAnEmptyString() {
    let keynote = FakeKeynote()
    keynote.overrides["read presenter notes"] = { _ in .reply(.none) }
    #expect(keynote.run("notes") == ExitCode.done)
    #expect(keynote.text.contains("0 characters"))
}

@Test func notesOfADeckWithoutSlides() {
    let keynote = FakeKeynote()
    keynote.builds = []
    #expect(keynote.run("notes") == ExitCode.done)
    #expect(keynote.text.contains("0 slides"))
}

// MARK: stop and freeze

@Test("Stop, both ways", arguments: [("stop", "stop"), ("stop --via application", "stop slideshow (application)")])
func stop(line: String, event: String) {
    let keynote = FakeKeynote()
    keynote.startShow(at: 1)
    #expect(keynote.run(with: line) == ExitCode.done)
    #expect(keynote.commands == [event])
    #expect(row("8", in: keynote).verdict == .works)
}

@Test func stopThatChangesNothingIsNotSuccess() {
    let keynote = FakeKeynote()
    keynote.startShow(at: 1)
    keynote.overrides["stop"] = { _ in .reply(.none) }
    #expect(keynote.run("stop") == ExitCode.done)
    #expect(row("8", in: keynote).verdict == .ask)
    #expect(keynote.text.contains("still playing"))
}

@Test func freezeSetsAndReadsBack() {
    let keynote = FakeKeynote()
    #expect(keynote.run("freeze", "on") == ExitCode.done)
    #expect(keynote.commands == ["set frozen"])
    #expect(keynote.text.contains("frozen now reads true"))
}

// MARK: end-test

@Test("The end is seen by state, by window loss, or both", arguments: [
    (true, false, "`playing` false after", "show window still on screen"),
    (false, true, "`playing` never read false", "show window gone after"),
    (true, true, "`playing` false after", "show window gone after"),
])
func endTestEnds(clearsPlaying: Bool, closesWindow: Bool, state: String, window: String) {
    let keynote = FakeKeynote()
    keynote.builds = [0, 0, 2]
    (keynote.endClearsPlaying, keynote.endClosesWindow) = (clearsPlaying, closesWindow)
    #expect(keynote.run("end-test") == ExitCode.done)
    #expect(keynote.commands == ["start", "show next", "show next", "show next"])
    #expect(row("9", in: keynote).verdict == .works)
    #expect(row("9", in: keynote).note.contains("ended after press 3: \(state)"))
    #expect(row("9", in: keynote).note.contains(window))
}

@Test func endTestGivesUpAfter30Presses() {
    let keynote = FakeKeynote()
    keynote.neverEnds = true
    #expect(keynote.run("end-test") == ExitCode.failed)
    #expect(keynote.commands == ["start"] + Array(repeating: "show next", count: 30))
    #expect(row("9", in: keynote).verdict == .no)
    #expect(row("9", in: keynote).note.contains("no end seen after 30 presses"))
}

@Test func endTestStopsARunningShowAndStartsAtTheLastSlideThatIsNotSkipped() {
    let keynote = FakeKeynote()
    keynote.skipped = [3]
    keynote.startShow(at: 1)
    #expect(keynote.run("end-test") == ExitCode.done)
    #expect(keynote.commands == ["stop", "start", "show next"])
    #expect(keynote.sender.sent.contains(Keynote.start(from: 2)))
}

@Test func endTestSendsNoMoreAfterATimeout() {
    let keynote = FakeKeynote()
    keynote.overrides["show next"] = { _ in .timeOut }
    #expect(keynote.run("end-test", "--timeout", "0.01") == ExitCode.failed)
    #expect(keynote.commands == ["start", "show next"])
    #expect(row("9", in: keynote).verdict == .ask)
}

@Test func endTestPressesNothingWhenTheShowDoesNotStart() {
    let keynote = FakeKeynote()
    keynote.overrides["start"] = { _ in .reply(.none) }
    #expect(keynote.run("end-test") == ExitCode.failed)
    #expect(keynote.commands == ["start"])
}

@Test func keynoteQuittingDuringEndTestIsNotAnEndOfShow() {
    let keynote = FakeKeynote()
    keynote.overrides["show next"] = { [unowned keynote] _ in
        keynote.pid = nil
        return .reply(.none)
    }
    #expect(keynote.run("end-test") == ExitCode.failed)
    #expect(row("9", in: keynote).verdict == .ask)
    #expect(row("9", in: keynote).note.contains("Keynote quit after press 1"))
}

// MARK: export

@Test("Export counts what is on disk", arguments: [
    ("png", "3 file(s), 3 image(s) or page(s), first 1x1 px"),
    ("pdf", "1 file(s), 3 image(s) or page(s), first 640x360 pt"),
])
func export(format: String, found: String) {
    let keynote = FakeKeynote()
    let folder = Folder()
    #expect(keynote.run("export", "--as", format, "--out", "out", in: folder.url) == ExitCode.done)
    #expect(row("10", in: keynote).verdict == .works)
    #expect(row("10", in: keynote).note.contains(found))
    #expect(keynote.records(row: "10").first?.file == (format == "png" ? "png" : "deck.pdf"))
}

@Test func exportNeverWritesOverWhatIsThere() {
    let keynote = FakeKeynote()
    let folder = Folder()
    _ = folder.file("deck.pdf")
    #expect(keynote.run("export", "--as", "pdf", "--out", ".", in: folder.url) == ExitCode.failed)
    #expect(keynote.commands.isEmpty)
}

@Test func failedExportIsReported() {
    let keynote = FakeKeynote()
    keynote.overrides["export png"] = { _ in .fail(AEFailure(code: -54)) }
    let folder = Folder()
    #expect(keynote.run("export", "--as", "png", "--out", "out", in: folder.url) == ExitCode.failed)
    #expect(row("10", in: keynote).verdict == .no)
}

// MARK: watch

@Test func watchPrintsChangesAndNoticesTheAppQuitting() {
    let keynote = FakeKeynote()
    keynote.startShow(at: 1)
    var reads = 0
    keynote.overrides["read playing"] = { [unowned keynote] _ in
        reads += 1
        if reads == 3 { keynote.pid = nil }
        return .reply(.bool(true))
    }
    #expect(keynote.run("watch", "--seconds", "1") == ExitCode.done)
    #expect(keynote.text.contains("running false"))
    #expect(keynote.records.contains { $0.command == "watch: app gone" && $0.row == "9" })
    #expect(row("12", in: keynote).note.contains("change(s) in 1 s"))
    #expect(keynote.commands.isEmpty)
}

@Test func watchCountsRepliesThatStop() {
    let keynote = FakeKeynote()
    var reads = 0
    keynote.overrides["read document count"] = { _ in
        reads += 1
        return reads > 2 ? .timeOut : .reply(.int(1))
    }
    #expect(keynote.run("watch", "--seconds", "1", "--timeout", "0.01") == ExitCode.done)
    #expect(row("12", in: keynote).note.contains("replies stopped 1 time(s)"))
}
