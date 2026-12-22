import Foundation
import os
import PresenterCore
import Testing
@testable import PresenterLibrary

/// A temporary folder with a stick, a library, and things outside the library that must survive everything.
final class LibraryPlace: Sendable {
    let folder: URL
    let abandoned = AbandonedWork()
    let fake = FakeProcessing()
    private let crashes = OSAllocatedUnfairLock(initialState: 0)

    var stick: URL { folder.appendingPathComponent("stick", isDirectory: true) }
    var root: URL { folder.appendingPathComponent("library", isDirectory: true) }
    var paths: LibraryPaths { LibraryPaths(root: root) }
    /// Looks like an entry of a library, so that whoever follows a link to it finds what it expects.
    var outside: URL { folder.appendingPathComponent("outside", isDirectory: true) }

    /// Runs `body` with a new place, checks that nothing outside the library was touched, and removes the place.
    static func with(_ body: (LibraryPlace) async throws -> Void) async throws {
        let place = try LibraryPlace()
        defer {
            place.giveBackPermissions()
            try? FileManager.default.removeItem(at: place.folder)
        }
        let before = try contents(of: place.outside)
        try #require(before.count >= 6)
        try await body(place)
        #expect(try contents(of: place.outside) == before, "something outside the library was changed")
    }

    private init() throws {
        folder = try temporaryFolder()
        try FileManager.default.createDirectory(at: stick, withIntermediateDirectories: true)
        try writeEntry(record(processing: .waiting, attempts: 1), in: outside)
        for path in ["sentinel.txt", "assets-9/safe/0001.jpg", "item.json.\(UUID().uuidString)"] {
            let file = outside.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("keep \(path)".utf8).write(to: file)
        }
    }

    /// A test may have taken them away, and then the folders could not be removed.
    private func giveBackPermissions() {
        for path in (try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? [] {
            let file = folder.appendingPathComponent(path).path
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: file, isDirectory: &isFolder), isFolder.boolValue { lchmod(file, 0o700) }
        }
    }

    func open(root: URL? = nil, limits: LibraryLimits = LibraryLimits(), copier: FileCopier.System = .init(),
              processor: (any EntryProcessing)? = nil,
              step: @escaping @Sendable (LibrarySystem.Step) -> Void = { _ in }) async throws(LibraryError) -> Library {
        var system = LibrarySystem(copier: copier, step: step)
        system.copier.freeSpace = { _ in .max }
        return try await Library.open(root: root ?? self.root, limits: limits, processor: processor ?? fake,
                                      abandoned: abandoned, system: system)
    }

    @discardableResult
    func file(_ name: String, _ text: String = "content") throws -> URL {
        let url = stick.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// The disk as a crash at this moment would leave it.
    func crashCopy() -> URL {
        let number = crashes.withLock { $0 += 1; return $0 }
        let copy = folder.appendingPathComponent("crash-\(number)", isDirectory: true)
        do { try FileManager.default.copyItem(at: root, to: copy) } catch { Issue.record("no crash copy: \(error)") }
        return copy
    }

    /// An entry made by hand, as a run that has ended would leave it.
    func writeEntry(_ record: LibraryRecord, in itemFolder: URL? = nil) throws {
        let folder = itemFolder ?? paths.itemFolder(record.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("content".utf8).write(to: folder.appendingPathComponent(record.content))
        if record.hasAssetFolder, let generation = record.assets?.generation { try writeAssets(generation, in: folder) }
        try record.write(in: folder)
    }

    func writeAssets(_ generation: Int, in itemFolder: URL) throws {
        for name in [LibraryPaths.safeName, LibraryPaths.thumbnailsName] {
            let made = itemFolder.appendingPathComponent("assets-\(generation)/\(name)")
            try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
            try Data("picture".utf8).write(to: made.appendingPathComponent("0001.jpg"))
        }
    }

    func staged(in root: URL? = nil) throws -> [String] { try names(LibraryPaths(root: root ?? self.root).stagingFolder) }
    func items(in root: URL? = nil) throws -> [String] { try names(LibraryPaths(root: root ?? self.root).itemsFolder) }
    func names(_ folder: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }
    func onDisk(_ id: LibraryID, in root: URL? = nil) throws -> LibraryRecord {
        let folder = LibraryPaths(root: root ?? self.root).itemFolder(id)
        return try LibraryRecord.decode(Data(contentsOf: folder.appendingPathComponent(LibraryPaths.recordName)))
    }
}

/// A record of a file kind, named as the library names it.
func record(id: LibraryID = fixtureID, processing: LibraryRecord.Processing, attempts: Int = 0,
            generation: Int? = nil, checksum: String = "sha256:abc", at seconds: Double = 0) -> LibraryRecord {
    LibraryRecord(
        id: id, title: "Talk", kind: .pdf, source: SourceFile(originalPath: "/Volumes/STICK/Talk.pdf", checksum: checksum),
        content: LibraryPaths.deckName(id, fileExtension: "pdf"), byteCount: 7,
        importedAt: Date(timeIntervalSinceReferenceDate: seconds), pdfNotes: nil, slideCount: nil,
        assets: generation.map { .init(generation: $0, safe: .folder, safeSlideCount: 1, thumbnailCount: 1) },
        report: PreflightReport(issues: [], isComplete: processing == .done), processing: processing, attempts: attempts)
}

/// Every path under `folder`, with the bytes of the files; nil for a folder.
func contents(of folder: URL) throws -> [String: Data?] {
    var found: [String: Data?] = [:]
    for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
        found.updateValue(FileManager.default.contents(atPath: folder.appendingPathComponent(path).path), forKey: path)
    }
    return found
}

extension FileCopier.System {
    /// With a call after each step of a copy.
    static func stepping(_ step: @escaping @Sendable (FileCopier.Step) -> Void) -> Self {
        var system = Self()
        system.step = step
        return system
    }
}

/// Stands in for the checks. Makes one page and one thumbnail unless told otherwise.
final class FakeProcessing: EntryProcessing {
    /// Any error counts as cancelled. Not `throws(CancellationError)`: storing that needs macOS 15.
    typealias Body = @Sendable (ProcessingJob) async throws -> ProcessingOutcome

    private let state = OSAllocatedUnfairLock<(body: Body?, jobs: [ProcessingJob])>(initialState: (nil, []))

    var jobs: [ProcessingJob] { state.withLock { $0.jobs } }
    func set(_ body: Body?) { state.withLock { $0.body = body } }

    func process(_ job: ProcessingJob) async throws(CancellationError) -> ProcessingOutcome {
        let body = state.withLock { state in
            state.jobs.append(job)
            return state.body
        }
        guard let body else { return Self.pictures(job) }
        do { return try await body(job) } catch { throw CancellationError() }
    }

    static func pictures(_ job: ProcessingJob) -> ProcessingOutcome {
        for name in [LibraryPaths.safeName, LibraryPaths.thumbnailsName] {
            let folder = job.work.appendingPathComponent(name)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                try Data("notes: \(job.pdfNotes?.rawValue ?? "none")".utf8).write(to: folder.appendingPathComponent("0001.jpg"))
            } catch { Issue.record("fake assets not written: \(error)") }
        }
        return ProcessingOutcome(report: PreflightReport(issues: [], isComplete: true), slideCount: 1, safe: .folder,
                                 safeSlideCount: 1, thumbnailCount: 1)
    }
}

/// Holds a check until the test lets it go; 5 s at most.
final class AsyncGate: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (entered: 0, isOpen: false))

    var entered: Int { state.withLock { $0.entered } }
    func open() { state.withLock { $0.isOpen = true } }
    func waitUntilEntered(_ count: Int = 1) async throws { try await eventually { entered >= count } }

    /// Throws as soon as the task is cancelled.
    func wait() async throws(CancellationError) {
        await pass { Task.isCancelled }
        if Task.isCancelled { throw CancellationError() }
    }

    func waitIgnoringCancellation() async { await pass { false } }

    private func pass(_ isOver: () -> Bool) async {
        state.withLock { $0.entered += 1 }
        let end = ContinuousClock.now + .seconds(5)
        while !state.withLock({ $0.isOpen }), !isOver(), ContinuousClock.now < end {
            // Not `Task.sleep` alone: that returns at once in a cancelled task.
            await withCheckedContinuation { next in
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.002) { next.resume() }
            }
        }
    }
}

/// Everything one subscriber gets.
final class ChangeLog: Sendable {
    private let seen = OSAllocatedUnfairLock(initialState: (changes: [LibraryChange](), hasEnded: false))

    var changes: [LibraryChange] { seen.withLock { $0.changes } }
    var hasEnded: Bool { seen.withLock { $0.hasEnded } }
    var entries: [LibraryEntry] {
        changes.compactMap { if case .changed(let entry) = $0 { entry } else { nil } }
    }

    static func of(_ library: Library) async -> ChangeLog {
        let log = ChangeLog()
        let changes = await library.changes()
        Task {
            for await change in changes { log.seen.withLock { $0.changes.append(change) } }
            log.seen.withLock { $0.hasEnded = true }
        }
        return log
    }
}

extension Library {
    func importFile(at url: URL) async throws(ImportError) -> ImportOutcome { try await importFile(at: url, progress: { _ in }) }

    /// The new entry, as it was committed.
    func added(_ url: URL, sourceLocation: SourceLocation = #_sourceLocation) async throws -> LibraryEntry {
        guard case .added(let entry) = try await importFile(at: url) else {
            throw TestFailure("a duplicate", sourceLocation)
        }
        return entry
    }

    func entry(id: LibraryID) -> LibraryEntry? { entries.first { $0.id == id } }

    /// Waits until the entry is in this state.
    @discardableResult
    func reaches(_ processing: LibraryEntry.Processing, _ id: LibraryID, within seconds: Int = 5,
                 sourceLocation: SourceLocation = #_sourceLocation) async throws -> LibraryEntry {
        let end = ContinuousClock.now + .seconds(seconds)
        while true {
            if let entry = entry(id: id), entry.processing == processing { return entry }
            guard ContinuousClock.now < end else { throw TestFailure("not \(processing) in \(seconds) s", sourceLocation) }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}

struct TestFailure: Error {
    init(_ text: Comment, _ sourceLocation: SourceLocation) { Issue.record(text, sourceLocation: sourceLocation) }
}
