import Foundation
import PresenterCore
import PresenterLibrary
import PresenterPlayers
import Testing
@testable import PresenterSession

private func bytes(_ rig: Rig) throws -> Data { try Data(contentsOf: rig.folder.showFile) }

/// A rig that has launched, with an empty library.
@MainActor private func launched(_ state: ShowState?, _ prepare: (Rig) -> Void = { _ in }) async throws -> Rig {
    let rig = try Rig(state)
    prepare(rig)
    await rig.session.launch()
    #expect(rig.session.status.isRunning)
    return rig
}

@MainActor @Suite(.timeLimit(.minutes(1)), .cleansUp) struct LaunchTests {
    // MARK: Order

    @Test func theOrderOfALaunch() async throws {
        let rig = try Rig(.deckAtThree())
        rig.factory.behaviours["L primary"] = .waits
        await rig.session.launch()
        #expect(rig.session.state.phase == .transitioning)
        #expect(rig.calls == ["open", "make L primary", "start L primary 1"]) // the checks wait for the stage
        rig.factory.players[0].send(.started(Position(slide: 1)))
        await eventually("checks resumed") { rig.logs("unfinished checks resumed") }

        let landmarks = ["open", "log: library open: 0 entries", "log: show load: restored", "log: edit:", "log: resume offered",
                         "log: stage: last=item starting=false, start=goLoop black=false", "make L primary", "start L primary 1",
                         "log: command goLoop", "log: player playback=2 started", "resume", "log: unfinished checks resumed"]
        let seen = rig.journal.values.compactMap { line in landmarks.first { line.hasPrefix($0) } }
        #expect(seen == landmarks)
        #expect(rig.calls.count { $0 == "resume" } == 1)
        #expect(rig.session.status.library == .open)
        #expect(rig.session.library != nil)
        #expect(rig.session.status.isSaving)
    }

    @Test func checksAreResumedAtOnceOnAnEmptyStageAndOnlyOnce() async throws {
        let rig = try await launched(nil)
        await eventually("checks resumed") { rig.calls == ["open", "resume"] }
        rig.session.edit { $0.loop = .L }
        rig.session.send(.goLoop)
        #expect(rig.session.state.phase == .loop)
        try await Task.sleep(for: .milliseconds(20))
        #expect(rig.calls.count { $0 == "resume" } == 1)
    }

    /// Every start has a time limit, so the checks are resumed also after one that never answers.
    @Test func checksAreResumedAfterAStartThatTimesOut() async throws {
        let rig = try await launched(.after([.command(.goLoop), nil])) { $0.factory.behaviours["L primary"] = .waits }
        await eventually("transition timer") { rig.clock.pending == [10] }
        #expect(!rig.calls.contains("resume"))
        rig.clock.pass(10)
        await eventually("checks resumed") { rig.calls.contains("resume") }
        #expect(rig.session.state.content == .empty)
    }

    @Test func aSecondLaunchDoesNothing() async throws {
        let rig = try await launched(.after([.command(.goLoop), nil]))
        let state = rig.session.state
        await rig.session.launch()
        #expect(rig.session.state == state)
        #expect(rig.calls.count { $0 == "open" } == 1)
        #expect(rig.logs("launch ignored"))
    }

    @Test func nothingIsAcceptedBeforeTheShowRuns() async throws {
        let rig = try Rig(.after([.command(.goLoop), nil]))
        rig.session.send(.goNextInQueue)
        rig.session.send(.black)
        rig.session.edit { $0.queue = [] }
        #expect(rig.journal.values == ["log: input ignored: not running", "log: input ignored: not running",
                                       "log: edit ignored: not running"])
        #expect(!rig.session.status.isRunning)
        await rig.session.launch()
        #expect(rig.session.state.phase == .loop)
        #expect(rig.session.state.show.queue.map(\.title) == ["A", "B"])
    }

    // MARK: The stage

    @Test func aBlackOutputStaysBlackOverTheLoop() async throws {
        let rig = try await launched(.after([.command(.goLoop), nil, .input(.black)]))
        #expect(rig.session.state.cover == .black)
        #expect(rig.session.state.playback?.source == .loop)
        #expect(rig.output.covers == [.none, .black]) // in one turn
        #expect(rig.factory.players[0].isMuted)
        await eventually("checks resumed") { rig.calls.contains("resume") } // black is no reason to wait
    }

    @Test func aLoopThatWasStartingIsNotStartedAgain() async throws {
        let rig = try await launched(.after([.command(.goLoop)]))
        #expect(rig.session.state.content == .empty)
        #expect(rig.factory.asked.isEmpty)
        #expect(rig.logs("stage: last=loop starting=true, start=nothing"))
        rig.session.send(.goLoop) // one click starts it
        #expect(rig.session.state.phase == .loop)
    }

    // MARK: The offer

    @Test func theInterruptedDeckIsOfferedAndTaken() async throws {
        let rig = try Rig(.deckAtThree(), open: { _ async throws(LibraryError) in throw .damaged })
        await rig.session.launch()
        let offer = try #require(rig.session.offer)
        #expect(!offer.isMissing) // nobody knows
        #expect(offer.item.id == Item.A.id && offer.slide == 3 && !offer.wasStarting)
        #expect(offer.savedAt == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(rig.session.state.phase == .loop)
        #expect(rig.logs("resume offered: item=\(Item.A.id.rawValue) slide=3 starting=false"))

        rig.session.edit { $0.queue[0].title = "renamed" }
        #expect(rig.session.offer?.item.title == "renamed")

        rig.session.send(.returnTo(offer.item.id, slide: offer.slide))
        #expect(rig.session.offer == nil)
        #expect(rig.calls.last == "start renamed primary 3")
        #expect(rig.logs("resume offer taken"))
    }

    @Test func aDeckThatWasStartingIsOfferedAsSuch() async throws {
        let rig = try await launched(.after([.command(.goNextInQueue)]))
        #expect(rig.session.offer?.wasStarting == true)
        #expect(rig.session.offer?.item.id == Item.A.id)
        #expect(rig.session.state.playback?.source == .loop)
    }

    @Test func anOfferIsDismissedOrEndsWithAnotherDeck() async throws {
        let dismissed = try await launched(.deckAtThree())
        dismissed.session.send(.dismissResume)
        #expect(dismissed.session.offer == nil)
        #expect(dismissed.logs("resume offer dismissed"))

        let moved = try await launched(.deckAtThree())
        moved.session.send(.goNextInQueue)
        #expect(moved.session.offer == nil)
        #expect(moved.logs("resume offer ended by another start"))
    }

    @Test func noOfferAfterTheLoop() async throws {
        #expect(try await launched(.after([.command(.goLoop), nil])).session.offer == nil)
    }

    // MARK: The library fails

    @Test(arguments: [LibraryError.damaged, .newerVersion(2), .notWritable, .unknownEntry])
    func aLibraryThatDoesNotOpenDoesNotStopTheShow(_ error: LibraryError) async throws {
        let rig = try Rig(.deckAtThree(), open: { _ async throws(LibraryError) in throw error })
        await rig.session.launch()
        #expect(rig.session.status.library == .failed(error))
        #expect(rig.session.library == nil)
        #expect(rig.session.state.phase == .loop)
        #expect(rig.session.offer?.slide == 3)
        #expect(rig.session.state.show == Show.fixture) // as saved, no badge
        #expect(rig.session.status.isSaving)
        #expect(rig.logs("library open: failed \(error)"))
        await eventually("saved") { rig.saved.values.last == rig.session.state }
        #expect(!rig.calls.contains("resume"))
    }

    /// What `Library.open` really throws for each, with a real library folder.
    @Test(arguments: [LibraryError.inUse, .damaged, .newerVersion(9), .notWritable])
    func aRealLibraryThatDoesNotOpen(_ error: LibraryError) async throws {
        let rig = try Rig(.after([.command(.goLoop), nil]))
        let root = rig.places.libraryRoot
        let path = root.path(percentEncoded: false)
        let other = error == .inUse ? try await Library.open(root: root) : nil
        if error != .inUse { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
        let manifest = root.appendingPathComponent("library.json", isDirectory: false)
        if error == .damaged { try Data("no".utf8).write(to: manifest) }
        if error == .newerVersion(9) { try Data("{\"version\":9}".utf8).write(to: manifest) }
        if error == .notWritable { try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: path) }
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path) }

        if error == .inUse { await rig.launchWhileInUse() } else { await rig.session.launch() }
        #expect(rig.session.status.library == .failed(error))
        #expect(rig.session.state.phase == .loop)
        #expect(rig.session.status.isSaving == (error != .inUse))
        await other?.close()
    }

    @Test func theShowFileOfAnotherCopyIsReadAndLeftAlone() async throws {
        let rig = try Rig(.deckAtThree(), open: { _ async throws(LibraryError) in throw .inUse })
        let before = try bytes(rig)
        await rig.launchWhileInUse()
        #expect(rig.session.status.library == .failed(.inUse))
        #expect(rig.session.state.phase == .loop)
        #expect(!rig.session.status.isSaving)
        rig.session.send(.goNextInQueue)
        #expect(rig.session.state.phase == .presenting)
        try await Task.sleep(for: .milliseconds(50)) // a save would have been written by now
        #expect(rig.saved.values.isEmpty)
        #expect(try bytes(rig) == before)
        #expect(rig.logs("library open: failed inUse"))
    }

    @Test func aBadShowFileOfAnotherCopyIsNotMoved() async throws {
        let rig = try Rig(open: { _ async throws(LibraryError) in throw .inUse })
        try Data("no".utf8).write(to: rig.folder.showFile)
        await rig.launchWhileInUse()
        #expect(rig.session.status.show == .unreadable(.corrupt, movedTo: nil))
        #expect(rig.session.status.isRunning)
        #expect(rig.session.state.phase == .black)
        #expect(try rig.folder.names() == ["show.json"])

        let none = try Rig(open: { _ async throws(LibraryError) in throw .inUse })
        await none.launchWhileInUse()
        #expect(none.session.status.show == .nothingSaved)
    }

    /// `open` holds a real thread. This test runs on the main actor: if the launch blocked it, no line after the first
    /// `eventually` would run before the gate's own limit, and the library would be open by then.
    @Test func aStalledOpenBlocksNobodyAndIsAttachedLater() async throws {
        let gate = Gate()
        let rig = try Rig(.deckAtThree(), open: { root async throws(LibraryError) in
            gate.block()
            return try await Library.open(root: root)
        })
        let launch = Task { await rig.session.launch() }
        await eventually("open is stuck, its time runs") { gate.wasOnMainThread.values.count == 1 && rig.clock.pending == [5] }
        #expect(gate.wasOnMainThread.values == [false])
        rig.session.send(.goLoop)
        #expect(rig.logs("input ignored")) // answered while `open` is stuck
        #expect(rig.factory.asked.isEmpty)

        rig.clock.pass(5)
        await launch.value
        #expect(rig.session.status.library == .opening)
        #expect(rig.session.state.phase == .loop)
        #expect(rig.session.state.show == Show.fixture)
        #expect(rig.logs("library open: no answer after 5.0 s"))
        #expect(!rig.calls.contains("resume"))
        #expect(!rig.session.status.isSaving) // another copy may have the show file

        let playback = rig.session.state.playback?.id
        gate.open()
        await eventually("checks resumed") { rig.logs("unfinished checks resumed") }
        #expect(rig.session.status.library == .open)
        #expect(rig.logs("library open: 0 entries, late=true"))
        #expect(rig.edits == 1)
        #expect(rig.session.state.show.queue[0].preflight.status == .red) // caught up: the entry is not there
        #expect(rig.session.state.playback?.id == playback) // the stage went on
        #expect(rig.calls.count { $0 == "resume" } == 1)
        await eventually("saved") { rig.session.status.isSaving && rig.saved.values.last == rig.session.state }
    }

    /// The show file is the other copy's from the start, though that is only known later.
    @Test(arguments: [true, false]) func aStalledOpenThatThenFindsAnotherCopyHasTouchedNothing(_ isReadable: Bool) async throws {
        let gate = Gate()
        let rig = try Rig(.after([.command(.goLoop), nil]), open: { _ async throws(LibraryError) in
            gate.block()
            throw .inUse
        })
        if !isReadable { try Data("no".utf8).write(to: rig.folder.showFile) }
        let before = try bytes(rig)
        let launch = Task { await rig.session.launch() }
        await eventually("time runs") { rig.clock.pending == [5] }
        rig.clock.pass(5)
        await launch.value
        rig.session.edit { $0.loop = .L }
        rig.session.send(.goLoop)
        #expect(rig.session.state.phase == .loop)
        gate.open()
        await eventually("failed late") { rig.session.status.library == .failed(.inUse) }
        rig.session.send(.black)
        #expect(!rig.session.status.isSaving)
        try await Task.sleep(for: .milliseconds(50)) // a save would have been written by now
        #expect(rig.saved.values.isEmpty)
        #expect(try bytes(rig) == before)
        #expect(try rig.folder.names().filter { $0.hasPrefix("show") } == ["show.json"])
    }

    @Test func checksThatCannotBeResumedDoNotTouchTheStage() async throws {
        let rig = try Rig(.after([.command(.goLoop), nil]), resumeError: POSIXError(.EIO))
        await rig.session.launch()
        await eventually("logged") { rig.logs("unfinished checks not resumed: error 5") }
        #expect(rig.session.state.phase == .loop)
        #expect(rig.session.status.library == .open)
    }

    // MARK: The show file fails

    @Test func noShowFileGivesABlackStage() async throws {
        let rig = try await launched(nil)
        #expect(rig.session.status.show == .nothingSaved)
        #expect(rig.session.state == ShowState(show: Show()))
        #expect(rig.session.state.phase == .black)
        #expect(rig.logs("show load: nothing saved"))
    }

    @Test(arguments: [("no", ShowSnapshotError.corrupt), ("{\"version\":7}", .newerVersion(7))])
    func aShowFileThatCannotBeReadIsKeptAside(_ text: String, _ error: ShowSnapshotError) async throws {
        let rig = try Rig()
        try Data(text.utf8).write(to: rig.folder.showFile)
        await rig.session.launch()
        guard case .unreadable(error, let aside?) = rig.session.status.show else {
            Issue.record("\(String(describing: rig.session.status.show))")
            return
        }
        #expect(try Data(contentsOf: aside) == Data(text.utf8))
        #expect(rig.session.status.isRunning)
        #expect(rig.session.state.phase == .black)
        #expect(rig.logs("show load: unreadable \(error), kept aside"))
        rig.session.edit { $0.loop = .L } // the operator starts over, and that is saved
        await eventually("saved") { rig.saved.values.last == rig.session.state }
        #expect(try Data(contentsOf: aside) == Data(text.utf8))
    }

    @Test func aBadShowFileThatCannotBeMovedIsReplacedByTheNextSave() async throws {
        let rig = try Rig(open: { _ async throws(LibraryError) in throw .notWritable })
        try Data("no".utf8).write(to: rig.folder.showFile)
        let path = rig.folder.url.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path) }
        await rig.session.launch()
        #expect(rig.session.status.show == .unreadable(.corrupt, movedTo: nil))
        #expect(rig.session.state.phase == .black)
        #expect(rig.logs("not moved"))

        rig.session.edit { $0.loop = .L } // the save fails, and is tried again
        await eventually("told") { !rig.session.status.isSaving && rig.clock.pending == [5] }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        rig.clock.pass(5)
        await eventually("recovered") { rig.session.status.isSaving }
        #expect(try ShowSnapshot.decode(bytes(rig)).state.show == rig.session.state.show)
    }

    // MARK: An item fails

    @Test(arguments: [true, false]) func aLoopThatCannotOpenPlaysItsSafeCopy(_ isRefused: Bool) async throws {
        var loop = Item.L
        loop.safeMode = SafeModeAssets(directory: "items/L/assets-1/safe", slideCount: 2)
        let show = Show.fixture.with { $0.loop = loop }
        let rig = try Rig(.after([.command(.goLoop), nil], in: show), open: { _ async throws(LibraryError) in throw .damaged })
        if isRefused { rig.factory.refused = ["L primary"] } else { rig.factory.behaviours["L primary"] = .fails }
        await rig.session.launch()
        #expect(rig.session.state.phase == .loop)
        #expect(rig.session.state.playback?.mode == .safeMode)
        #expect(rig.output.notices.count == 1)
        #expect(!rig.journal.values.contains { $0.contains("SECRET") })
    }

    @Test func aBrokenSituationalItemFallsToTheLoopAndABrokenLoopToBlack() async throws {
        let armed = Show.fixture.with { $0.isSituationalArmed = true }
        let one = try await launched(.deckAtThree(in: armed)) { $0.factory.behaviours["S primary"] = .fails }
        #expect(one.session.state.phase == .loop)
        #expect(one.session.offer?.slide == 3) // the fallback is no answer to the offer

        let both = try await launched(.deckAtThree(in: armed)) {
            $0.factory.behaviours["S primary"] = .fails
            $0.factory.refused = ["L primary"]
        }
        #expect(both.session.state.content == .empty)
        #expect(both.output.notices.count == 2)
        await eventually("checks resumed") { both.calls.contains("resume") }
    }

    /// The app's own players, with a library that never had the files.
    @Test func missingFilesWithTheRealPlayersEndInBlack() async throws {
        let folder = try TemporaryFolder()
        try ShowFile(url: folder.showFile).write(.after([.command(.goLoop), nil]))
        let places = Rig.places(in: folder), output = FakeOutput()
        let factory = OwnPlayerFactory(libraryRoot: places.libraryRoot, outputPixelSize: CGSize(width: 160, height: 90))
        let session = ShowSession(places: places, factory: factory, output: output)
        CleanUp.current?.add(session)
        await session.launch()
        await eventually("black") { session.state.content == .empty }
        #expect(output.notices == [.playbackFailed(Item.L.id, .primary, reason: PlayerError.fileMissing.reason)])
        #expect(session.state.show.loop?.preflight.status == .red)
        await session.close()
    }

    @Test func anItemWithoutAnEntryStaysWithARedBadge() async throws {
        let rig = try await launched(.deckAtThree())
        #expect(rig.session.state.show.queue.map(\.id) == [Item.A.id, Item.B.id])
        for item in rig.session.state.show.queue + rig.factory.asked {
            #expect(item.preflight == PreflightResult(status: .red, issues: ["This file is no longer in the library."]))
        }
        #expect(rig.session.offer?.item.preflight.status == .red)
        #expect(rig.session.state.phase == .loop) // it may still play
    }

    // MARK: In step with the library

    @Test func aShowThatNamesAnOldAssetFolderStartsWithTheNewOne() async throws {
        let folder = try TemporaryFolder()
        let library = try await Library.open(root: Rig.places(in: folder).libraryRoot)
        let entry = try await importDeck("L", into: library, from: folder)
        var show = Show(loop: entry.makeItem(), queue: [entry.makeItem()])
        let old = try #require(show.loop?.safeMode?.directory)
        let changes = await library.changes()
        try await library.recheck(entry.id)
        let new = try #require(try await checked(entry.id, changes).safeMode?.directory)
        await library.close()
        #expect(old.contains("assets-1") && new.contains("assets-2"))

        show.queue[0].endPolicy = .hold
        let rig = try Rig(.deckAtThree(in: show), in: folder)
        await rig.session.launch()
        #expect(rig.factory.asked.first?.safeMode?.directory == new)
        #expect(rig.factory.asked.allSatisfy { $0.safeMode?.directory == new })
        #expect(rig.session.offer?.item.safeMode?.directory == new)
        #expect(rig.session.state.show.queue[0].endPolicy == .hold) // the operator's settings stay
        #expect(rig.edits == 1)
        await rig.session.library?.close()
    }

    @Test func anUnfinishedCheckEndsAfterTheLaunch() async throws {
        let folder = try TemporaryFolder()
        let places = Rig.places(in: folder)
        let library = try await Library.open(root: places.libraryRoot)
        let entry = try await importDeck("L", into: library, from: folder)
        await library.close()
        let record = places.libraryRoot.appendingPathComponent("\(entry.libraryPath)").deletingLastPathComponent()
            .appendingPathComponent("item.json", isDirectory: false)
        let text = try String(contentsOf: record, encoding: .utf8)
        let waiting = text.replacingOccurrences(of: "\"processing\":\"done\"", with: "\"processing\":\"waiting\"")
        try #require(waiting != text)
        try Data(waiting.utf8).write(to: record)

        let session = ShowSession(places: places, factory: FakeFactory(Record()), output: FakeOutput())
        CleanUp.current?.add(session)
        await session.launch()
        await eventually("checked") {
            (try? String(contentsOf: record, encoding: .utf8))?.contains("\"processing\":\"done\"") == true
        }
        await session.close()
    }

    @Test func anEditSendsOneChangeAndNoneWhenNothingDiffers() async throws {
        let folder = try TemporaryFolder()
        let library = try await Library.open(root: Rig.places(in: folder).libraryRoot)
        let entry = try await importDeck("L", into: library, from: folder)
        await library.close()
        let show = Show(loop: entry.makeItem())
        let rig = try Rig(.after([.command(.goLoop), nil], in: show), in: folder)
        await rig.session.launch()
        #expect(rig.edits == 0) // the saved show was up to date

        rig.session.edit { _ in }
        rig.session.edit { $0.loop?.preflight = PreflightResult() } // the library knows better
        #expect(rig.edits == 0)

        var stale = entry.makeItem()
        stale.safeMode = nil
        rig.session.edit { $0.queue = [stale, stale]; $0.isSituationalArmed = true }
        #expect(rig.edits == 1)
        #expect(rig.session.state.show.queue.map(\.safeMode) == [entry.safeMode])
        rig.session.edit { $0.queue.append(stale) } // the core drops a repeated id, so this is no change
        #expect(rig.edits == 1)
        await rig.session.library?.close()
    }

    @Test func everyTransitionIsSavedAndLogged() async throws {
        let rig = try await launched(nil)
        #expect(rig.saved.values.isEmpty)
        func saved(_ line: String, _ act: () -> Void) async {
            let before = rig.session.state
            act()
            #expect(rig.session.state != before)
            await eventually("saved: \(line)") { rig.saved.values.last == rig.session.state }
            #expect(rig.logs(line))
        }
        await saved("edit:") { rig.session.edit { $0 = .fixture } }
        await saved("command goLoop:") { rig.session.send(.goLoop) }
        await saved("command goNextInQueue:") { rig.session.send(.goNextInQueue) }
        await saved("positionChanged slide=4") {
            rig.factory.players.last { $0.name == "A primary" }?.send(.positionChanged(Position(slide: 4, count: 9)))
        }
        await saved("input black:") { rig.session.send(.black) }
        await saved("command goSituational:") { rig.session.send(.goSituational) }
        #expect(try ShowSnapshot.decode(bytes(rig)).source == .situational)
        // Saving and the log are the session's own; the rest reaches the caller's output.
        #expect(!rig.output.effects.contains { if case .log = $0 { true } else { $0 == .persist } })
        #expect(rig.output.effects.contains(.hideCurtain))
    }
}
