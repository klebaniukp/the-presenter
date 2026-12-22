import CoreGraphics
import Foundation
import os
import PresenterCore
import PresenterLibrary
import Testing
@testable import PresenterSession

// The fake player, factory and output are small versions of those in PresenterCore's `PlayerCoordinatorTests`:
// a test target cannot import another package's tests.

extension Item {
    static let L = fixture("L"), S = fixture("S"), A = fixture("A"), B = fixture("B")

    static func fixture(_ title: String) -> Item {
        Item(title: title, kind: .pdf, source: SourceFile(originalPath: "/decks/\(title)"), libraryPath: "items/\(title)",
             preflight: PreflightResult(status: .green))
    }
}

extension Show {
    /// Loop L, situational S (not armed), queue A, B.
    static let fixture = Show(loop: .L, situational: .S, queue: [.A, .B])

    func with(_ change: (inout Show) -> Void) -> Show {
        var copy = self
        change(&copy)
        return copy
    }
}

extension ShowState {
    /// What the core makes of `events`. The player on stage answers with `started` where an event is nil.
    static func after(_ events: [ShowEvent?], in show: Show = .fixture) -> ShowState {
        events.reduce(ShowState(show: show)) { state, event in
            let started = ShowEvent.player(state.playback?.id ?? PlaybackID(0), .started(Position(slide: 1, count: 9)))
            return ShowReducer.reduce(state, event ?? started).state
        }
    }

    /// Deck A on stage, at slide 3.
    static func deckAtThree(in show: Show = .fixture) -> ShowState {
        let on = after([.command(.goNextInQueue), nil], in: show)
        guard let id = on.playback?.id else { return on }
        return ShowReducer.reduce(on, .player(id, .positionChanged(Position(slide: 3, count: 9)))).state
    }
}

@MainActor final class FakePlayer: Player {
    enum Behaviour { case plays, waits, fails }
    let name: String
    private let behaviour: Behaviour, journal: Record<String>
    private var events: PlayerEventSink?
    var isMuted = false
    let slideCount: Int? = 9, position: Position? = nil, mediaTime: MediaTime? = nil

    init(_ name: String, _ behaviour: Behaviour, _ journal: Record<String>) {
        self.name = name; self.behaviour = behaviour; self.journal = journal
    }

    func preload() async throws(PlayerError) {}
    func start(at slide: Int, loops: Bool, events: @escaping PlayerEventSink) {
        journal.add("start \(name) \(slide)")
        self.events = events
        switch behaviour {
        case .plays: events(.started(Position(slide: slide, count: 9)))
        case .waits: break
        case .fails: events(.failed(reason: "SECRET reason"))
        }
    }
    func send(_ event: PlayerEvent) { events?(event) }
    func next() {}
    func previous() {}
    func goTo(slide: Int) {}
    func stop() {}
    func notes(for slide: Int) async -> String? { nil }
}

@MainActor final class FakeFactory: PlayerFactory {
    let journal: Record<String>
    var behaviours: [String: FakePlayer.Behaviour] = [:] // by "title mode"; missing: plays
    var refused: Set<String> = [] // no player is made
    private(set) var asked: [Item] = []
    private(set) var players: [FakePlayer] = []
    init(_ journal: Record<String>) { self.journal = journal }

    func makePlayer(for item: Item, mode: PlaybackMode) throws(PlayerError) -> any Player {
        let name = "\(item.title) \(mode.rawValue)"
        journal.add("make \(name)")
        asked.append(item)
        if refused.contains(name) { throw .fileMissing }
        let player = FakePlayer(name, behaviours[name] ?? .plays, journal)
        players.append(player)
        return player
    }
}

@MainActor final class FakeOutput: StageOutput {
    private(set) var effects: [ShowEffect] = []
    func attach(_ player: any Player, as id: PlaybackID) {}
    func detach(_ id: PlaybackID) {}
    func handle(_ effect: ShowEffect, state: ShowState) { effects.append(effect) }

    var covers: [Cover] { effects.compactMap { if case .setCover(let cover) = $0 { cover } else { nil } } }
    var notices: [OperatorNotice] { effects.compactMap { if case .notify(let notice) = $0 { notice } else { nil } } }
}

/// Time that passes only when a test says so. A cancelled wait ends at once, as `Task.sleep` does.
final class ManualClock: Sendable {
    private struct Waits { var open: [UUID: (Double, CheckedContinuation<Void, any Error>)] = [:]; var cancelled: Set<UUID> = [] }
    private let waits = OSAllocatedUnfairLock(initialState: Waits())
    var pending: [Double] { waits.withLock { $0.open.values.map(\.0).sorted() } }

    func sleep(_ seconds: Double) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter in
                let isCancelled = waits.withLock {
                    if $0.cancelled.contains(id) { return true }
                    $0.open[id] = (seconds, waiter)
                    return false
                }
                if isCancelled { waiter.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let waiter = waits.withLock { waits in
                waits.cancelled.insert(id)
                return waits.open.removeValue(forKey: id)?.1
            }
            waiter?.resume(throwing: CancellationError())
        }
    }

    /// Ends the waits of exactly this length.
    func pass(_ seconds: Double) {
        let due = waits.withLock { waits in
            let due = waits.open.filter { $0.value.0 == seconds }
            for id in due.keys { waits.open[id] = nil }
            return due.values.map(\.1)
        }
        for waiter in due { waiter.resume() }
    }
}

/// Holds threads until it is opened, for good, as a volume that does not answer does.
final class Gate: Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    let wasOnMainThread = Record<Bool>()
    // The limit only turns a hang into a failure.
    func block() { wasOnMainThread.add(pthread_main_np() != 0); _ = semaphore.wait(timeout: .now() + 20); semaphore.signal() }
    func open() { semaphore.signal() }
}

@MainActor func eventually(_ what: String, sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(20)
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("not in time: \(what)", sourceLocation: sourceLocation)
            return
        }
        try? await Task.sleep(for: .milliseconds(1))
    }
}

/// Closes the sessions of a test and then removes its folders, whatever the test does. Not left to `deinit`: a save that
/// is still under way makes a removed folder again, and the last test's `deinit` may come after the end of the process.
final class CleanUp: Sendable {
    @TaskLocal static var current: CleanUp?
    @MainActor private var sessions: [(session: ShowSession, clock: ManualClock)] = []
    private let folders = Record<TemporaryFolder>()

    @MainActor func add(_ session: ShowSession, _ clock: ManualClock = ManualClock()) { sessions.append((session, clock)) }
    func add(_ folder: TemporaryFolder) { folders.add(folder) }

    @MainActor func run() async {
        for (session, clock) in sessions {
            await session.close()
            await eventually("an attempt to open has ended") {
                clock.pass(0.25)
                return !session.isOpening
            }
        }
        sessions = []
        for folder in folders.values {
            folder.remove()
            #expect(!FileManager.default.fileExists(atPath: folder.url.path(percentEncoded: false)), "a folder is left")
        }
    }
}

struct CleansUp: SuiteTrait, TestTrait, TestScoping {
    let isRecursive = true

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @concurrent @Sendable () async throws -> Void) async throws {
        guard testCase != nil else { return try await function() } // the suite itself
        let cleanUp = CleanUp()
        do {
            try await CleanUp.$current.withValue(cleanUp) { try await function() }
        } catch {
            await cleanUp.run()
            throw error
        }
        await cleanUp.run()
    }
}

extension Trait where Self == CleansUp { static var cleansUp: Self { Self() } }

/// Keeps an actor's queue busy, as a file call that does not answer does.
extension Library {
    func hold(_ gate: Gate) { gate.block() }
}

/// A session in a folder of its own, with fakes around it and a real library unless the test gives another `open`.
@MainActor final class Rig {
    typealias Open = @Sendable (URL) async throws(LibraryError) -> Library
    nonisolated static let realOpen: Open = { root async throws(LibraryError) in try await Library.open(root: root) }

    let folder: TemporaryFolder
    let journal = Record<String>() // calls on the fakes and, with "log: ", the log
    let saved = Record<ShowState>()
    let clock = ManualClock()
    let factory: FakeFactory
    let output = FakeOutput()
    let session: ShowSession
    var places: SessionPlaces { Self.places(in: folder) }

    static func places(in folder: TemporaryFolder) -> SessionPlaces {
        SessionPlaces(libraryRoot: folder.url.appendingPathComponent("Library", isDirectory: true), showFile: folder.showFile)
    }

    init(_ state: ShowState? = nil, in folder: TemporaryFolder? = nil, open: @escaping Open = realOpen,
         resumeError: (any Error)? = nil, willWrite: @escaping @Sendable () -> Void = {}, isHeld: Bool = true) throws {
        let folder = try folder ?? TemporaryFolder()
        self.folder = folder
        let file = ShowFile(url: folder.showFile)
        if let state { try file.write(state, at: Date(timeIntervalSince1970: 1_800_000_000)) }
        factory = FakeFactory(journal)
        session = ShowSession(
            places: Self.places(in: folder), factory: factory, output: output,
            open: { [journal] root async throws(LibraryError) in
                journal.add("open")
                return try await open(root)
            },
            write: { [saved] state in
                willWrite()
                try file.write(state)
                saved.add(state)
            },
            resumeChecks: { [journal] library in
                journal.add("resume")
                if let resumeError { throw resumeError }
                await library.resumeUnfinished()
            },
            sleep: { [clock] in try await clock.sleep($0) }, note: { [journal] in journal.add("log: \($0)") })
        if isHeld { CleanUp.current?.add(session, clock) }
    }

    /// For an `open` that says `inUse` each time: launches, and lets the time to open run out.
    func launchWhileInUse() async {
        let launch = Task { await session.launch() }
        await eventually("asks again") { clock.pending == [0.25, 5] }
        clock.pass(5)
        await launch.value
        clock.pass(0.25) // the open task ends
    }

    /// The calls without the log.
    var calls: [String] { journal.values.filter { !$0.hasPrefix("log: ") } }
    func logs(_ text: String) -> Bool { journal.values.contains { $0.hasPrefix("log: ") && $0.contains(text) } }
    var edits: Int { journal.values.count { $0.hasPrefix("log: edit:") } }
}

/// Imports a one-page PDF and waits for its check.
func importDeck(_ title: String, into library: Library, from folder: TemporaryFolder) async throws -> LibraryEntry {
    let url = folder.url.appendingPathComponent("\(title).pdf", isDirectory: false)
    var box = CGRect(x: 0, y: 0, width: 160, height: 90)
    let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
    context.beginPDFPage(nil)
    context.setFillColor(CGColor(gray: Double(title.hashValue & 0xFF) / 255, alpha: 1))
    context.fill(box)
    context.endPDFPage()
    context.closePDF()
    let changes = await library.changes()
    guard case .added(let added) = try await library.importFile(at: url, progress: { _ in }) else {
        throw PlayerError.other("not added")
    }
    return try await checked(added.id, changes)
}

/// The entry when its check has ended.
func checked(_ id: LibraryID, _ changes: AsyncStream<LibraryChange>) async throws -> LibraryEntry {
    for await change in changes {
        if case .changed(let entry) = change, entry.id == id, entry.processing == .done { return entry }
    }
    throw PlayerError.other("the library closed first")
}
