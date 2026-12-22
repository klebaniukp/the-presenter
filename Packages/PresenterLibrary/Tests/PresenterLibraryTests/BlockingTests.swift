import Foundation
import os
import Testing
@testable import PresenterLibrary

private struct WorkFailed: Error {}

/// Holds blocking work until the test lets it go; 5 s at most, so that a failing test ends.
private final class Hold: Sendable {
    private let entered = OSAllocatedUnfairLock(initialState: false)
    private let gate = DispatchSemaphore(value: 0)

    var isEntered: Bool { entered.withLock { $0 } }

    func wait() {
        entered.withLock { $0 = true }
        _ = gate.wait(timeout: .now() + 5)
    }

    /// The same for async work that does not answer to cancellation.
    func waitIgnoringCancellation() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                self.wait()
                continuation.resume()
            }
        }
    }

    func release() { gate.signal() }
}

private func waitUntil(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let end = ContinuousClock.now + .seconds(5)
    while !condition() {
        try #require(ContinuousClock.now < end, "condition not met in 5 s", sourceLocation: sourceLocation)
        try await Task.sleep(for: .milliseconds(5))
    }
}

@Test func runBlockingGivesTheResultOrTheError() async throws {
    let abandoned = AbandonedWork()
    let value = try await runBlocking(stall: 30, abandoned: abandoned) { probe in probe.isCancelled ? 0 : 7 }
    #expect(value == 7)
    await #expect(throws: WorkFailed.self) {
        try await runBlocking(stall: nil, abandoned: abandoned) { _ -> Int in throw WorkFailed() }
    }
    #expect(abandoned.count == 0)
    #expect(abandoned.droppedCount == 0)
}

@Test func runBlockingResumesOnCancelAndDropsTheLateResult() async throws {
    let abandoned = AbandonedWork()
    let hold = Hold()
    let sawCancel = OSAllocatedUnfairLock(initialState: false)
    let task = Task {
        try await runBlocking(stall: nil, abandoned: abandoned) { probe -> Int in
            hold.wait()
            sawCancel.withLock { $0 = probe.isCancelled }
            return 1
        }
    }
    try await waitUntil { hold.isEntered }
    task.cancel()
    // The work is still held here.
    await #expect(throws: CancellationError.self) { try await task.value }
    hold.release()
    try await waitUntil { abandoned.droppedCount == 1 }
    #expect(sawCancel.withLock { $0 })
    #expect(abandoned.count == 0)
}

@Test func runBlockingDoesNotStartWorkOfACancelledTask() async throws {
    let started = OSAllocatedUnfairLock(initialState: false)
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await runBlocking(stall: 30, abandoned: AbandonedWork()) { _ in started.withLock { $0 = true } }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    // A later call gets its turn after the first one's block would have run.
    try await runBlocking(stall: nil) { _ in }
    #expect(!started.withLock { $0 })
}

@Test func runBlockingGivesUpOnStalledWork() async throws {
    let abandoned = AbandonedWork()
    let hold = Hold()
    let sawCancel = OSAllocatedUnfairLock(initialState: false)
    await #expect(throws: BlockingError.stalled) {
        try await runBlocking(stall: 0.3, abandoned: abandoned) { probe -> Int in
            hold.wait()
            sawCancel.withLock { $0 = probe.isCancelled }
            return 1
        }
    }
    #expect(abandoned.count == 1)
    #expect(abandoned.droppedCount == 0) // the work is still held
    hold.release()
    try await waitUntil { abandoned.droppedCount == 1 }
    #expect(sawCancel.withLock { $0 })
    #expect(abandoned.count == 1)
}

/// The library reads the count as soon as it goes on, to see whether it may start more work. The hook holds the count
/// back until the caller has read it; if the caller has to wait for the count, as it should, the hook gives up.
@Test func whatIsAbandonedIsCountedBeforeTheCallerGoesOn() async throws {
    for isDeadline in [false, true] {
        let hasRead = DispatchSemaphore(value: 0)
        let abandoned = AbandonedWork(willAbandon: { _ = hasRead.wait(timeout: .now() + 0.15) })
        let hold = Hold()
        await #expect(throws: isDeadline ? BlockingError.timedOut : .stalled) {
            if isDeadline {
                try await withDeadline(seconds: 0.01, abandoned: abandoned) { await hold.waitIgnoringCancellation() }
            } else {
                try await runBlocking(stall: 0.01, abandoned: abandoned) { _ in hold.wait() }
            }
        }
        #expect(abandoned.count == 1, "deadline: \(isDeadline)")
        hasRead.signal()
        hold.release()
    }
}

@Test func progressKeepsTheStallWatchdogAway() async throws {
    let abandoned = AbandonedWork()
    // The stall time is far above one piece, and above the wait for the work's queue on a loaded machine.
    let pieces = try await runBlocking(stall: 5, abandoned: abandoned) { probe in
        var pieces = 0
        for _ in 0..<12 where !probe.isCancelled {
            Thread.sleep(forTimeInterval: 0.5) // a slow piece: 6 s in all, longer than the stall time
            probe.progressed()
            pieces += 1
        }
        return pieces
    }
    #expect(pieces == 12)
    #expect(abandoned.count == 0)
}

/// A continuation resumed twice traps, so this fails loudly if the two ever both get through.
@Test func cancelRacingWithTheEndResumesOnce() async throws {
    for _ in 0..<500 {
        let task = Task { try await runBlocking(stall: 30, abandoned: AbandonedWork()) { _ in 1 } }
        task.cancel()
        switch await task.result {
        case .success(let value): #expect(value == 1)
        case .failure(let error): #expect(error is CancellationError)
        }
    }
}

@Test func withDeadlineGivesTheResultOrTheError() async throws {
    let abandoned = AbandonedWork()
    #expect(try await withDeadline(seconds: 30, abandoned: abandoned) { 7 } == 7)
    await #expect(throws: WorkFailed.self) {
        try await withDeadline(seconds: 30, abandoned: abandoned) { () -> Int in throw WorkFailed() }
    }
    #expect(abandoned.count == 0)
    #expect(abandoned.droppedCount == 0)
}

@Test func withDeadlineReturnsAlthoughTheWorkNeverDoes() async throws {
    let abandoned = AbandonedWork()
    let hold = Hold()
    let sawCancel = OSAllocatedUnfairLock(initialState: false)
    await #expect(throws: BlockingError.timedOut) {
        try await withDeadline(seconds: 0.2, abandoned: abandoned) { () -> Int in
            await hold.waitIgnoringCancellation()
            // The caller may go on, and let this go on, a moment before the cancel arrives.
            try? await waitUntil { Task.isCancelled }
            sawCancel.withLock { $0 = Task.isCancelled }
            return 1
        }
    }
    #expect(abandoned.count == 1)
    hold.release()
    try await waitUntil { abandoned.droppedCount == 1 }
    #expect(sawCancel.withLock { $0 })
}

@Test func withDeadlineEndsWhenTheCallerIsCancelled() async throws {
    let abandoned = AbandonedWork()
    let hold = Hold()
    let task = Task {
        try await withDeadline(seconds: 30, abandoned: abandoned) { () -> Int in
            await hold.waitIgnoringCancellation()
            return 1
        }
    }
    try await waitUntil { hold.isEntered }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    hold.release()
    try await waitUntil { abandoned.droppedCount == 1 }
    #expect(abandoned.count == 0)
}
