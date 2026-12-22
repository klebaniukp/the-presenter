import Foundation
import Observation
import PresenterCore
import PresenterLibrary

public struct SessionStatus: Equatable, Sendable {
    public enum Library: Equatable, Sendable { case opening, open, failed(LibraryError) }
    public var isRunning = false // before that, commands and edits are ignored
    public var library = Library.opening
    public var show: ShowLoadResult? // nil until loaded
    public var isSaving = true // false: the last write failed, or another copy of the app runs
}

/// The deck to offer again. The operator answers with `.returnTo(item.id, slide:)` or `.dismissResume`.
public struct ResumeOffer: Equatable, Sendable {
    public let item: Item // as the show has it now
    public let slide: Int
    public let savedAt: Date
    public let wasStarting: Bool // behind the curtain at the last save; it may have been seen before that
}

/// One run of a show: brings the last one back, gets a stage up whatever fails, and saves every change.
@MainActor @Observable public final class ShowSession {
    public private(set) var state = ShowState(show: Show())
    public private(set) var status = SessionStatus()
    public private(set) var library: Library?

    static let missingEntry = PreflightResult(status: .red, issues: ["This file is no longer in the library."])

    @ObservationIgnored private let places: SessionPlaces
    @ObservationIgnored private let stage: SessionOutput
    @ObservationIgnored private let coordinator: PlayerCoordinator
    @ObservationIgnored private let openLibrary: @Sendable (URL) async throws(LibraryError) -> Library
    @ObservationIgnored private let write: @Sendable (ShowState) throws -> Void
    @ObservationIgnored private let resumeChecks: @Sendable (Library) async throws -> Void
    @ObservationIgnored private let openSeconds: Double
    @ObservationIgnored private let retrySeconds: Double
    @ObservationIgnored private let sleep: @Sendable (Double) async throws -> Void
    @ObservationIgnored private let note: @Sendable (String) -> Void

    @ObservationIgnored private var controller: ShowController?
    @ObservationIgnored private var entries: [String: LibraryEntry]? // by library path; nil: no library
    @ObservationIgnored private var openWaiter: CheckedContinuation<Void, Never>? // `launch`, until its time is up
    @ObservationIgnored private var hasLaunched = false
    @ObservationIgnored private var hasStartedStage = false
    @ObservationIgnored private var hasSettled = false // the first start has ended, well or badly
    @ObservationIgnored private var hasResumedChecks = false

    /// `factory` makes its players from `places.libraryRoot`: they play without an open library too.
    public convenience init(places: SessionPlaces, factory: any PlayerFactory, output: any StageOutput) {
        self.init(places: places, factory: factory, output: output,
                  open: { root async throws(LibraryError) in try await Library.open(root: root) })
    }

    /// For tests: every wait goes through `sleep`, every line of the log through `note`.
    init(places: SessionPlaces, factory: any PlayerFactory, output: any StageOutput,
         open: @escaping @Sendable (URL) async throws(LibraryError) -> Library,
         write: (@Sendable (ShowState) throws -> Void)? = nil,
         resumeChecks: @escaping @Sendable (Library) async throws -> Void = ShowSession.resumeUnfinished,
         openSeconds: Double = 5, retrySeconds: Double = 5,
         sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
         note: @escaping @Sendable (String) -> Void = { SessionLog.record($0) }) {
        let file = ShowFile(url: places.showFile)
        self.places = places
        self.openLibrary = open
        self.write = write ?? { try file.write($0) }
        self.resumeChecks = resumeChecks
        self.openSeconds = openSeconds
        self.retrySeconds = retrySeconds
        self.sleep = sleep
        self.note = note
        stage = SessionOutput(target: output)
        coordinator = PlayerCoordinator(factory: factory, output: stage, sleep: sleep)
        stage.logged = { [weak self] entry, state in self?.record(entry, state) }
    }

    // MARK: Launch

    /// Once. Returns when the stage has been told to start. Nothing that fails here keeps the stage from coming up.
    public func launch() async {
        guard !hasLaunched else { return note("launch ignored: called before") }
        hasLaunched = true
        await openLibraryInTime()
        let loaded = await loadShow()
        status.show = loaded
        let restored: RestoredShow? = if case .restored(let show) = loaded { show } else { nil }
        startStage(after: restored)
    }

    /// Does not suspend, so nobody can act on a show that is not refreshed yet.
    private func startStage(after restored: RestoredShow?) {
        let controller = ShowController(state: restored?.state ?? ShowState(show: Show()), handler: coordinator)
        coordinator.controller = controller
        self.controller = controller
        state = controller.state
        if !isOtherCopyRunning { startSaving() }
        // First: a saved item may name an asset folder that opening the library has deleted.
        change(controller) { _ in }
        status.isRunning = true
        if let offer {
            note("resume offered: item=\(offer.item.id.rawValue) slide=\(offer.slide) starting=\(offer.wasStarting)")
        }

        let plan = StagePlan(after: restored)
        let last = restored?.source?.rawValue ?? "nothing"
        let start = plan.start.map { "\($0)" } ?? "nothing"
        note("stage: last=\(last) starting=\(restored?.wasStarting ?? false), start=\(start) black=\(plan.isBlack)")
        for event in plan.events { controller.send(event) }
        hasStartedStage = true
        settle()
    }

    /// The file checks can crash the app, so they wait until the stage is up. Every start has a time limit: this comes.
    private func settle() {
        guard hasStartedStage, !hasSettled else { return }
        if case .transitioning = state.content { return }
        hasSettled = true
        resumeChecksIfDue()
    }

    private func resumeChecksIfDue() {
        guard hasSettled, !hasResumedChecks, let library else { return }
        hasResumedChecks = true
        Task { [resumeChecks, note] in
            do {
                try await resumeChecks(library)
                note("unfinished checks resumed")
            } catch {
                note("unfinished checks not resumed: error \((error as NSError).code)")
            }
        }
    }

    /// A function, not a closure: the compiler took one for running on the library already, and warned of its `await`.
    private nonisolated static func resumeUnfinished(in library: Library) async { await library.resumeUnfinished() }

    // MARK: The show file

    /// No time limit: giving up would bring up an empty show, and then save it over the real one.
    private func loadShow() async -> ShowLoadResult {
        let (file, isOthers, began) = (places.showFile, isOtherCopyRunning, ContinuousClock.now)
        let loaded = await withCheckedContinuation { waiter in
            DispatchQueue.global(qos: .userInitiated).async {
                waiter.resume(returning: isOthers ? Self.look(at: file) : ShowStateStore(fileURL: file).load(now: Date()))
            }
        }
        let outcome = switch loaded {
        case .nothingSaved: "nothing saved"
        case .restored: "restored"
        case .unreadable(let error, let aside): "unreadable \(error), \(aside == nil ? "not moved" : "kept aside")"
        }
        note("show load: \(outcome), \(Self.milliseconds(since: began)) ms")
        return loaded
    }

    /// The file belongs to the other copy of the app: `ShowStateStore.load` would move a bad one away from it.
    private nonisolated static func look(at file: URL) -> ShowLoadResult {
        guard FileManager.default.fileExists(atPath: file.path) else { return .nothingSaved }
        do throws(ShowSnapshotError) {
            guard let data = try? Data(contentsOf: file) else { throw .corrupt }
            return .restored(try ShowSnapshot.decode(data))
        } catch {
            return .unreadable(error, movedTo: nil)
        }
    }

    private var isOtherCopyRunning: Bool { status.library == .failed(.inUse) }

    private func startSaving() {
        stage.saver = ShowSaver(retrySeconds: retrySeconds, write: write, failing: { [weak self] isFailing in
            // The main queue keeps the order of a failure and the recovery after it; two tasks need not.
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.stage.saver != nil else { return }
                    self.status.isSaving = !isFailing
                }
            }
        }, sleep: sleep)
    }

    // MARK: The library

    /// Returns with the library's answer or when the time is up. An answer after that is taken as well.
    private func openLibraryInTime() async {
        await withCheckedContinuation { waiter in
            openWaiter = waiter
            let began = ContinuousClock.now
            let timer = Task { [weak self, sleep, openSeconds] in
                guard (try? await sleep(openSeconds)) != nil, let self, openWaiter != nil else { return }
                note("library open: no answer after \(openSeconds) s, going on without it")
                stopWaiting()
            }
            Task { [weak self, openLibrary, root = places.libraryRoot] in
                do throws(LibraryError) {
                    let library = try await openLibrary(root)
                    let entries = await library.entries
                    self?.attach(library, entries, since: began)
                } catch {
                    self?.libraryFailed(error, since: began)
                }
                timer.cancel()
                self?.stopWaiting()
            }
        }
    }

    private func stopWaiting() {
        openWaiter?.resume()
        openWaiter = nil
    }

    /// In time, or late with the show running: then the show catches up here.
    private func attach(_ library: Library, _ entries: [LibraryEntry], since began: ContinuousClock.Instant) {
        self.library = library
        self.entries = Dictionary(entries.map { ($0.libraryPath, $0) }) { first, _ in first }
        status.library = .open
        note("library open: \(entries.count) entries, late=\(openWaiter == nil), \(Self.milliseconds(since: began)) ms")
        guard status.isRunning else { return } // `launch` does the rest
        edit { _ in }
        resumeChecksIfDue()
    }

    private func libraryFailed(_ error: LibraryError, since began: ContinuousClock.Instant) {
        status.library = .failed(error)
        note("library open: failed \(error), late=\(openWaiter == nil), \(Self.milliseconds(since: began)) ms")
        guard error == .inUse else { return }
        // The show file belongs to the other copy too.
        stage.saver = nil
        status.isSaving = false
    }

    // MARK: Running

    public func send(_ command: OperatorCommand) { send(.command(command)) }
    public func send(_ action: InputAction) { send(.input(action)) }

    private func send(_ event: ShowEvent) {
        guard status.isRunning, let controller else { return note("input ignored: not running yet") }
        controller.send(event)
    }

    /// The only way to change the show. Brings every item up to date with the library on the way, and does not suspend,
    /// so two changes cannot overwrite each other. Not from inside a `StageOutput` call.
    public func edit(_ change: (inout Show) -> Void) {
        guard status.isRunning, let controller else { return note("edit ignored: not running yet") }
        self.change(controller, change)
    }

    private func change(_ controller: ShowController, _ change: (inout Show) -> Void) {
        let old = controller.state.show
        var show = old
        change(&show)
        show.loop = show.loop.map(refreshed)
        show.situational = show.situational.map(refreshed)
        show.queue = show.queue.map(refreshed)
        show = show.normalized() // as the core will hold it
        if show != old { controller.send(.showEdited(show)) }
    }

    /// Without a library, items stay as they were saved. One without an entry stays too, with a red badge: dropping it
    /// would change the operator's queue silently, and it may still play.
    private func refreshed(_ item: Item) -> Item {
        guard let entries else { return item }
        if let current = entries[item.libraryPath]?.refresh(item) { return current }
        var item = item
        item.preflight = Self.missingEntry
        return item
    }

    /// The deck that was on stage or starting when the last run ended, until any deck starts or it is dismissed.
    public var offer: ResumeOffer? {
        guard let interruption = state.interruption else { return nil }
        let saved = interruption.point.item
        let items = state.show.queue + [state.show.loop, state.show.situational].compactMap(\.self)
        return ResumeOffer(item: items.first { $0.id == saved.id } ?? refreshed(saved), slide: interruption.point.slide,
                           savedAt: Date(timeIntervalSince1970: interruption.savedAt), wasStarting: interruption.wasStarting)
    }

    private func record(_ entry: LogEntry, _ new: ShowState) {
        let offered = state.interruption?.point.item.id
        state = new
        note(SessionLog.line(for: entry))
        if let offered, new.interruption == nil {
            let end = switch entry.event {
            case .command(.dismissResume): "dismissed"
            case .command(.returnTo(offered, _)): "taken"
            default: "ended by another start"
            }
            note("resume offer \(end): item=\(offered.rawValue)")
        }
        settle()
    }

    private static func milliseconds(since began: ContinuousClock.Instant) -> Int64 {
        Int64((ContinuousClock.now - began) / .milliseconds(1))
    }
}
