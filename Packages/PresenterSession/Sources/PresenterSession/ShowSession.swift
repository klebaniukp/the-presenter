import Foundation
import Observation
import PresenterCore
import PresenterLibrary

public struct SessionStatus: Equatable, Sendable {
    public enum Library: Equatable, Sendable { case opening, open, failed(LibraryError) }
    public var isRunning = false // from `launch` to `close`; otherwise commands and edits are ignored
    public var library = Library.opening
    public var show: ShowLoadResult? // nil until loaded
    /// False: the last write failed, another copy of the app runs, or the library has not said yet whether one does.
    public var isSaving = true
}

/// The deck to offer again. The operator answers with `.returnTo(item.id, slide:)` or `.dismissResume`.
public struct ResumeOffer: Equatable, Sendable {
    public let item: Item // as the show has it now
    public let slide: Int
    public let savedAt: Date
    public let wasStarting: Bool // behind the curtain at the last save; it may have been seen before that
    /// Its file is no longer in the library. `.returnTo` is then ignored; `.goItem` still tries it.
    public let isMissing: Bool
}

/// One run of a show: brings the last one back, gets a stage up whatever fails, and saves every change.
@MainActor @Observable public final class ShowSession {
    public private(set) var state = ShowState(show: Show())
    public internal(set) var status = SessionStatus()
    /// For importing, renaming, checking again and thumbnails. To delete an entry, use `remove` of the session.
    public internal(set) var library: Library?

    static let missingEntry = PreflightResult(status: .red, issues: ["This file is no longer in the library."])

    @ObservationIgnored let places: SessionPlaces
    @ObservationIgnored let stage: SessionOutput
    @ObservationIgnored private let coordinator: PlayerCoordinator
    @ObservationIgnored let openRoot: @Sendable (URL) async throws(LibraryError) -> Library
    @ObservationIgnored private let write: @Sendable (ShowState) throws -> Void
    @ObservationIgnored private let resumeChecks: @Sendable (Library) async throws -> Void
    @ObservationIgnored let openSeconds: Double
    @ObservationIgnored let openRetrySeconds: Double
    @ObservationIgnored let closeSeconds: Double
    @ObservationIgnored private let retrySeconds: Double
    @ObservationIgnored let sleep: @Sendable (Double) async throws -> Void
    @ObservationIgnored let note: @Sendable (String) -> Void

    @ObservationIgnored private(set) var controller: ShowController?
    @ObservationIgnored var entries: [String: LibraryEntry]? // by library path; nil: no library
    /// Library paths known to have no entry. One that is merely unknown may be an import we have not heard of yet.
    @ObservationIgnored var missing: Set<String> = []
    @ObservationIgnored var isOpening = false
    @ObservationIgnored var hasSeenOtherCopy = false // in the present attempt to open
    @ObservationIgnored var openWaiter: CheckedContinuation<Void, Never>? // until the time to open is up
    @ObservationIgnored var closeWaiter: CheckedContinuation<Bool, Never>?
    @ObservationIgnored var isClosed = false
    @ObservationIgnored private var isBadFileInPlace = false // the show file is unreadable, and was only read
    @ObservationIgnored private var isMovingFile = false
    @ObservationIgnored var hasLaunched = false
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
         openSeconds: Double = 5, openRetrySeconds: Double = 0.25, closeSeconds: Double = 2, retrySeconds: Double = 5,
         sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
         note: @escaping @Sendable (String) -> Void = { SessionLog.record($0) }) {
        let file = ShowFile(url: places.showFile)
        self.places = places
        self.openRoot = open
        self.write = write ?? { try file.write($0) }
        self.resumeChecks = resumeChecks
        self.openSeconds = openSeconds
        self.openRetrySeconds = openRetrySeconds
        self.closeSeconds = closeSeconds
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
        guard !isClosed else { return }
        let mayMove = !mayBelongToOtherCopy
        let loaded = await loadShow(mayMove: mayMove)
        guard !isClosed else { return }
        status.show = loaded
        if case .unreadable = loaded { isBadFileInPlace = !mayMove }
        let restored: RestoredShow? = if case .restored(let show) = loaded { show } else { nil }
        startStage(after: restored)
    }

    /// Does not suspend, so nobody can act on a show that is not refreshed yet.
    private func startStage(after restored: RestoredShow?) {
        let controller = ShowController(state: restored?.state ?? ShowState(show: Show()), handler: coordinator)
        coordinator.controller = controller
        self.controller = controller
        state = controller.state
        if mayBelongToOtherCopy { status.isSaving = false } else { startSaving() }
        noteMissing()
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

    func resumeChecksIfDue() {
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
    private func loadShow(mayMove: Bool) async -> ShowLoadResult {
        let (file, began) = (places.showFile, ContinuousClock.now)
        let loaded = await withCheckedContinuation { waiter in
            DispatchQueue.global(qos: .userInitiated).async {
                waiter.resume(returning: mayMove ? ShowStateStore(fileURL: file).load(now: Date()) : Self.look(at: file))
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

    /// The file may belong to another copy of the app: `ShowStateStore.load` would move a bad one away from it.
    private nonisolated static func look(at file: URL) -> ShowLoadResult {
        guard FileManager.default.fileExists(atPath: file.path) else { return .nothingSaved }
        do throws(ShowSnapshotError) {
            guard let data = try? Data(contentsOf: file) else { throw .corrupt }
            return .restored(try ShowSnapshot.decode(data))
        } catch {
            return .unreadable(error, movedTo: nil)
        }
    }

    /// Whoever has the library has the show file too. While the library does not answer, nobody knows.
    private var mayBelongToOtherCopy: Bool { status.library == .opening || status.library == .failed(.inUse) }

    /// Also writes what changed while nothing was saved. A bad file that was only read is moved aside first.
    func startSaving() {
        guard stage.saver == nil, !isMovingFile, !isClosed else { return }
        guard isBadFileInPlace else { return makeSaver() }
        status.isSaving = false
        isMovingFile = true
        Task {
            let loaded = await loadShow(mayMove: true)
            isMovingFile = false
            if case .unreadable = loaded { status.show = loaded }
            isBadFileInPlace = false
            if !mayBelongToOtherCopy { startSaving() }
        }
    }

    private func makeSaver() {
        status.isSaving = true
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

    // MARK: Running

    public func send(_ command: OperatorCommand) {
        if case .returnTo(let id, _) = command, let offer, offer.isMissing, offer.item.id == id {
            return note("resume refused: no entry, item=\(id.rawValue)")
        }
        send(.command(command))
    }

    public func send(_ action: InputAction) { send(.input(action)) }

    private func send(_ event: ShowEvent) {
        guard status.isRunning, let controller else { return note("input ignored: not running") }
        controller.send(event)
    }

    /// The only way to change the show. Brings every item up to date with the library on the way, and does not suspend,
    /// so two changes cannot overwrite each other. Not from inside a `StageOutput` call.
    public func edit(_ change: (inout Show) -> Void) {
        guard status.isRunning, let controller else { return note("edit ignored: not running") }
        self.change(controller, change)
    }

    /// True if there was something to change.
    @discardableResult func change(_ controller: ShowController, _ change: (inout Show) -> Void) -> Bool {
        let old = controller.state.show
        var show = old
        change(&show)
        show.loop = show.loop.map(refreshed)
        show.situational = show.situational.map(refreshed)
        show.queue = show.queue.map(refreshed)
        show = show.normalized() // as the core will hold it
        // These may have left the show, and can be started all the same.
        let resumable = resumePoints(controller.state).filter { refreshed($0) != $0 }.map(refreshed)
        guard show != old || !resumable.isEmpty else { return false }
        controller.send(.showEdited(show, resumable: resumable))
        return true
    }

    private func resumePoints(_ state: ShowState) -> [Item] {
        [state.interruption?.point.item, state.lastPresented?.item].compactMap(\.self)
    }

    /// With the library just opened: what the show names and the library does not have is gone.
    func noteMissing() {
        guard let entries, let state = controller?.state else { return }
        let show = state.show
        let items = show.queue + [show.loop, show.situational].compactMap(\.self) + resumePoints(state)
        missing.formUnion(items.lazy.map(\.libraryPath).filter { entries[$0] == nil })
    }

    /// Without a library, items stay as they were saved. One without an entry stays too, with a red badge: dropping it
    /// would change the operator's queue silently, and it may still play.
    private func refreshed(_ item: Item) -> Item {
        if let current = entries?[item.libraryPath]?.refresh(item) { return current }
        guard missing.contains(item.libraryPath) else { return item }
        var item = item
        item.preflight = Self.missingEntry
        return item
    }

    /// The deck that was on stage or starting when the last run ended, until any deck starts or it is dismissed.
    public var offer: ResumeOffer? {
        guard let interruption = state.interruption else { return nil }
        let saved = interruption.point.item
        let items = state.show.queue + [state.show.loop, state.show.situational].compactMap(\.self)
        let item = items.first { $0.id == saved.id } ?? saved
        return ResumeOffer(item: item, slide: interruption.point.slide,
                           savedAt: Date(timeIntervalSince1970: interruption.savedAt), wasStarting: interruption.wasStarting,
                           isMissing: missing.contains(item.libraryPath))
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

    static func milliseconds(since began: ContinuousClock.Instant) -> Int64 {
        Int64((ContinuousClock.now - began) / .milliseconds(1))
    }
}
