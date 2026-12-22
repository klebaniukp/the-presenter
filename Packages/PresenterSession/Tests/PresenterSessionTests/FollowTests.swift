import Foundation
import PresenterCore
import PresenterLibrary
import Testing
@testable import PresenterSession

private struct Prepared {
    let folder: TemporaryFolder
    let entries: [LibraryEntry]
}

/// A folder whose library holds a checked deck of each title. The library is closed again.
private func prepared(_ titles: String...) async throws -> Prepared {
    let folder = try TemporaryFolder()
    let library = try await Library.open(root: Rig.places(in: folder).libraryRoot)
    var entries: [LibraryEntry] = []
    for title in titles { entries.append(try await importDeck(title, into: library, from: folder)) }
    await library.close()
    return Prepared(folder: folder, entries: entries)
}

/// The lock is let go, at once or as soon as the closing that was left behind has ended.
private func opensAgain(_ root: URL) async {
    for _ in 0..<5000 {
        if let library = try? await Library.open(root: root) { return await library.close() }
        try? await Task.sleep(for: .milliseconds(1))
    }
    Issue.record("the library cannot be opened again")
}

private let neverOpens: Rig.Open = { _ async throws(LibraryError) in throw .damaged }

@MainActor @Suite(.timeLimit(.minutes(1)), .cleansUp) struct FollowTests {
    // MARK: Changes

    @Test func aCheckThatEndsGivesOneEditAndItsProgressNone() async throws {
        let place = try await prepared("L")
        let entry = place.entries[0]
        let rig = try Rig(.after([.command(.goLoop), nil], in: Show(loop: entry.makeItem())), in: place.folder)
        await rig.session.launch()
        let library = try #require(rig.session.library)
        #expect(rig.edits == 0)
        let changes = await library.changes()
        try await library.recheck(entry.id) // waiting, running, progress, done
        let new = try await checked(entry.id, changes)
        #expect(new.safeMode != entry.safeMode)
        await eventually("reached the show") { rig.session.state.show.loop?.safeMode == new.safeMode }
        #expect(rig.edits == 1)
        #expect(rig.logs("edit was from the library: entry=\(entry.id.rawValue)"))
        #expect(rig.session.state.phase == .loop)
        await rig.session.close()
    }

    @Test func anEditBetweenTwoLibraryChangesLosesNothing() async throws {
        let place = try await prepared("L", "A")
        let (loop, deck) = (place.entries[0], place.entries[1])
        let rig = try Rig(ShowState(show: Show(loop: loop.makeItem())), in: place.folder)
        await rig.session.launch()
        let library = try #require(rig.session.library)
        try await library.setPDFNotes(.right, for: loop.id)
        rig.session.edit { $0.queue = [deck.makeItem()]; $0.queue[0].endPolicy = .hold }
        try await library.setPDFNotes(.left, for: deck.id)
        await eventually("all three") {
            let show = rig.session.state.show
            return show.loop?.pdfNotes == .right && show.queue.first?.pdfNotes == .left && show.queue.first?.endPolicy == .hold
        }
        await rig.session.close()
    }

    @Test func anItemMadeFromAnOldEntryIsCorrectedWhenAdded() async throws {
        let place = try await prepared("A")
        let old = place.entries[0]
        let rig = try Rig(in: place.folder)
        await rig.session.launch()
        let library = try #require(rig.session.library)
        let changes = await library.changes()
        try await library.recheck(old.id)
        let new = try await checked(old.id, changes)
        await eventually("heard of it") {
            rig.session.edit { $0.queue = [old.makeItem()] }
            return rig.session.state.show.queue[0].safeMode == new.safeMode
        }
        await rig.session.close()
    }

    /// `importFile` returns before the session has heard of the entry: both edits here are made without a suspension.
    @Test func aFreshImportGetsNoBadgeOfAMissingFile() async throws {
        let rig = try Rig()
        await rig.session.launch()
        let library = try #require(rig.session.library)
        let elsewhere = try await prepared("A").entries[0] // an entry this session has not heard of
        rig.session.edit { $0.queue = [elsewhere.makeItem()] }
        rig.session.edit { $0.isSituationalArmed = true }
        #expect(rig.session.state.show.queue[0].preflight == elsewhere.report.result)

        let entry = try await importDeck("B", into: library, from: rig.folder)
        rig.session.edit { $0.queue = [entry.makeItem()] }
        #expect(rig.session.state.show.queue[0].preflight != ShowSession.missingEntry)
        await rig.session.close()
    }

    @Test func anEntryRemovedBehindOurBackGivesTheBadgeAndLeavesTheStage() async throws {
        let place = try await prepared("L", "A")
        let show = Show(loop: place.entries[0].makeItem(), queue: [place.entries[1].makeItem()])
        let rig = try Rig(.after([.command(.goLoop), nil], in: show), in: place.folder)
        await rig.session.launch()
        let library = try #require(rig.session.library)
        let playback = rig.session.state.playback?.id
        for entry in place.entries { try await library.remove(entry.id) }
        await eventually("badges") {
            let show = rig.session.state.show
            return show.loop?.preflight == ShowSession.missingEntry && show.queue[0].preflight == ShowSession.missingEntry
        }
        #expect(rig.edits == 2)
        #expect(rig.session.state.playback?.id == playback)
        #expect(rig.session.state.phase == .loop)
        #expect(!rig.calls.contains { $0.contains("start A") })
        await rig.session.close()
    }

    // MARK: Removing

    @Test func anEntryInUseIsNotRemoved() async throws {
        let place = try await prepared("L", "A", "B")
        let items = place.entries.map { $0.makeItem() }
        let rig = try Rig(.after([.command(.goLoop), nil], in: Show(loop: items[0], queue: [items[1]])), in: place.folder)
        await rig.session.launch()
        let library = try #require(rig.session.library)
        await #expect(throws: RemovalError.onStage) { try await rig.session.remove(place.entries[0].id) }
        await #expect(throws: RemovalError.inShow([items[1].id])) { try await rig.session.remove(place.entries[1].id) }
        // On stage only: the item has left the show.
        rig.session.send(.goNextInQueue)
        rig.session.edit { $0.queue = [] }
        await #expect(throws: RemovalError.onStage) { try await rig.session.remove(place.entries[1].id) }
        await #expect(throws: RemovalError.library(.unknownEntry)) { try await rig.session.remove(LibraryID()) }
        #expect(await library.entries.count == 3)
        #expect(rig.logs("removal refused: on stage") && rig.logs("removal refused: in the show 1 times"))

        try await rig.session.remove(place.entries[2].id)
        #expect(await library.entries.count == 2)
        await rig.session.close()
    }

    @Test func nothingIsRemovedWithoutALibrary() async throws {
        let rig = try Rig(open: neverOpens)
        await #expect(throws: RemovalError.library(.notWritable)) { try await rig.session.remove(LibraryID()) }
        await rig.session.launch()
        await #expect(throws: RemovalError.library(.damaged)) { try await rig.session.remove(LibraryID()) }
    }

    // MARK: Opening late

    /// A copy that was killed and is still exiting.
    @Test func aLibraryInUseAtLaunchIsAskedForAgain() async throws {
        let place = try await prepared("L")
        let rig = try Rig(.after([.command(.goLoop), nil], in: Show(loop: place.entries[0].makeItem())), in: place.folder)
        let other = try await Library.open(root: rig.places.libraryRoot)
        let launch = Task { await rig.session.launch() }
        for count in 1...2 {
            await eventually("asks again") { rig.calls.count { $0 == "open" } == count && rig.clock.pending == [0.25, 5] }
            if count == 2 { await other.close() }
            rig.clock.pass(0.25)
        }
        await launch.value
        #expect(rig.calls.count { $0 == "open" } == 3)
        #expect(rig.session.status.library == .open)
        #expect(rig.session.status.isSaving)
        #expect(rig.edits == 0) // up to date before the stage, and no badge
        await eventually("saved") { rig.saved.values.last == rig.session.state }
        await rig.session.close()
    }

    @Test func tryAgainAttachesOnceAndTurnsSavingOn() async throws {
        let place = try await prepared("L")
        let rig = try Rig(.after([.command(.goLoop), nil], in: Show(loop: place.entries[0].makeItem(), queue: [.B])), in: place.folder)
        let other = try await Library.open(root: rig.places.libraryRoot)
        await rig.launchWhileInUse()
        #expect(rig.session.status.library == .failed(.inUse) && !rig.session.status.isSaving)
        await other.close()

        await eventually("the first attempt has ended") { !rig.session.isOpening }
        async let first: Void = rig.session.openLibrary()
        async let second: Void = rig.session.openLibrary()
        _ = await (first, second)
        #expect(rig.calls.count { $0 == "open" } == 2)
        #expect(rig.session.status.library == .open)
        #expect(rig.session.state.show.queue[0].preflight == ShowSession.missingEntry)
        await eventually("saved without a further change") {
            rig.session.status.isSaving && rig.saved.values.last == rig.session.state
        }
        #expect(rig.session.status.otherShow == nil) // the file was as it had been read
        await eventually("checks resumed") { rig.calls.contains("resume") }
        await rig.session.openLibrary()
        #expect(rig.calls.count { $0 == "open" } == 2)
        #expect(rig.calls.count { $0 == "resume" } == 1)
        await rig.session.close()
    }

    /// A bad show file was left in place, as another copy might have had it. The first save must not destroy it.
    @Test func aBadShowFileIsMovedAsideBeforeSavingBegins() async throws {
        let gate = Gate()
        let rig = try Rig(open: { root async throws(LibraryError) in
            gate.block()
            return try await Library.open(root: root)
        })
        try Data("no".utf8).write(to: rig.folder.showFile)
        let launch = Task { await rig.session.launch() }
        await eventually("time runs") { rig.clock.pending == [5] }
        rig.clock.pass(5)
        await launch.value
        #expect(rig.session.status.show == .unreadable(.corrupt, movedTo: nil))
        rig.session.edit { $0.loop = .L }
        gate.open()
        await eventually("saved") { rig.saved.values.last == rig.session.state && rig.session.status.isSaving }
        guard case .unreadable(.corrupt, let aside?) = rig.session.status.show else {
            Issue.record("not moved aside")
            return
        }
        #expect(try Data(contentsOf: aside) == Data("no".utf8))
        await rig.session.close()
    }

    // MARK: The deck to go back to

    /// A deck that was only starting is not the last presented one too, so nothing else refreshes it.
    @Test(arguments: [true, false]) func anInterruptedDeckOutsideTheShowIsRefreshed(_ wasStarting: Bool) async throws {
        let place = try await prepared("A")
        let entry = place.entries[0]
        // Removed from the queue while it was on stage.
        let show = Show(queue: [entry.makeItem()])
        var state = wasStarting ? ShowState.after([.command(.goNextInQueue)], in: show) : .deckAtThree(in: show)
        state = ShowReducer.reduce(state, .showEdited(Show())).state
        let library = try await Library.open(root: Rig.places(in: place.folder).libraryRoot)
        let changes = await library.changes()
        try await library.recheck(entry.id)
        let new = try await checked(entry.id, changes)
        await library.close()
        try #require(new.safeMode != entry.safeMode)

        let rig = try Rig(state, in: place.folder)
        await rig.session.launch()
        let offer = try #require(rig.session.offer)
        #expect(offer.item.safeMode == new.safeMode && offer.wasStarting == wasStarting && !offer.isMissing)
        #expect(rig.session.state.lastPresented?.item.safeMode == (wasStarting ? nil : new.safeMode))
        #expect(rig.edits == 1)
        rig.session.send(.returnTo(offer.item.id, slide: 3))
        #expect(rig.factory.asked.last?.safeMode == new.safeMode)
        #expect(rig.session.state.phase == .presenting)
        await rig.session.close()
    }

    @Test func anInterruptedDeckWithoutAnEntrySaysSoAndIsNotStarted() async throws {
        let rig = try Rig(.deckAtThree())
        await rig.session.launch()
        #expect(rig.session.offer?.isMissing == true)
        let state = rig.session.state
        rig.session.send(.returnTo(Item.A.id, slide: 3))
        #expect(rig.session.state == state)
        #expect(rig.logs("resume refused: no entry, item=\(Item.A.id.rawValue)"))
        rig.session.send(.goItem(Item.A.id)) // asked for by name, it is tried
        #expect(rig.session.state.phase == .presenting)
        await rig.session.close()
    }

    // MARK: Closing

    @Test func closingSavesReleasesTheLibraryAndFreesTheSession() async throws {
        let folder = try TemporaryFolder()
        weak var session: ShowSession?
        var last: ShowState?
        do {
            let rig = try Rig(.after([.command(.goLoop), nil]), in: folder, isHeld: false)
            session = rig.session
            await rig.session.launch()
            rig.session.send(.goNextInQueue)
            last = rig.session.state
            await rig.session.close()
            #expect(rig.saved.values.last == last)
            #expect(rig.logs("closed: saved=true"))
            rig.session.send(.goLoop)
            await rig.session.close()
            await rig.session.launch()
            #expect(rig.session.state == last)
            #expect(rig.journal.values.count { $0.hasPrefix("log: closed") } == 1)
        }
        #expect(last != nil)
        await eventually("freed") { session == nil }
        try await Library.open(root: Rig.places(in: folder).libraryRoot).close() // the lock is free
    }

    @Test func aHungSaveHoldsTheEndForTwoSecondsOnly() async throws {
        let gate = Gate()
        let rig = try Rig(.after([.command(.goLoop), nil]), willWrite: { gate.block() })
        await rig.session.launch()
        await eventually("the save hangs") { !gate.wasOnMainThread.values.isEmpty }
        let saver = try #require(rig.session.stage.saver)
        let close = Task { await rig.session.close() }
        await eventually("its time runs") { rig.clock.pending == [2] }
        rig.clock.pass(2)
        await close.value
        #expect(rig.logs("closed: time is up"))
        #expect(rig.saved.values.isEmpty) // it hangs still
        await opensAgain(rig.places.libraryRoot)
        gate.open()
        _ = await saver.flush() // what was left behind lands now, and must not do so while the folder is removed
    }

    @Test func aLibraryThatComesAfterTheEndIsReleased() async throws {
        let gate = Gate()
        let opened = Record<Bool>()
        let rig = try Rig(.after([.command(.goLoop), nil]), open: { root async throws(LibraryError) in
            gate.block()
            let library = try await Library.open(root: root)
            opened.add(true)
            return library
        })
        let launch = Task { await rig.session.launch() }
        await eventually("time runs") { rig.clock.pending == [5] }
        await rig.session.close()
        await launch.value // does not wait for the library
        #expect(rig.factory.asked.isEmpty)
        gate.open()
        await eventually("open has ended") { !rig.session.isOpening }
        #expect(opened.values == [true])
        #expect(rig.session.library == nil)
        try await Library.open(root: rig.places.libraryRoot).close()
    }

    @Test func aSecondCloseReturnsWithTheFirst() async throws {
        let gate = Gate(), returned = Record<Int>()
        let rig = try Rig(.after([.command(.goLoop), nil]), willWrite: { gate.block() })
        await rig.session.launch()
        await eventually("the save hangs") { !gate.wasOnMainThread.values.isEmpty }
        let closes = [1, 2].map { number in Task { await rig.session.close(); returned.add(number) } }
        await eventually("closing") { rig.clock.pending == [2] }
        try await Task.sleep(for: .milliseconds(20)) // both have been called by now
        #expect(returned.values.isEmpty)
        gate.open()
        for close in closes { await close.value }
        #expect(rig.logs("closed: saved=true"))
        #expect(rig.journal.values.count { $0.hasPrefix("log: closed") } == 1)
    }

    /// The library's queue is held by a file call. The next launch finds it in use until that call ends.
    @Test func aHungLibraryDoesNotHoldTheEnd() async throws {
        let rig = try Rig(.after([.command(.goLoop), nil], in: Show(loop: .L)))
        await rig.session.launch()
        await eventually("saved") { rig.saved.values.last == rig.session.state }
        let library = try #require(rig.session.library), gate = Gate()
        let hold = Task { await library.hold(gate) }
        await eventually("the library hangs") { !gate.wasOnMainThread.values.isEmpty }
        let close = Task { await rig.session.close() }
        await eventually("its time runs") { rig.clock.pending == [2] }
        rig.clock.pass(2)
        await close.value
        #expect(rig.logs("closed: time is up"))

        let during = try Rig(in: rig.folder) // while it hangs
        await during.launchWhileInUse()
        #expect(during.session.status.library == .failed(.inUse) && !during.session.status.isSaving)
        #expect(during.session.state.phase == .loop)
        gate.open()
        await hold.value
        await eventually("the attempt has ended") { !during.session.isOpening }
        await eventually("released") {
            if during.session.library == nil, !during.session.isOpening { Task { await during.session.openLibrary() } }
            if during.clock.pending.contains(0.25) { during.clock.pass(0.25) }
            return during.session.library != nil
        }
        await eventually("saving") { during.session.status.isSaving }
        await during.session.close()

        let after = try Rig(in: rig.folder)
        await after.session.launch()
        #expect(after.session.status.library == .open && after.session.status.isSaving)
        #expect(after.session.state.phase == .loop)
        await after.session.close()
    }

    // MARK: Two copies

    enum Meanwhile: CaseIterable, Sendable { case edited, editedInBoth, gone, damaged }

    /// The first copy goes on after the second has read the show, and ends. Then "Try again" in the second.
    @Test(arguments: Meanwhile.allCases) func aSecondCopyNeverLosesTheShowOfTheFirst(_ meanwhile: Meanwhile) async throws {
        let first = try Rig(.after([.command(.goLoop), nil], in: Show(loop: .L)))
        await first.session.launch()
        await eventually("saved") { first.saved.values.last == first.session.state }
        let second = try Rig(in: first.folder)
        await second.launchWhileInUse()
        #expect(second.session.state.show.queue.isEmpty)

        first.session.edit { $0.queue = [.A, .B] }
        let shown = first.session.state.show
        await first.session.close()
        let file = first.folder.showFile
        if meanwhile == .gone { try FileManager.default.removeItem(at: file) }
        if meanwhile == .damaged { try Data("no".utf8).write(to: file) }
        let left = try? Data(contentsOf: file)
        if meanwhile == .editedInBoth { second.session.edit { $0.queue = [.S] } }
        let own = second.session.state.show, playback = second.session.state.playback?.id
        #expect(second.session.status.otherShow == nil)

        await eventually("the attempt has ended") { !second.session.isOpening }
        await second.session.openLibrary()
        await eventually("saved") { second.session.status.isSaving && second.saved.values.last == second.session.state }
        #expect(second.session.state.playback?.id == playback) // the stage goes on
        let beside = try first.folder.names().filter { $0.hasPrefix("show.json.") }
        switch meanwhile {
        case .edited:
            #expect(second.session.state.show.queue.map(\.id) == shown.queue.map(\.id))
            #expect(second.session.status.otherShow == .taken)
            #expect(beside.isEmpty)
        case .editedInBoth:
            guard case .keptAside(let aside) = second.session.status.otherShow else {
                Issue.record("not kept aside")
                break
            }
            #expect(try Data(contentsOf: aside) == left)
            #expect(beside == [aside.lastPathComponent])
            #expect(second.session.state.show.queue.map(\.id) == own.queue.map(\.id))
        case .gone:
            #expect(second.session.state.show.loop?.id == own.loop?.id)
            #expect(second.session.status.otherShow == nil && beside.isEmpty)
        case .damaged:
            guard case .unreadable(.corrupt, let aside?) = second.session.status.show else {
                Issue.record("not moved aside")
                break
            }
            #expect(try Data(contentsOf: aside) == left)
            #expect(second.session.state.show.loop?.id == own.loop?.id)
        }
        #expect(try ShowSnapshot.decode(Data(contentsOf: file)).state.show == second.session.state.show)
        await second.session.close()
    }

    /// Without a copy of the other show nothing is saved, and it is tried again.
    @Test func aShowThatCannotBeKeptAsideIsNotWrittenOver() async throws {
        let first = try Rig(.after([.command(.goLoop), nil], in: Show(loop: .L)))
        await first.session.launch()
        await eventually("saved") { first.saved.values.last == first.session.state }
        let second = try Rig(in: first.folder)
        await second.launchWhileInUse()
        first.session.edit { $0.queue = [.A] }
        await first.session.close()
        second.session.edit { $0.queue = [.B] }
        let left = try Data(contentsOf: first.folder.showFile)
        let path = first.folder.url.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path) }

        await eventually("the attempt has ended") { !second.session.isOpening }
        await second.session.openLibrary()
        await eventually("waits") { second.clock.pending == [5] && second.logs("cannot be kept aside") }
        #expect(!second.session.status.isSaving && second.saved.values.isEmpty)
        #expect(try Data(contentsOf: first.folder.showFile) == left)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        second.clock.pass(5)
        await eventually("saved") { second.session.status.isSaving && second.saved.values.last == second.session.state }
        guard case .keptAside(let aside) = second.session.status.otherShow else {
            Issue.record("not kept aside")
            return
        }
        #expect(try Data(contentsOf: aside) == left)
        await second.session.close()
    }

    /// This copy saved over a damaged library, then another copy had it: the file is no longer known.
    @Test func aFileLostToAnotherCopyIsKeptAsideToo() async throws {
        let answers = Record<Int>()
        let rig = try Rig(.after([.command(.goLoop), nil], in: Show(loop: .L)), open: { root async throws(LibraryError) in
            answers.add(1)
            switch answers.values.count {
            case 1: throw .damaged
            case 2: throw .inUse
            default: return try await Library.open(root: root)
            }
        })
        await rig.session.launch()
        await eventually("saved") { rig.saved.values.last == rig.session.state }
        let retry = Task { await rig.session.openLibrary() }
        await eventually("asks again") { rig.clock.pending == [0.25, 5] }
        rig.clock.pass(5)
        await retry.value
        #expect(rig.session.status.library == .failed(.inUse))
        let other = ShowState.after([.command(.goLoop), nil], in: Show(loop: .L, queue: [.A, .B]))
        try ShowFile(url: rig.folder.showFile).write(other)
        let left = try Data(contentsOf: rig.folder.showFile)
        rig.clock.pass(0.25)
        await eventually("the attempt has ended") { !rig.session.isOpening }
        await rig.session.openLibrary()
        await eventually("saving") { rig.session.status.isSaving }
        guard case .keptAside(let aside) = rig.session.status.otherShow else {
            Issue.record("not kept aside")
            return
        }
        #expect(try Data(contentsOf: aside) == left)
        await rig.session.close()
    }

    @Test func leftoversOfASaveAreRemovedByWhoeverHasTheLibraryOnly() async throws {
        let folder = try TemporaryFolder()
        let id = UUID().uuidString
        let kept = ["show.json.new-", "show.json.new-1", "show.json.new-\(UUID().uuidString.lowercased())", "show.json.new-\(id)x",
                    "other.json.new-\(id)", "show.json.unreadable-1-\(id)"]
        let leftover = "show.json.new-\(id)"
        for name in kept + [leftover] { try Data("half".utf8).write(to: folder.url.appendingPathComponent(name)) }

        let other = try await Library.open(root: Rig.places(in: folder).libraryRoot)
        let second = try Rig(in: folder)
        await second.launchWhileInUse()
        #expect(try folder.names() == (kept + [leftover, "Library"]).sorted()) // it may be the other's save
        await second.session.close()
        await other.close()

        let damaged = try Rig(in: folder, open: neverOpens)
        await damaged.session.launch()
        #expect(try folder.names().contains(leftover)) // nobody knows whose it is
        await damaged.session.close()

        let rig = try Rig(in: folder)
        await rig.session.launch()
        #expect(try folder.names() == (kept + ["Library"]).sorted())
        await rig.session.close()
    }

    // MARK: Copies of decks outside the show

    @Test(arguments: [false, true]) func aDeckRemovedWhileOnStageIsRefreshed(byARestart: Bool) async throws {
        let place = try await prepared("A")
        let entry = place.entries[0]
        let show = Show(loop: .L, queue: [entry.makeItem()])
        let rig = try Rig(ShowState(show: show), in: place.folder)
        await rig.session.launch()
        let library = try #require(rig.session.library)
        rig.session.send(.goNextInQueue)
        rig.session.edit { $0.queue = [] }
        let playback = try #require(rig.session.state.playback), made = rig.factory.asked.count
        try await library.setPDFNotes(.right, for: entry.id)
        await eventually("refreshed") { rig.session.state.playback?.item.pdfNotes == .right }
        #expect(rig.session.state.playback?.id == playback.id) // the same player, on the same stage
        #expect(rig.session.state.playback?.isOutdated == true)
        #expect(rig.factory.asked.count == made)

        var run = rig
        if byARestart {
            // As an earlier version could have left it: the copy on stage is still the old one.
            await rig.session.close()
            var old = ShowState.after([.command(.goNextInQueue), nil], in: show)
            old = ShowReducer.reduce(old, .showEdited(Show(loop: .L))).state
            run = try Rig(old, in: place.folder)
            await run.session.launch()
        } else {
            run.session.send(.goLoop)
        }
        run.session.send(.returnTo(playback.item.id, slide: 1))
        #expect(run.factory.asked.last { $0.id == playback.item.id }?.pdfNotes == .right)
        #expect(run.session.state.phase == .presenting)
        #expect(run.session.state.playback?.isOutdated == false)
        await run.session.close()
    }

    /// The interrupted deck and the last presented one are two versions of one deck: the newer one counts.
    @Test func theOfferKeepsTheNewerSettingsOfTheDeck() async throws {
        let place = try await prepared("A")
        var old = place.entries[0].makeItem()
        old.safeMode = nil // so that both copies are out of date
        var held = old
        held.endPolicy = .hold
        var state = ShowState.after([.command(.goNextInQueue), nil, .command(.goLoop), nil], in: Show(loop: .L, queue: [old]))
        for event in [ShowEvent.showEdited(Show(loop: .L, queue: [held])), .command(.goItem(old.id)), .showEdited(Show(loop: .L))] {
            state = ShowReducer.reduce(state, event).state
        }
        try #require(state.lastPresented?.item == old && state.playback?.item == held)

        let rig = try Rig(state, in: place.folder)
        await rig.session.launch()
        #expect(rig.session.offer?.item.endPolicy == .hold)
        #expect(rig.session.offer?.item.safeMode == place.entries[0].safeMode)
        rig.session.send(.dismissResume)
        let last = rig.session.state.lastPresented
        #expect(last?.item.endPolicy == .hold && last?.slide == 1)
        #expect(last?.item.safeMode == place.entries[0].safeMode)
        await rig.session.close()
    }
}
