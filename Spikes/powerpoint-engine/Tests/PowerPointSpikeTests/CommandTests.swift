import EngineKit
import struct EngineKit.AppleEvent  // CoreServices has a type of the same name
import EngineKitTesting
import Foundation
import Testing

@testable import powerpoint_spike

private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ppt-spike-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private let next = "go to next slide"

// MARK: - probe and open

@Test func probeReportsAGrantedConsent() {
    let app = FakePowerPoint()
    #expect(app.run(.probe(ask: false)) == 0)
    #expect(app.printed.contains("PowerPoint version: 16.114.1"))
    #expect(app.printed.contains("consent: granted"))
    #expect(app.verdict("0", "probe") == .ask)
}

@Test(arguments: [-1744, -1743]) func missingPermissionExitsWithThreeAfterOneEvent(_ code: Int) {
    let app = FakePowerPoint()
    app.responses["get version"] = .fail(AEFailure(code: code))
    #expect(app.run(.probe(ask: false)) == 3)
    #expect(app.sender.sent.count == 1)
    #expect(app.printed.contains("Automation"))
    #expect(app.verdict("0", "probe") == nil)

    let asked = FakePowerPoint()
    asked.responses["get version"] = .fail(AEFailure(code: code))
    #expect(asked.run(.probe(ask: true)) == 3)
    #expect(asked.verdict("0", "probe") == .no)
}

@Test func probeSendsNothingWhenPowerPointIsNotRunning() {
    let app = FakePowerPoint()
    app.running = false
    #expect(app.run(.probe(ask: true)) == 1)
    #expect(app.sender.sent.isEmpty)
}

@Test(arguments: [true, false]) func openWaitsUntilTheDocumentIsListed(_ wasRunning: Bool) {
    let app = FakePowerPoint()
    app.running = wasRunning
    app.presentations = 0
    if !wasRunning { app.screen = [] }
    let deck = URL(filePath: "/private/folder-not-to-log/P1.pptx")
    #expect(app.run(.open(deck: deck)) == 0)
    #expect(app.opened == [deck])
    #expect(app.verdict("1", "open") == .works)
    #expect(app.verdict("11", "open") == .works)
    #expect(app.records.last { $0.row == "1" }?.file == "P1.pptx")
    #expect(!app.records.contains { "\($0)".contains("folder-not-to-log") })
}

@Test func openRefusesWhileAnotherDocumentIsOpen() {
    let app = FakePowerPoint()
    #expect(app.run(.open(deck: URL(filePath: "/tmp/P1.pptx"))) == 1)
    #expect(app.opened.isEmpty)
    #expect(app.printed.contains("close them first"))
}

@Test func openStopsAtOnceWhenConsentIsMissing() {
    let app = FakePowerPoint()
    app.running = false
    app.presentations = 0
    app.responses["count presentations"] = .fail(AEFailure(code: -1744))
    #expect(app.run(.open(deck: URL(filePath: "/tmp/P1.pptx"))) == 3)
}

// MARK: - start

@Test func startSetsTheShowUpBeforeRunningIt() {
    let app = FakePowerPoint()
    #expect(app.run(.start(from: 1, type: .speaker, moveTo: nil)) == 0)
    let sent = app.sender.sent.filter { $0.name.hasPrefix("set ") || $0.name == "run slide show" }.map(\.name)
    #expect(
        sent == [
            "set range type", "set starting slide", "set ending slide", "set show with presenter",
            "set show type", "run slide show",
        ])
    #expect(app.settings[Sdef.properties["show with presenter"]!] == .bool(false))
    #expect(app.settings[Sdef.properties["ending slide"]!] == .int(6))
    #expect(app.verdict("2", "start") == .works)
    #expect(app.verdict("3", "start") == .ask)
    #expect(app.records.contains { $0.row == "5" && $0.effectLagMilliseconds != nil })
    #expect(app.printed.contains("show is on display: 1 of 2"))
}

@Test func startMovesTheShowToTheOtherDisplay() {
    let app = FakePowerPoint()
    #expect(app.run(.start(from: 3, type: .window, moveTo: 2)) == 0)
    #expect(app.slide == 3)
    #expect(app.printed.contains("show is on display: 2 of 2"))
    #expect(app.note("3", "start").contains("moved to display 2"))
}

@Test func aShowWithoutANewWindowIsNotReportedAsAFailedMove() {
    let app = FakePowerPoint()
    // The reply arrives, but no show window appears and no slide can be read.
    app.responses["run slide show"] = .reply(.none)
    #expect(app.run(.start(from: 1, type: .speaker, moveTo: 2)) == 1)
    #expect(app.verdict("3", "start") == .caveat)
}

@Test func startWaitsForAShowThatIsSlowToAppear() {
    let app = FakePowerPoint()
    app.startDelay = .milliseconds(80)
    #expect(app.run(.start(from: 1, type: .speaker, moveTo: nil)) == 0)
    #expect(app.verdict("2", "start") == .works)
}

@Test func startOnTheWrongSlideIsAFailure() {
    let app = FakePowerPoint()
    app.startsOn = 4
    #expect(app.run(.start(from: 1, type: .speaker, moveTo: nil)) == 1)
    #expect(app.verdict("2", "start") == .no)
    #expect(app.printed.contains("slide index 4"))
}

@Test func startDoesNotRepeatARunThatTimedOut() {
    let app = FakePowerPoint()
    app.responses["run slide show"] = .timeOut
    #expect(app.run(.start(from: 1, type: .speaker, moveTo: nil)) == 1)
    #expect(app.count("run slide show") == 1)
    #expect(app.verdict("2", "start") == .no)
}

@Test(arguments: [(7, nil), (1, 3)] as [(Int, Int?)])
func startRefusesASlideOrDisplayThatDoesNotExist(_ from: Int, _ moveTo: Int?) {
    let app = FakePowerPoint()
    #expect(app.run(.start(from: from, type: .speaker, moveTo: moveTo)) == 1)
    #expect(app.count("run slide show") == 0)
}

@Test func startRefusesWhileAShowIsRunning() {
    let app = FakePowerPoint()
    app.startShow()
    #expect(app.run(.start(from: 1, type: .speaker, moveTo: nil)) == 1)
    #expect(app.count("set") == 0)
}

@Test func startWithADeckOfNoSlidesSaysSo() {
    let app = FakePowerPoint()
    app.slides = 0
    #expect(app.run(.start(from: 1, type: .speaker, moveTo: nil)) == 0)
    #expect(app.count("run slide show") == 0)
}

// MARK: - status

@Test func statusReadsEveryPropertyAndKeepsGoingPastAnUnknownOne() {
    let app = FakePowerPoint()
    app.startShow(on: 4)
    app.responses["get slide number"] = .fail(AEFailure(code: -1728))
    #expect(app.run(.status) == 0)
    #expect(app.printed.contains("slide state: running"))
    #expect(app.printed.contains("slide index: 4"))
    #expect(app.printed.contains("slide number: other (-1728)"))
    #expect(app.printed.contains("ending slide: "))
    #expect(app.verdict("5", "status") == .caveat)
    #expect(app.verdict("14", "print steps, slide 4") == .ask)
}

@Test func statusWithoutAShowIsNotAFailure() {
    let app = FakePowerPoint()
    #expect(app.run(.status) == 0)
    #expect(app.printed.contains("no slide show is running"))
    #expect(app.verdict("5", "status") == nil)
}

// MARK: - next, previous, burst

@Test func nextSendsOneEventPerPressAndSaysWhenTheSlideStays() {
    let app = FakePowerPoint()
    app.startShow(on: 2)
    app.builds[2] = 2
    #expect(app.run(.next(count: 3, every: .zero)) == 0)
    #expect(app.count(next) == 3)
    #expect(app.slide == 3)
    #expect(app.output.filter { $0.contains("same slide (no change") }.count == 2)
    #expect(app.verdict("4", "next") == .ask)
    #expect(app.verdict("11", "next") == .works)
}

@Test func previousGoesBack() {
    let app = FakePowerPoint()
    app.startShow(on: 4)
    #expect(app.run(.previous(count: 3, every: .milliseconds(1))) == 0)
    #expect(app.count("go to previous slide") == 3)
    #expect(app.count(next) == 0)
    #expect(app.slide == 1)
}

@Test func aNextThatTimesOutIsSentOnceAndEndsTheSeries() {
    let app = FakePowerPoint()
    app.startShow()
    app.responses[next] = .timeOut
    #expect(app.run(.next(count: 5, every: .zero)) == 1)
    #expect(app.count(next) == 1)
    #expect(app.verdict("4", "next") == .ask)
    #expect(app.verdict("11", "next") == .ask)
    #expect(app.printed.contains("not repeated"))
}

@Test func aNextThatMovedButNeverRepliedIsACaveat() {
    let app = FakePowerPoint()
    app.startShow()
    app.actsWithoutReplying = [next]
    #expect(app.run(.next(count: 5, every: .zero)) == 1)
    #expect(app.count(next) == 1)
    #expect(app.verdict("4", "next") == .caveat)
}

@Test func aPressIsTimedAgainstAStateReadJustBeforeIt() {
    let app = FakePowerPoint()
    app.startShow()
    app.effectTimeout = .milliseconds(500)
    app.effectDelay = .milliseconds(10)
    app.positionDelay = .milliseconds(5)
    #expect(app.run(.next(count: 5, every: .milliseconds(100))) == 0)
    let lags = app.records.filter { $0.row == "5" }.compactMap(\.effectLagMilliseconds)
    #expect(lags.count == 5)
    #expect(lags.allSatisfy { $0 >= 9 }, "a press was credited with a change it did not make: \(lags)")
    #expect(!app.printed.contains("same slide"))
    #expect(app.printed.contains("5 of 5 presses, slide 1 -> 6"))
}

@Test func nextStopsWhenTheShowEnds() {
    let app = FakePowerPoint()
    app.startShow(on: 6)
    #expect(app.run(.next(count: 4, every: .zero)) == 0)
    #expect(app.count(next) == 1)
    #expect(app.printed.contains("the show ended"))
}

@Test func nextWithoutAShowSendsNothing() {
    let app = FakePowerPoint()
    #expect(app.run(.next(count: 1, every: .zero)) == 1)
    #expect(app.count(next) == 0)
}

@Test func aFrontmostPowerPointIsNotCountedAsATestOfFocus() {
    let app = FakePowerPoint()
    app.startShow()
    app.frontmost = FrontmostApp(pid: fakePID, name: "PowerPoint")
    #expect(app.run(.next(count: 1, every: .zero)) == 0)
    #expect(app.verdict("11", "next") == nil)
}

@Test func aStolenFocusIsReported() {
    let app = FakePowerPoint()
    app.presentations = 0
    // PowerPoint comes forward when its window shows up.
    app.onLook = {
        if !app.opened.isEmpty { app.frontmost = FrontmostApp(pid: fakePID, name: "PowerPoint") }
    }
    #expect(app.run(.open(deck: URL(filePath: "/tmp/P1.pptx"))) == 0)
    #expect(app.verdict("11", "open") == .no)
}

@Test func aReadThatFailsIsNotAChange() {
    let before = ShowState(windows: 1, state: "running", position: nil, slide: 2)
    #expect(!ShowState(windows: 1, state: nil, position: 2, slide: nil).changed(from: before))
    #expect(ShowState(windows: 0).changed(from: before))
}

@Test func burstSendsAllPressesWithoutReadingInBetween() {
    let app = FakePowerPoint()
    app.startShow()
    #expect(app.run(.burst(count: 5)) == 0)
    let sent = app.sender.sent.map(\.name)
    let first = sent.firstIndex(of: next)!
    #expect(sent[first..<(first + 5)].allSatisfy { $0 == next })
    #expect(app.count(next) == 5)
    #expect(app.printed.contains("5 asked, 5 replied, slide 1 -> 6"))
    #expect(app.verdict("4", "burst") == .ask)
}

@Test func burstStopsAtATimeout() {
    let app = FakePowerPoint()
    app.startShow()
    app.responses[next] = .timeOut
    #expect(app.run(.burst(count: 5)) == 1)
    #expect(app.count(next) == 1)
    #expect(app.verdict("4", "burst") == .ask)
    #expect(app.verdict("11", "burst") == .ask)
}

// MARK: - goto, stop, notes

@Test(arguments: [
    ([Sdef.showView], Verdict.works, 1, Int32(0)),
    ([Sdef.documentView], Verdict.caveat, 2, Int32(0)),
    ([], Verdict.no, 2, Int32(1)),
] as [([ObjectSpecifier], Verdict, Int, Int32)])
func gotoTriesEachWayUntilOneWorks(_ views: [ObjectSpecifier], _ verdict: Verdict, _ tries: Int, _ exit: Int32) {
    let app = FakePowerPoint()
    app.startShow()
    app.gotoViews = views
    #expect(app.run(.goto(4)) == exit)
    #expect(app.count("go to slide") == tries)
    #expect(app.verdict("6", "goto") == verdict)
    #expect(app.verdict("11", "goto") == (verdict == .no ? .ask : .works))
}

@Test(arguments: [true, false]) func gotoStopsAfterATimeoutAndCreditsNothing(_ runsLate: Bool) {
    let app = FakePowerPoint()
    app.startShow()
    app.intercept = { event in
        guard event.name == "go to slide" else { return nil }
        guard event.direct == .object(Sdef.showView) else { return .fail(AEFailure(code: -1708)) }
        if runsLate { _ = app.carryOut(event) }
        return .timeOut
    }
    #expect(app.run(.goto(4)) == 1)
    #expect(app.count("go to slide") == 1)
    #expect(app.verdict("6", "goto") == .ask)
}

@Test func gotoDoesNotCreditAnEventThatFailed() {
    let app = FakePowerPoint()
    app.startShow()
    app.intercept = { event in
        guard event.name == "go to slide" else { return nil }
        _ = app.carryOut(event)
        return .fail(AEFailure(code: -1708))
    }
    #expect(app.run(.goto(4)) == 1)
    #expect(app.count("go to slide") == 1)
    #expect(app.verdict("6", "goto") == .ask)
}

@Test func gotoTheSlideOnScreenProvesNothing() {
    let app = FakePowerPoint()
    app.startShow(on: 4)
    #expect(app.run(.goto(4)) == 1)
    #expect(app.count("go to slide") == 0)
}

@Test func stopEndsTheShowAndLeavesTheDocument() {
    let app = FakePowerPoint()
    app.startShow()
    #expect(app.run(.stop) == 0)
    #expect(app.count("exit slide show") == 1)
    #expect(app.verdict("8", "stop") == .works)
    #expect(app.presentations == 1)
}

@Test func stopThatLeavesTheWindowIsAFailure() {
    let app = FakePowerPoint()
    app.startShow()
    app.responses["exit slide show"] = .reply(.none)
    #expect(app.run(.stop) == 1)
    #expect(app.verdict("8", "stop") == .no)
    #expect(app.verdict("11", "stop") == .ask)
}

@Test func notesPrintsTheStartOfTheTextAndLogsOnlyItsLength() {
    let app = FakePowerPoint()
    app.notesText = "Say thanks to the sponsor\rthen hand over to the next speaker, please"
    #expect(app.run(.notes(2)) == 0)
    #expect(app.printed.contains("slide 2 notes: \(app.notesText.count) characters"))
    #expect(app.output.last == "Say thanks to the sponsor then hand over")
    #expect(app.verdict("7", "notes") == .works)
    #expect(!app.records.contains { "\($0)".contains("sponsor") })
}

@Test func notesOfTheSlideOnScreenMayBeEmpty() {
    let app = FakePowerPoint()
    app.startShow(on: 3)
    app.notesText = ""
    #expect(app.run(.notes(nil)) == 0)
    #expect(app.printed.contains("slide 3 notes: 0 characters"))
    #expect(app.verdict("7", "notes") == .works)
}

@Test func aSlideWithoutANotesBodyReportsZero() {
    let app = FakePowerPoint()
    app.hasNotesBody = false
    #expect(app.run(.notes(1)) == 0)
    #expect(app.printed.contains("slide 1 notes: 0 characters"))
    #expect(app.verdict("7", "notes") == .caveat)
}

// MARK: - end-test

@Test func endTestEndsByLosingTheWindow() {
    let app = FakePowerPoint()
    app.startShow()
    app.builds[6] = 2
    app.ending = .closesWindow
    #expect(app.run(.endTest) == 0)
    #expect(app.count("go to last slide") == 1)
    #expect(app.count(next) == 3)
    #expect(app.verdict("9", "end-test") == .works)
    #expect(app.note("9", "end-test").contains("by window loss after press 3"))
    #expect(app.records.contains { $0.command == "end-test sample" && $0.details["showWindows"] == "0" })
}

@Test func endTestEndsByState() {
    let app = FakePowerPoint()
    app.startShow()
    app.ending = .stateDone
    #expect(app.run(.endTest) == 0)
    #expect(app.count(next) == 1)
    #expect(app.note("9", "end-test").contains("by state after press 1"))
    #expect(app.note("9", "end-test").contains("still open"))
}

@Test func endTestGivesUpAfterThirtyPresses() {
    let app = FakePowerPoint()
    app.startShow()
    app.ending = .never
    #expect(app.run(.endTest) == 1)
    #expect(app.count(next) == 30)
    #expect(app.verdict("9", "end-test") == .no)
    #expect(app.printed.contains("gave up after 30 presses"))
}

@Test func endTestDoesNotPressAgainAfterATimeout() {
    let app = FakePowerPoint()
    app.startShow()
    app.responses[next] = .timeOut
    #expect(app.run(.endTest) == 1)
    #expect(app.count(next) == 1)
    #expect(app.verdict("9", "end-test") == .ask)
}

@Test func endTestThatCannotReachTheLastSlideSaysToLook() {
    let app = FakePowerPoint()
    app.startShow()
    app.responses["go to last slide"] = .timeOut
    #expect(app.run(.endTest) == 1)
    #expect(app.count(next) == 0)
    #expect(app.verdict("9", "end-test") == .ask)
}

@Test func endTestRefusesAShowThatIsAlreadyDone() {
    let app = FakePowerPoint()
    app.startShow()
    app.ending = .never
    app.state = Sdef.values["slide show state done"]!
    #expect(app.run(.endTest) == 1)
    #expect(app.count(next) == 0)
    #expect(app.verdict("9", "end-test") != .works)
    #expect(app.printed.contains("already reads done"))
}

@Test func endTestDoesNotTakeAQuitForAnEndOfShow() {
    let app = FakePowerPoint()
    app.startShow()
    app.ending = .never
    app.onLook = {
        if app.count("go to next slide") > 0 {
            app.running = false
            app.screen = []
        }
    }
    #expect(app.run(.endTest) == 1)
    #expect(app.verdict("9", "end-test") == .no)
    #expect(app.note("9", "end-test").contains("quit"))
}

// MARK: - export

@Test(arguments: [
    (ExportFormat.png, "6 image(s) for 6 slide(s), 1 x 1 px"), (.pdf, "6 page(s) for 6 slide(s), 720 x 405 pt"),
])
func exportCountsTheNewFilesAndReadsTheirSize(_ format: ExportFormat, _ expected: String) throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    try Data("old".utf8).write(to: folder.appending(path: "old.txt"))
    let app = FakePowerPoint()
    #expect(app.run(.export(format: format, out: folder.appending(path: "out"))) == 0)
    #expect(app.run(.export(format: format, out: folder.appending(path: "out"))) == 0)
    #expect(app.verdict("10", "export \(format.rawValue)") == .works)
    #expect(app.note("10", "export \(format.rawValue)").hasPrefix(expected))
}

@Test func exportThatWritesNothingIsAFailure() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = FakePowerPoint()
    app.exportWrites = false
    #expect(app.run(.export(format: .png, out: folder)) == 1)
    #expect(app.verdict("10", "export png") == .no)
    #expect(app.count("save") == 1)
}

@Test(arguments: [ExportFormat.png, .pdf], [2, 7])
func exportIsNotWorksWithoutOnePictureForEverySlide(_ format: ExportFormat, _ written: Int) throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = FakePowerPoint()
    app.exportCount = written
    #expect(app.run(.export(format: format, out: folder)) == 0)
    #expect(app.verdict("10", "export \(format.rawValue)") == .caveat)
    let unit = format == .png ? "image(s)" : "page(s)"
    #expect(app.note("10", "export \(format.rawValue)").hasPrefix("\(written) \(unit) for 6 slide(s)"))
}

/// What can turn up in the folder without being the export: a hidden file, another file, a file of
/// another type, and a file that only has the name of a picture.
@Test(arguments: ["hidden", "elsewhere", "another type", "unreadable"])
func exportCountsOnlyReadablePicturesOfItsOwn(_ what: String) throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = FakePowerPoint()
    app.onExport = { target in
        let out = target.deletingLastPathComponent()
        switch what {
        case "hidden": try! Data("x".utf8).write(to: out.appending(path: ".DS_Store"))
        case "elsewhere": try! FakePowerPoint.onePixelPNG.write(to: out.appending(path: "other.png"))
        case "another type": try! Data("x".utf8).write(to: target)
        default:
            try! FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            try! Data("not a picture".utf8).write(to: target.appending(path: "Slide1.png"))
        }
    }
    #expect(app.run(.export(format: .png, out: folder)) == 1)
    #expect(app.verdict("10", "export png") == .no)
    #expect(app.verdict("11", "export") == .ask)
}

// MARK: - failures in the table

@Test(arguments: ["set range type", "count slides"])
func aStartThatFailsEarlyReplacesTheEarlierSuccess(_ failing: String) {
    let app = FakePowerPoint()
    #expect(app.run(.start(from: 1, type: .speaker, moveTo: nil)) == 0)
    #expect(app.run(.stop) == 0)
    #expect(resultRows(from: app.records)[2].verdict == .works)

    app.responses[failing] = .timeOut
    #expect(app.run(.start(from: 1, type: .speaker, moveTo: nil)) == 1)
    let row = resultRows(from: app.records)[2]
    #expect(row.verdict == .ask)
    #expect(row.note.contains("\(failing): timeout (-1712)"))
    if failing == "set range type" { #expect(row.numbers.contains("1 failed")) }
}

@Test func aStartWithoutPermissionReplacesTheEarlierSuccess() {
    let app = FakePowerPoint()
    app.responses["count presentations"] = .fail(AEFailure(code: -1743))
    #expect(app.run(.start(from: 1, type: .speaker, moveTo: nil)) == 3)
    #expect(app.verdict("2", "start") == .ask)
}

@Test func anOpenThatFailsReplacesTheEarlierSuccess() {
    let app = FakePowerPoint()
    app.presentations = 0
    let deck = URL(filePath: "/tmp/Client Deck.pptx")
    #expect(app.run(.open(deck: deck)) == 0)
    #expect(resultRows(from: app.records)[1].verdict == .works)

    // Refused: the document is still open.
    #expect(app.run(.open(deck: deck)) == 1)
    #expect(resultRows(from: app.records)[1].verdict == .ask)

    app.presentations = 0
    app.openError = NSError(
        domain: NSCocoaErrorDomain, code: 256,
        userInfo: [NSLocalizedDescriptionKey: "The file Client Deck.pptx could not be opened."])
    #expect(app.run(.open(deck: deck)) == 1)
    let row = resultRows(from: app.records)[1]
    #expect(row.verdict == .no)
    #expect(row.note.contains("256"))
    #expect(row.numbers.contains("1 failed"))
    #expect(!row.note.contains("Client"))
}

private let textCases: [(command: Command, event: String)] = [
    (.next(count: 1, every: .zero), "go to next slide"),
    (.previous(count: 1, every: .zero), "go to previous slide"),
    (.burst(count: 2), "go to next slide"),
    (.stop, "exit slide show"),
    (.notes(1), "count place holders"),
    (.goto(4), "go to slide"),
    (.endTest, "go to next slide"),
    (.export(format: .png, out: URL(filePath: "replaced by a temporary folder")), "save as PNG"),
    (.start(from: 1, type: .speaker, moveTo: nil), "run slide show"),
    (.start(from: 1, type: .speaker, moveTo: 2), "set bounds"),
]

@Test(arguments: textCases.indices) func theAppsErrorTextNeverReachesTheTable(_ index: Int) throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var (command, event) = textCases[index]
    if case .export(let format, _) = command { command = .export(format: format, out: folder) }
    let app = FakePowerPoint()
    if case .start = command {} else { app.startShow() }
    app.responses[event] = .fail(AEFailure(code: -1708, message: "Can't get document \"Client Deck.pptx\"."))
    app.run(command)
    let table = markdownTable(resultRows(from: app.records))
    #expect(!table.contains("Client"), "\(table)")
    #expect(app.records.contains { $0.failure != nil })
}

// MARK: - watch

@Test func watchPrintsNewWindowsAndTheEndOfTheShow() {
    let app = FakePowerPoint()
    app.startShow()
    var looks = 0
    app.onLook = {
        looks += 1
        if looks == 3 {
            app.screen.append(FakePowerPoint.window(30, CGRect(x: 10, y: 10, width: 300, height: 200), display: 1))
        }
        if looks == 6 { app.state = Sdef.values["slide show state done"]! }
    }
    #expect(app.run(.watch(seconds: 1)) == 0)
    #expect(app.printed.contains("appeared: window 30"))
    #expect(app.printed.contains("state done"))
    #expect(app.verdict("12", "watch") == .ask)
    #expect(app.verdict("9", "watch") == .ask)
    // It reads and never commands.
    #expect(app.sender.sent.allSatisfy { $0.name.hasPrefix("get ") || $0.name.hasPrefix("count ") })
}

// MARK: - table

@Test func tableKeepsTheLatestVerdictOfACommandAndTheWorstAcrossCommands() {
    let timeout = AEFailure(code: -1712)
    let rows = resultRows(from: [
        LogRecord(command: "next", row: "4", verdict: .no, details: ["note": "first try"]),
        LogRecord(command: "go to next slide", row: "4", reply: .milliseconds(10), details: ["subcommand": "next"]),
        LogRecord(command: "go to next slide", row: "4", reply: .milliseconds(70), details: ["subcommand": "burst"]),
        LogRecord(command: "start", row: "5", effectLag: .milliseconds(1800)),
        LogRecord(command: "next", row: "5", effectLag: .milliseconds(40)),
        LogRecord(
            command: "go to next slide", row: "4", reply: .seconds(2), failure: timeout,
            details: ["subcommand": "next"]),
        LogRecord(command: "next", row: "4", verdict: .ask, effectLag: .milliseconds(40), details: ["note": "again"]),
        LogRecord(command: "burst", row: "4", verdict: .caveat, details: ["note": "burst"]),
        LogRecord(command: "export png", row: "10", verdict: .works),
        LogRecord(command: "end-test sample", details: ["slide": "1"]),
    ])
    #expect(rows.map(\.id) == (0...14).map(String.init))
    #expect(rows[4].verdict == .caveat)
    #expect(rows[4].note == "next: again; burst: burst")
    #expect(rows[4].numbers.contains("next reply: n=1, min 10.0"))
    #expect(rows[4].numbers.contains("1 failed"))
    #expect(rows[4].numbers.contains("burst reply: n=1, min 70.0"))
    #expect(rows[4].numbers.contains("next effect lag: n=1, min 40.0"))
    #expect(rows[5].numbers.contains("start effect lag: n=1, min 1800.0"))
    #expect(rows[5].numbers.contains("next effect lag: n=1, min 40.0"))
    #expect(!rows[5].numbers.contains("920"))
    #expect(rows[10].verdict == .works)
    #expect(rows[9] == ResultRow(id: "9", capability: capabilities[9].capability))
}

@Test func tableReadsTheRunLogs() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    try RunLog(directory: folder, name: "powerpoint").append(LogRecord(command: "stop", row: "8", verdict: .works))
    let app = FakePowerPoint()
    #expect(app.run(.table, runs: folder) == 0)
    #expect(app.printed.contains("| 8 | Stop | works |"))
    #expect(app.sender.sent.isEmpty)
}

@Test func findingsHasOneLinePerTableRow() throws {
    let findings = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../FINDINGS.md")
    let text = try String(contentsOf: findings.standardized, encoding: .utf8)
    let results = try #require(text.split(separator: "\n## ").first { $0.hasPrefix("Results") })
    let listed = results.split(separator: "\n").filter { $0.hasPrefix("| ") && !$0.hasPrefix("| Id ") }
        .map { $0.split(separator: "|").prefix(2).map { $0.trimmingCharacters(in: .whitespaces) } }
    #expect(listed == capabilities.map { [$0.id, $0.capability] })
    for heading in ["Setup", "Dictionary", "Results", "Dialogs", "Decision", "Impact on the plan"] {
        #expect(text.contains("\n## \(heading)\n"), "missing heading \(heading)")
    }
}
