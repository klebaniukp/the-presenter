import Darwin
import Foundation
import os
import Testing
@testable import PresenterLibrary

/// A temporary folder with a stick, a library and a work folder in it.
struct ImportPlace {
    let folder: URL
    var stick: URL { folder.appendingPathComponent("stick", isDirectory: true) }
    var library: URL { folder.appendingPathComponent("library", isDirectory: true) }
    var work: URL { library.appendingPathComponent("staging/work", isDirectory: true) }

    /// Room for everything, whatever the disk of the test machine has.
    var limits = LibraryLimits()
    var system = FileCopier.System()
    let abandoned = AbandonedWork()

    /// Runs `body` with a new place and removes it afterwards.
    static func with(_ body: (inout ImportPlace) async throws -> Void) async throws {
        var place = ImportPlace(folder: try temporaryFolder())
        defer { try? FileManager.default.removeItem(at: place.folder) }
        place.system.freeSpace = { _ in .max }
        for folder in [place.stick, place.work] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try await body(&place)
    }

    private init(folder: URL) { self.folder = folder }

    /// A file on the stick, with the folders on the way to it.
    @discardableResult
    func file(_ path: String, _ data: Data = Data("content".utf8)) throws -> URL {
        let url = stick.appendingPathComponent(path, isDirectory: false)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    func inspect(_ url: URL) async throws(ImportError) -> ImportSource {
        try await SourceInspector(libraryRoot: library, limits: limits, abandoned: abandoned).inspect(url)
    }

    func copy(_ source: ImportSource, progress: @escaping @Sendable (Double) -> Void = { _ in })
        async throws(ImportError) -> CopiedContent {
        try await FileCopier(limits: limits, abandoned: abandoned, system: system)
            .copy(source, id: fixtureID, into: work, progress: progress)
    }

    func leftovers() throws -> [String] { try FileManager.default.subpathsOfDirectory(atPath: work.path).sorted() }
}

/// Different bytes in every piece.
func bytes(_ count: Int, seed: Int = 0) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: ($0 + seed) &* 31 >> 3) }) }

func append(_ data: Data, to url: URL) throws {
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: data)
}

/// Holds a thread until the test lets it go; 5 s at most, so that a failing test ends.
final class Gate: Sendable {
    private let entered = OSAllocatedUnfairLock(initialState: false)
    private let semaphore = DispatchSemaphore(value: 0)

    func wait() {
        entered.withLock { $0 = true }
        _ = semaphore.wait(timeout: .now() + 5)
    }

    func open() { semaphore.signal() }
    func waitUntilEntered() async throws { try await eventually { entered.withLock { $0 } } }
}

func eventually(within seconds: Int = 5, _ condition: () -> Bool,
                sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let end = ContinuousClock.now + .seconds(seconds)
    while !condition() {
        try #require(ContinuousClock.now < end, "condition not met in \(seconds) s", sourceLocation: sourceLocation)
        try await Task.sleep(for: .milliseconds(5))
    }
}
