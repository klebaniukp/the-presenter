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

private let neverOpens: Rig.Open = { _ async throws(LibraryError) in throw .damaged }

@MainActor @Suite(.timeLimit(.minutes(1))) struct FollowTests {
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
        #expect(rig.session.status.isSaving)
        #expect(rig.session.state.show.queue[0].preflight == ShowSession.missingEntry)
        await eventually("saved without a further change") { rig.saved.values.last == rig.session.state }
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
            let rig = try Rig(.after([.command(.goLoop), nil]), in: folder)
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
        let close = Task { await rig.session.close() }
        await eventually("its time runs") { rig.clock.pending == [2] }
        rig.clock.pass(2)
        await close.value
        #expect(rig.logs("closed: saved=false"))
        #expect(rig.saved.values.isEmpty) // it hangs still
        try await Library.open(root: rig.places.libraryRoot).close()
        gate.open()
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
}
