import Foundation
import os
import PresenterCore

/// The speakers' files, copied to this Mac. An import copies and commits; checking the file and making its safe-mode
/// copy follow as a second stage, one entry at a time, which can be repeated and can be lost without harm.
///
/// Its queue does only short file work: one rename or one record at a time. Everything longer runs elsewhere.
public actor Library {
    private let queue = DispatchSerialQueue(label: "app.presenter.library", qos: .utility)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// Give this to `OwnPlayerFactory`. Has no link in it.
    public nonisolated let root: URL
    /// The names of what is in the library but could not be read. Left as it is.
    public let problems: [String]

    private let store: LibraryStore
    private let limits: LibraryLimits
    private let processor: any EntryProcessing
    private let abandoned: AbandonedWork
    private let system: LibrarySystem

    private var records: [LibraryID: LibraryRecord] = [:] // as on disk
    private var order: [LibraryID] = [] // newest first
    /// The asset folder that has the thumbnails, for `thumbnailURL`: an entry does not tell.
    private nonisolated let generations = OSAllocatedUnfairLock(initialState: [LibraryID: Int]())

    private var imports: [UUID: Task<Result<ImportOutcome, ImportError>, Never>] = [:]
    private var copying: UUID? // whose turn it is to copy
    private var line: [(turn: UUID, call: AsyncStream<Void>.Continuation)] = []

    /// The check that runs now.
    private struct Job {
        let id: LibraryID
        let work: UUID // its staging folder
        let earlierAttempts: Int
        var progress = 0.0
        var isCancelled = false // its result is not wanted any more
    }

    private var job: Job?
    private var jobTasks: [UUID: Task<Void, Never>] = [:] // by `Job.work`; one that has ended may still be cleaning up
    private var queued: Set<LibraryID> = []
    private var pending: ArraySlice<LibraryID> = [] // in order; one that is not in `queued` is skipped
    private var isPaused = false // too many threads are held; goes on when one returns

    private var subscribers: [UUID: AsyncStream<LibraryChange>.Continuation] = [:]
    private var closing: Task<Void, Never>?
    private var isClosed: Bool { closing != nil }

    // MARK: Open and close

    /// `Application Support/Presenter/Library` of this user. Not made here.
    public static func defaultRoot() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent("Presenter/Library", isDirectory: true)
    }

    /// Opens or makes the library at `root`. Nothing is checked until `resumeUnfinished`.
    public static func open(root: URL) async throws(LibraryError) -> Library {
        try await open(root: root, limits: LibraryLimits(), processor: EntryProcessor())
    }

    static func open(root: URL, limits: LibraryLimits, processor: any EntryProcessing, abandoned: AbandonedWork = .shared,
                     system: LibrarySystem = LibrarySystem()) async throws(LibraryError) -> Library {
        do {
            return try await uncancelled {
                let store = try LibraryStore(root: root)
                return Library(store, try store.recover(limits: limits), limits, processor, abandoned, system)
            }
        } catch let error as LibraryError {
            throw error
        } catch {
            throw .notWritable
        }
    }

    private init(_ store: LibraryStore, _ content: LibraryStore.Content, _ limits: LibraryLimits,
                 _ processor: any EntryProcessing, _ abandoned: AbandonedWork, _ system: LibrarySystem) {
        self.store = store
        self.limits = limits
        self.processor = processor
        self.abandoned = abandoned
        self.system = system
        root = store.paths.root
        problems = content.problems.sorted()
        for record in content.records { records[record.id] = record }
        order = content.records.sorted {
            $0.importedAt == $1.importedAt ? $0.id.log > $1.id.log : $0.importedAt > $1.importedAt
        }.map(\.id)
        let known = content.records.compactMap { record in record.assets.map { (record.id, $0.generation) } }
        generations.withLock { $0 = Dictionary(known) { first, _ in first } }
    }

    // The lock first: whoever sees the end of a stream may open the library again at once. Work that is going on holds the
    // library, so there is none.
    deinit {
        store.release()
        for subscriber in subscribers.values { subscriber.finish() }
    }

    /// Cancels what is going on, waits at most `closeSeconds` for it to end, and lets go of the lock. A check that was
    /// going on is `waiting` when the library is opened again. Afterwards nothing can be changed.
    public func close() async {
        let task = closing ?? Task { await shutDown() }
        closing = task
        await task.value
    }

    private func shutDown() async {
        queued = []
        pending = []
        job?.isCancelled = true
        let imports = Array(imports.values)
        let jobs = Array(jobTasks.values)
        for task in imports { task.cancel() }
        for task in jobs { task.cancel() }
        do {
            // Counted apart: a slow end is no hung check.
            try await withDeadline(seconds: limits.closeSeconds, abandoned: AbandonedWork()) {
                for task in imports { _ = await task.value }
                for task in jobs { await task.value }
            }
        } catch {
            LibraryLog.logger.error("library closed with work still going on")
        }
        store.release()
        for subscriber in subscribers.values { subscriber.finish() }
        subscribers = [:]
        LibraryLog.logger.notice("library closed")
    }

    // MARK: Reading

    /// Newest first.
    public var entries: [LibraryEntry] { order.compactMap(entry) }

    private func entry(_ id: LibraryID) -> LibraryEntry? {
        guard var entry = records[id]?.entry else { return nil }
        if let job, job.id == id, !job.isCancelled { entry.processing = .running(job.progress) }
        return entry
    }

    /// The picture of slide `slide`, 1-based; nil if there is none. The file is not looked at.
    public nonisolated func thumbnailURL(_ entry: LibraryEntry, slide: Int) -> URL? {
        guard slide >= 1, slide <= entry.thumbnailCount, let generation = generations.withLock({ $0[entry.id] }) else { return nil }
        return store.paths.itemFolder(entry.id)
            .appendingPathComponent(LibraryPaths.assetsName(generation: generation), isDirectory: true)
            .appendingPathComponent(LibraryPaths.thumbnailsName, isDirectory: true)
            .appendingPathComponent(LibraryPaths.slideName(slide), isDirectory: false)
    }

    /// Every change from now on, in the order it happened, which is the same for every subscriber. One stream per call:
    /// subscribe, then read `entries`. What a slow reader has not taken yet waits in its stream. Ends with `close`.
    public func changes() -> AsyncStream<LibraryChange> {
        let (stream, subscriber) = AsyncStream.makeStream(of: LibraryChange.self, bufferingPolicy: .unbounded)
        guard !isClosed else {
            subscriber.finish()
            return stream
        }
        let key = UUID()
        subscribers[key] = subscriber
        subscriber.onTermination = { [weak self] _ in Task { [weak self] in await self?.unsubscribe(key) } }
        return stream
    }

    private func unsubscribe(_ key: UUID) { subscribers[key] = nil }

    /// Does not wait for anyone.
    private func send(_ change: LibraryChange) {
        for subscriber in subscribers.values { subscriber.yield(change) }
    }

    private func sendChanged(_ id: LibraryID) {
        if let entry = entry(id) { send(.changed(entry)) }
    }

    // MARK: Import

    /// Copies the file or folder at `url` into the library. Either all of it becomes an entry, or nothing is left. A file
    /// that is there already, as the same kind, is not kept twice. `progress` is called on a background thread, a few
    /// times a second.
    public func importFile(at url: URL, progress: @escaping @Sendable (Double) -> Void) async throws(ImportError) -> ImportOutcome {
        guard !isClosed else { throw .libraryNotWritable }
        let work = UUID()
        // A task of its own, so that `close` can cancel it.
        let task = Task { () -> Result<ImportOutcome, ImportError> in
            do throws(ImportError) {
                return .success(try await importFile(at: url, through: work, progress: progress))
            } catch {
                return .failure(error)
            }
        }
        imports[work] = task
        let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        imports[work] = nil
        return try result.get()
    }

    private func importFile(at url: URL, through work: UUID,
                            progress: @escaping @Sendable (Double) -> Void) async throws(ImportError) -> ImportOutcome {
        let source = try await SourceInspector(libraryRoot: root, limits: limits, abandoned: abandoned).inspect(url)
        do throws(ImportError) {
            let record = try await stage(source, of: url, in: work, progress: progress)
            system.step(.willCommit)
            let outcome = try commit(record, from: work)
            if case .added = outcome {
                await finishing { $0.syncItems() }
            } else {
                await finishing { $0.discard(work) }
            }
            return outcome
        } catch {
            await finishing { $0.discard(work) }
            LibraryLog.logger.notice("import ended without an entry")
            throw error
        }
    }

    /// A whole entry in the staging folder `work`: the copy and its record, on the disk.
    private func stage(_ source: ImportSource, of url: URL, in work: UUID,
                       progress: @escaping @Sendable (Double) -> Void) async throws(ImportError) -> LibraryRecord {
        try await waitForTurn(work)
        defer { endTurn() }
        let store = store
        let folder = store.stagingFolder(work)
        try await staging(source) { try store.makeStagingFolder(work) }

        let id = LibraryID()
        let throttle = Throttle(interval: limits.progressInterval)
        let copy = try await FileCopier(limits: limits, abandoned: abandoned, system: system.copier)
            .copy(source, id: id, into: folder) { if throttle.passes() || $0 >= 1 { progress($0) } }
        let isImageFolder = source.kind == .images && source.files.first?.path.isEmpty == false
        let record = LibraryRecord(
            id: id, title: LibraryTitle.of(url, isImageFolder: isImageFolder), kind: source.kind,
            source: SourceFile(originalPath: url.path, checksum: copy.checksum), content: copy.name,
            byteCount: copy.byteCount, importedAt: Date(), report: PreflightReport(issues: [], isComplete: false),
            processing: .waiting, attempts: 0)
        try await staging(source) { try record.write(in: folder) }
        return record
    }

    private func staging(_ source: ImportSource, _ work: @escaping @Sendable () throws -> Void) async throws(ImportError) {
        do {
            try await uncancelled(work)
        } catch let error as POSIXError where error.code == .ENOSPC || error.code == .EDQUOT {
            throw .notEnoughSpace(needed: source.byteCount + limits.freeBytes)
        } catch {
            throw .libraryNotWritable
        }
    }

    /// Does not suspend, so of two imports of one file the second finds the first.
    private func commit(_ record: LibraryRecord, from work: UUID) throws(ImportError) -> ImportOutcome {
        // A cancel that came after the last piece was copied.
        guard !Task.isCancelled, !isClosed else { throw .cancelled }
        // The same bytes under another kind are another entry: they play differently.
        let isSame = { (known: LibraryRecord) in known.source.checksum == record.source.checksum && known.kind == record.kind }
        if let known = order.first(where: { records[$0].map(isSame) == true }), let entry = entry(known) {
            LibraryLog.logger.notice("import is a duplicate of \(known.log, privacy: .public)")
            return .duplicate(entry)
        }
        do {
            try store.commit(work, as: record.id)
        } catch {
            throw .libraryNotWritable
        }
        system.step(.committed)
        keep(record)
        order.insert(record.id, at: 0)
        LibraryLog.logger.notice("entry added: \(record.id.log, privacy: .public)")
        sendChanged(record.id)
        enqueue(record.id)
        return .added(record.entry)
    }

    /// Copies run one at a time, in the order they came. Throws if the import is cancelled while it waits.
    private func waitForTurn(_ turn: UUID) async throws(ImportError) {
        guard copying != nil else {
            copying = turn
            return
        }
        let (called, call) = AsyncStream.makeStream(of: Void.self)
        line.append((turn, call))
        for await _ in called {} // ends when it is called, and when the task is cancelled
        guard copying == turn else {
            line.removeAll { $0.turn == turn }
            throw .cancelled
        }
    }

    private func endTurn() {
        guard !line.isEmpty else {
            copying = nil
            return
        }
        let next = line.removeFirst()
        copying = next.turn
        next.call.finish()
    }

    // MARK: Changing entries

    public func rename(_ id: LibraryID, to title: String) throws(LibraryError) {
        var record = try changeable(id)
        record.title = LibraryTitle.cleaned(title)
        try save(record)
        sendChanged(id)
    }

    /// Where the pages of a PDF hold the speaker notes. The safe-mode copy shows the slide half only, so the one made for
    /// the other setting is given up first, in the same write; a new one follows. Nothing happens for other kinds.
    public func setPDFNotes(_ notes: PDFNotesPlacement?, for id: LibraryID) throws(LibraryError) {
        var record = try changeable(id)
        guard record.kind == .pdf, record.pdfNotes != notes else { return }
        record.pdfNotes = notes
        record.assets = record.assets?.emptied
        // This is no request to check a file that has crashed the app twice.
        let attempts = job?.id == id ? job?.earlierAttempts ?? 0 : record.attempts
        guard isActive(id) || attempts < limits.attempts else {
            try save(record)
            sendChanged(id)
            return
        }
        record.report = PreflightReport(issues: [], isComplete: false)
        try processAgain(record)
    }

    /// Checks the file again and makes new assets. The present ones are kept until then, and also if that fails.
    public func recheck(_ id: LibraryID) throws(LibraryError) { try processAgain(changeable(id)) }

    /// The entry stays as it is, `interrupted`, until `recheck`.
    public func cancelProcessing(_ id: LibraryID) {
        guard !isClosed, isActive(id), var record = records[id] else { return }
        record.processing = .interrupted
        queued.remove(id)
        cancelJob(of: id)
        settle(record)
    }

    /// Goes on with the checks that did not end in the last run. Not done by `open`: after a crash the show comes first,
    /// and does not run into the same file at once. One that did not end twice is not among them, see `recover`.
    public func resumeUnfinished() {
        guard !isClosed else { return }
        for id in order.reversed() where records[id]?.processing == .waiting && !isActive(id) { enqueue(id) }
    }

    /// Deletes the entry and its files. The caller makes sure that no item of the show uses it.
    public func remove(_ id: LibraryID) async throws(LibraryError) {
        _ = try changeable(id)
        let evicted: UUID?
        do {
            evicted = try store.evict(id)
        } catch {
            throw .notWritable
        }
        system.step(.evicted)
        records[id] = nil
        order.removeAll { $0 == id }
        generations.withLock { $0[id] = nil }
        queued.remove(id)
        cancelJob(of: id)
        LibraryLog.logger.notice("entry removed: \(id.log, privacy: .public)")
        send(.removed(id))
        if let evicted { await finishing { $0.discard(evicted) } }
    }

    private func changeable(_ id: LibraryID) throws(LibraryError) -> LibraryRecord {
        guard !isClosed else { throw .notWritable }
        guard let record = records[id] else { throw .unknownEntry }
        return record
    }

    /// Changes nothing if it throws.
    private func save(_ record: LibraryRecord) throws(LibraryError) {
        do {
            try store.save(record)
        } catch {
            LibraryLog.logger.error("record not saved: \(record.id.log, privacy: .public)")
            throw .notWritable
        }
        keep(record)
    }

    private func keep(_ record: LibraryRecord) {
        records[record.id] = record
        generations.withLock { $0[record.id] = record.assets?.generation }
    }

    /// The end of something, which holds for this run also if it cannot be saved. The record on disk is then older, and
    /// at worst the check is repeated in the next run.
    private func settle(_ record: LibraryRecord) {
        do { try save(record) } catch { keep(record) }
        sendChanged(record.id)
    }

    // MARK: Processing

    /// Waiting for its check, or in it.
    private func isActive(_ id: LibraryID) -> Bool {
        queued.contains(id) || (job.map { $0.id == id && !$0.isCancelled } ?? false)
    }

    private func processAgain(_ record: LibraryRecord) throws(LibraryError) {
        var record = record
        record.processing = .waiting
        try save(record)
        cancelJob(of: record.id)
        sendChanged(record.id)
        enqueue(record.id)
    }

    private func enqueue(_ id: LibraryID) {
        if queued.insert(id).inserted { pending.append(id) }
        startNextJob()
    }

    private func cancelJob(of id: LibraryID) {
        guard let job, job.id == id else { return }
        self.job?.isCancelled = true
        jobTasks[job.work]?.cancel()
    }

    private func startNextJob() {
        while job == nil, !isClosed, !isPaused, let id = pending.first {
            guard queued.contains(id), var record = records[id] else {
                _ = pending.popFirst()
                continue
            }
            if pauseIfThreadsAreHeld() { return }
            _ = pending.popFirst()
            queued.remove(id)
            let new = Job(id: id, work: UUID(), earlierAttempts: record.attempts)
            record.attempts = min(record.attempts, limits.attempts) + 1
            do {
                try save(record) // before the file is opened: this is how the next run knows
            } catch {
                record.attempts = new.earlierAttempts
                finish(&record, with: Self.outcomeWithoutCheck(record.kind))
                settle(record)
                continue
            }
            job = new
            system.step(.attemptSaved)
            LibraryLog.logger.notice("check started: \(id.log, privacy: .public)")
            sendChanged(id)
            start(new, record)
        }
    }

    /// Work that was given up on still holds its thread, and may hold much memory, so no more is put at risk. That says
    /// nothing about the files in the queue: they stay `waiting`, in this run until a thread returns, else for the next.
    private func pauseIfThreadsAreHeld() -> Bool {
        isPaused = abandoned.isFull(limit: limits.abandonedThreads) { [weak self] in
            Task { [weak self] in await self?.goOn() }
        }
        if isPaused { LibraryLog.logger.error("checks paused: too many threads do not answer") }
        return isPaused
    }

    private func goOn() {
        isPaused = false
        startNextJob()
    }

    private func start(_ job: Job, _ record: LibraryRecord) {
        let throttle = Throttle(interval: limits.progressInterval)
        let processing = ProcessingJob(
            kind: record.kind,
            content: store.paths.itemFolder(record.id)
                .appendingPathComponent(record.content, isDirectory: record.kind == .images),
            work: store.stagingFolder(job.work), pdfNotes: record.pdfNotes
        ) { [weak self] progress in
            guard throttle.passes() else { return }
            Task { [weak self] in await self?.note(progress, of: job.work) }
        }
        let (store, processor) = (store, processor)
        jobTasks[job.work] = Task(priority: .utility) {
            let outcome = await Self.run(processing, of: record, in: job.work, store, processor)
            finishJob(outcome)
            // Does nothing if the folder was moved.
            await finishing { $0.discard(job.work) }
            jobTasks[job.work] = nil
        }
    }

    /// Nil if cancelled. Changes nothing but the staging folder `work`.
    private nonisolated static func run(_ processing: ProcessingJob, of record: LibraryRecord, in work: UUID,
                                        _ store: LibraryStore, _ processor: any EntryProcessing) async -> ProcessingOutcome? {
        do {
            let isPlain = try await uncancelled {
                try store.makeStagingFolder(work)
                return store.isContentPlain(record)
            }
            guard isPlain else {
                return ProcessingOutcome(report: PreflightReport(issues: [.fileDamaged], isComplete: false),
                                         slideCount: nil, safe: .none, safeSlideCount: 0, thumbnailCount: 0)
            }
        } catch {
            return outcomeWithoutCheck(record.kind)
        }
        guard !Task.isCancelled else { return nil }
        let outcome: ProcessingOutcome
        do {
            outcome = try await processor.process(processing)
        } catch {
            return nil
        }
        guard outcome.hasFolder else { return outcome }
        do {
            try await uncancelled { try store.syncStagingFolder(work) }
            return outcome
        } catch {
            return outcome.withoutFolder
        }
    }

    private func finishJob(_ outcome: ProcessingOutcome?) {
        guard let job else { return }
        self.job = nil
        defer { startNextJob() }
        guard var record = records[job.id] else { return } // removed
        record.attempts = job.earlierAttempts // it did end
        if job.isCancelled {
            // Whoever cancelled it has set the rest.
            do { try save(record) } catch { keep(record) }
        } else if let outcome {
            record.attempts = 0
            publish(outcome, of: job, record)
            let issues = outcome.report.issues.map(\.id).joined(separator: " ")
            LibraryLog.logger.notice("check ended: \(job.id.log, privacy: .public) \(issues, privacy: .public)")
        } else {
            record.processing = .interrupted
            settle(record)
        }
    }

    private func publish(_ outcome: ProcessingOutcome, of job: Job, _ record: LibraryRecord) {
        guard outcome.hasFolder, !Self.keepsAssets(of: record, after: outcome) else {
            var record = record
            finish(&record, with: outcome)
            return settle(record)
        }
        let generation = (record.assets?.generation ?? 0) + 1
        var isMoved = false
        do {
            try store.publish(job.work, for: job.id, generation: generation)
            isMoved = true
            system.step(.assetsMoved)
            var finished = record
            finish(&finished, with: outcome, generation: generation)
            try save(finished)
            sendChanged(job.id)
        } catch {
            LibraryLog.logger.error("assets not stored: \(job.id.log, privacy: .public)")
            // Nobody has seen the folder, so it can go at once. If it stays, the next generation cannot take its place:
            // it ends here again, until the library is opened anew.
            if isMoved { try? store.unpublish(job.work, for: job.id, generation: generation) }
            var record = record
            finish(&record, with: outcome.withoutFolder)
            settle(record)
        }
    }

    /// Whether the check made less than there is already. The content never changes, and `setPDFNotes` empties the assets,
    /// so those in the record are still right: a check that found no room must not take them away.
    private static func keepsAssets(of record: LibraryRecord, after outcome: ProcessingOutcome) -> Bool {
        guard let assets = record.assets else { return false }
        // Images are their own safe-mode copy, and this says that something has happened to them.
        if assets.safe == .content, outcome.report.issues.contains(.fileDamaged) { return false }
        return outcome.safe == .none && assets.safe != .none || !outcome.hasFolder && assets.thumbnailCount > 0
    }

    /// `generation` if the outcome has a new folder, which is then published.
    private func finish(_ record: inout LibraryRecord, with outcome: ProcessingOutcome, generation: Int? = nil) {
        record.report = outcome.report
        record.slideCount = outcome.slideCount ?? record.slideCount
        record.processing = .done
        if let assets = record.assets, Self.keepsAssets(of: record, after: outcome) {
            if outcome.safe == .none, assets.safe != .none {
                record.report.issues.removeAll { $0.id == PageCheck.assetsMissing.id }
                record.report.issues.append(.assetsKept)
            }
            return
        }
        record.assets = LibraryRecord.Assets(
            generation: generation ?? record.assets?.generation ?? 0, safe: outcome.safe,
            safeSlideCount: outcome.safeSlideCount, thumbnailCount: outcome.thumbnailCount)
    }

    /// When there is no room to begin: the entry can be used, with the assets it has, if any.
    private static func outcomeWithoutCheck(_ kind: ItemKind) -> ProcessingOutcome {
        // Images are their own safe-mode copy, so the text would be wrong for them.
        ProcessingOutcome(report: PreflightReport(issues: kind == .images ? [] : [PageCheck.assetsMissing],
                                                  isComplete: false),
                          slideCount: nil, safe: .none, safeSlideCount: 0, thumbnailCount: 0)
    }

    /// Calls can come late and out of order.
    private func note(_ progress: Double, of work: UUID) {
        guard let job, job.work == work, !job.isCancelled, progress > job.progress, progress <= 1 else { return }
        self.job?.progress = progress
        sendChanged(job.id)
    }

    /// Clean-up, away from the library's queue. Goes on if the task is cancelled.
    private func finishing(_ work: @escaping @Sendable (LibraryStore) -> Void) async {
        let store = store
        do { try await uncancelled { work(store) } } catch { LibraryLog.logger.error("clean-up not done") }
    }
}

/// What tests replace.
struct LibrarySystem: Sendable {
    /// Where a crash leaves the disk in a different state. Called on the library's queue.
    enum Step: Equatable, Sendable { case willCommit, committed, attemptSaved, assetsMoved, evicted }

    var copier = FileCopier.System()
    var step: @Sendable (Step) -> Void = { _ in }
}

extension ProcessingOutcome {
    /// Whether anything in the work folder is to be kept.
    fileprivate var hasFolder: Bool { safe == .folder || thumbnailCount > 0 }

    /// The same check, when what it made could not be stored.
    fileprivate var withoutFolder: Self {
        var outcome = self
        outcome.thumbnailCount = 0
        if safe == .folder {
            outcome.safe = .none
            outcome.safeSlideCount = 0
            outcome.report.issues.append(PageCheck.assetsMissing)
        }
        return outcome
    }
}

/// Lets a call through when `interval` has passed since the last one.
private final class Throttle: Sendable {
    private let interval: TimeInterval
    private let next = OSAllocatedUnfairLock(initialState: DispatchTime.now())

    init(interval: TimeInterval) { self.interval = interval }

    func passes() -> Bool {
        next.withLock {
            let now = DispatchTime.now()
            guard now >= $0 else { return false }
            $0 = now + interval
            return true
        }
    }
}

/// `runBlocking` for short work on the library's own disk that must not be left half done: a cancelled task waits too.
private func uncancelled<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
    try await Task { try await runBlocking(stall: nil) { _ in try work() } }.value
}
