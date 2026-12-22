import Foundation
import os
import PresenterCore
@testable import PresenterSession

/// A folder of this test's own, removed with it.
final class TemporaryFolder: Sendable {
    let url = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
        .appendingPathComponent("PresenterSessionTests-\(UUID().uuidString)", isDirectory: true)

    init() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        CleanUp.current?.add(self)
    }

    deinit { remove() }

    func remove() {
        let files = FileManager.default
        for folder in [url, url.appendingPathComponent("Library", isDirectory: true)] { // a test may have closed them
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path(percentEncoded: false))
        }
        try? files.removeItem(at: url)
    }

    var showFile: URL { url.appendingPathComponent("show.json", isDirectory: false) }

    func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false)).sorted()
    }
}

/// A state that can be told from another by its number.
func numbered(_ number: Int) -> ShowState {
    let item = Item(title: "\(number)", kind: .pdf, source: SourceFile(originalPath: "/decks/a.pdf"),
                    libraryPath: "items/a")
    return ShowState(show: Show(loop: item))
}

func number(of state: ShowState) -> Int { state.show.loop.flatMap { Int($0.title) } ?? -1 }

/// Values collected from any thread.
final class Record<Value: Sendable>: Sendable {
    private let held = OSAllocatedUnfairLock<[Value]>(initialState: [])
    var values: [Value] { held.withLock { $0 } }
    func add(_ value: Value) { held.withLock { $0.append(value) } }
}

/// The writer a test drives: it says when a write starts, can hold it, and can fail it.
final class Writer: Sendable {
    struct Refused: Error {}

    let written = Record<Int>() // the states that reached the disk
    let started: AsyncStream<Int>
    private let announce: AsyncStream<Int>.Continuation
    private let gate = DispatchSemaphore(value: 0)
    private let settings = OSAllocatedUnfairLock(initialState: (holds: 0, fails: false))

    init() { (started, announce) = AsyncStream.makeStream(of: Int.self) }

    var fails: Bool {
        get { settings.withLock { $0.fails } }
        set { settings.withLock { $0.fails = newValue } }
    }

    /// The next write does not end before `release`.
    func holdNext() { settings.withLock { $0.holds += 1 } }
    func release() { gate.signal() }

    func write(_ state: ShowState) throws {
        let isHeld = settings.withLock {
            guard $0.holds > 0 else { return false }
            $0.holds -= 1
            return true
        }
        announce.yield(number(of: state))
        // The limit is only there so that a broken saver fails a test instead of hanging it.
        if isHeld { _ = gate.wait(timeout: .now() + 10) }
        if fails { throw Refused() }
        written.add(number(of: state))
    }
}

/// The saver's timer: says what it was asked for and waits until the test wakes it.
final class Sleeper: Sendable {
    let asked: AsyncStream<Double>
    let requests = Record<Double>()
    private let announce: AsyncStream<Double>.Continuation
    private let waiting = OSAllocatedUnfairLock<[CheckedContinuation<Void, Never>]>(initialState: [])

    init() { (asked, announce) = AsyncStream.makeStream(of: Double.self) }

    func sleep(_ seconds: Double) async {
        await withCheckedContinuation { sleeper in
            waiting.withLock { $0.append(sleeper) }
            requests.add(seconds)
            announce.yield(seconds)
        }
    }

    func wake() {
        let sleepers = waiting.withLock { waiting in
            defer { waiting = [] }
            return waiting
        }
        for sleeper in sleepers { sleeper.resume() }
    }
}
