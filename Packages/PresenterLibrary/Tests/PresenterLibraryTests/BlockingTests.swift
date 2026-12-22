import Foundation
import os
import Testing
@testable import PresenterLibrary

private struct WorkFailed: Error {}

/// Holds blocking work until the test lets it go; a minute at most, so that a failing test ends.
private final class Hold: Sendable {
    private let entered = OSAllocatedUnfairLock(initialState: false)
    private let gate = DispatchSemaphore(value: 0)

    var isEntered: Bool { entered.withLock { $0 } }

    func wait() {
        entered.withLock { $0 = true }
        _ = gate.wait(timeout: .now() + 60)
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
    let end = ContinuousClock.now + .seconds(60) // only a hang takes that long
    while !condition() {
        try #require(ContinuousClock.now < end, "condition not met in 60 s", sourceLocation: sourceLocation)
        try await Task.sleep(for: .milliseconds(5))
    }
}

/// For tests that give up on work that has begun. On a loaded Mac the time can be up before that, and then the work never
/// begins: `body` answers false, and is called again with more time.
private func withEnoughTime(_ body: (TimeInterval) async throws -> Bool) async rethrows {
    for seconds in [0.2, 2, 20] where try await body(seconds) { return }
    Issue.record("the work never began in time")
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
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(abandoned.count == 1) // the work still has its thread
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
    try await withEnoughTime { stall in
        let abandoned = AbandonedWork()
        let hold = Hold()
        let sawCancel = OSAllocatedUnfairLock(initialState: false)
        await #expect(throws: BlockingError.stalled) {
            try await runBlocking(stall: stall, abandoned: abandoned) { probe -> Int in
                hold.wait()
                sawCancel.withLock { $0 = probe.isCancelled }
                return 1
            }
        }
        guard hold.isEntered else { return false }
        #expect(abandoned.count == 1)
        #expect(abandoned.droppedCount == 0) // the work is still held
        hold.release()
        try await waitUntil { abandoned.droppedCount == 1 }
        #expect(sawCancel.withLock { $0 })
        #expect(abandoned.count == 0) // its thread is free again
        return true
    }
}

/// The library reads the count as soon as it goes on, to see whether it may start more work. The hook holds the count
/// back until the caller has read it; if the caller has to wait for the count, as it should, the hook gives up.
@Test func whatIsAbandonedIsCountedBeforeTheCallerGoesOn() async throws {
    for isDeadline in [false, true] {
        await withEnoughTime { seconds in
            let hasRead = DispatchSemaphore(value: 0)
            let abandoned = AbandonedWork(willAbandon: { _ = hasRead.wait(timeout: .now() + 0.15) })
            let hold = Hold()
            await #expect(throws: isDeadline ? BlockingError.timedOut : .stalled) {
                if isDeadline {
                    try await withDeadline(seconds: seconds, abandoned: abandoned) { await hold.waitIgnoringCancellation() }
                } else {
                    try await runBlocking(stall: seconds, abandoned: abandoned) { _ in hold.wait() }
                }
            }
            let count = abandoned.count
            hasRead.signal()
            hold.release()
            guard hold.isEntered else { return false }
            #expect(count == 1, "deadline: \(isDeadline)")
            return true
        }
    }
}

/// The other order: the work returns at the very moment it is given up on. The hook lets it go, and gives it time to be
/// counted as returned, before it is counted as held.
@Test func whatReturnsWhileItIsGivenUpOnIsCountedAsHeldFirst() async throws {
    enum End: CaseIterable { case stall, deadline, cancel }
    for end in End.allCases {
        let hold = Hold()
        let early = OSAllocatedUnfairLock<(work: AbandonedWork?, returned: Int?)>(initialState: (nil, nil))
        let abandoned = AbandonedWork(willAbandon: {
            hold.release()
            Thread.sleep(forTimeInterval: 0.1)
            early.withLock { $0.returned = $0.work?.droppedCount }
        })
        early.withLock { $0.work = abandoned }
        let task = Task {
            switch end {
            case .stall: try await runBlocking(stall: 0.05, abandoned: abandoned) { _ in hold.wait() }
            case .deadline: try await withDeadline(seconds: 0.05, abandoned: abandoned) { await hold.waitIgnoringCancellation() }
            case .cancel: try await runBlocking(stall: nil, abandoned: abandoned) { _ in hold.wait() }
            }
        }
        if end == .cancel {
            try await waitUntil { hold.isEntered }
            task.cancel()
        }
        await #expect(throws: (any Error).self, "\(end)") { try await task.value }
        #expect(early.withLock { $0.returned } == 0, "\(end)")
        try await waitUntil { abandoned.droppedCount == 1 }
        #expect(abandoned.count == 0, "\(end)")
        early.withLock { $0.work = nil }
    }
}

@Test func theCountComesBackToZeroWhateverEndsFirst() async throws {
    let abandoned = AbandonedWork()
    let isBelowZero = OSAllocatedUnfairLock(initialState: false)
    await withTaskGroup(of: Void.self) { group in
        for number in 0..<300 {
            group.addTask {
                let pause = Double(number % 7) / 1_000 // some return before the stall time, some after it
                let work = Task {
                    if number.isMultiple(of: 2) {
                        try await runBlocking(stall: 0.003, abandoned: abandoned) { _ in Thread.sleep(forTimeInterval: pause) }
                    } else {
                        try await withDeadline(seconds: 0.003, abandoned: abandoned) {
                            try await runBlocking(stall: nil, abandoned: abandoned) { _ in Thread.sleep(forTimeInterval: pause) }
                        }
                    }
                }
                if number.isMultiple(of: 5) { work.cancel() }
                _ = await work.result
                if abandoned.count < 0 { isBelowZero.withLock { $0 = true } }
            }
        }
    }
    try await waitUntil { abandoned.count == 0 }
    #expect(!isBelowZero.withLock { $0 })
    #expect(abandoned.droppedCount > 0)
}

/// As when a video is opened: the deadline is around several steps, and the step that hangs sees only a cancel. It ends
/// for its caller at once, but not for its thread.
@Test func aThreadInsideWorkPastItsDeadlineIsStillHeld() async throws {
    try await withEnoughTime { seconds in
        let abandoned = AbandonedWork()
        let hold = Hold()
        await #expect(throws: BlockingError.timedOut) {
            try await withDeadline(seconds: seconds, abandoned: abandoned) {
                try await runBlocking(stall: nil, abandoned: abandoned) { _ in hold.wait() }
            }
        }
        guard hold.isEntered else { return false }
        try await waitUntil { abandoned.droppedCount == 1 } // the outer work has returned
        #expect(abandoned.count == 1)
        hold.release()
        try await waitUntil { abandoned.count == 0 }
        return true
    }
}

@Test func aFullCountCallsOnceWhenOneReturns() async throws {
    let abandoned = AbandonedWork()
    let calls = OSAllocatedUnfairLock(initialState: 0)
    let call: @Sendable () -> Void = { calls.withLock { $0 += 1 } }
    #expect(!abandoned.isFull(limit: 1, whenOneReturns: call))
    let holds = [Hold(), Hold()]
    for hold in holds {
        let task = Task { try await runBlocking(stall: nil, abandoned: abandoned) { _ in hold.wait() } }
        try await waitUntil { hold.isEntered }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
    #expect(!abandoned.isFull(limit: 3, whenOneReturns: call))
    #expect(abandoned.isFull(limit: 2, whenOneReturns: call))
    #expect(calls.withLock { $0 } == 0)
    for hold in holds { hold.release() }
    try await waitUntil { abandoned.droppedCount == 2 && calls.withLock { $0 } > 0 }
    #expect(calls.withLock { $0 } == 1)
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
