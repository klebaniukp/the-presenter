import Foundation
import os

/// Why the caller went on without an answer. A cancelled caller gets `CancellationError` instead.
enum BlockingError: Error, Equatable {
    case stalled // no progress for the stall time
    case timedOut // past the deadline
}

/// The work that callers have given up on, by a stall, a missed deadline or a cancel. It cannot be stopped: it holds its
/// thread until it returns.
final class AbandonedWork: Sendable {
    static let shared = AbandonedWork()

    private struct State {
        var held = 0
        var dropped = 0
        var waiting: [@Sendable () -> Void] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let willAbandon: @Sendable () -> Void

    /// `willAbandon` is for tests: called just before something abandoned is counted.
    init(willAbandon: @escaping @Sendable () -> Void = {}) { self.willAbandon = willAbandon }

    /// How much is still held. Goes down when it returns. Work that sees its cancel is in here only until its next piece.
    var count: Int { state.withLock { $0.held } }
    /// How much has returned after its caller had gone on.
    var droppedCount: Int { state.withLock { $0.dropped } }

    /// If at least `limit` are held: true, and `call` is called once, on any thread, when the next one has returned.
    func isFull(limit: Int, whenOneReturns call: @escaping @Sendable () -> Void) -> Bool {
        state.withLock {
            guard $0.held >= limit else { return false }
            $0.waiting.append(call)
            return true
        }
    }

    fileprivate func abandon() {
        willAbandon()
        state.withLock { $0.held += 1 }
    }

    /// For work that finds its answer settled: somebody else did that, and called `abandon`.
    fileprivate func drop() {
        let calls = state.withLock { state in
            state.held -= 1
            state.dropped += 1
            defer { state.waiting = [] }
            return state.waiting
        }
        for call in calls { call() }
    }
}

/// What blocking work is given, to be asked between pieces.
struct BlockingProbe: Sendable {
    // Only `runBlocking` makes one; tests make their own, to see the calls and to cancel between two of them.
    let isSettled: @Sendable () -> Bool
    let noteProgress: @Sendable () -> Void

    /// Nobody waits for the result any more: close the files and return.
    var isCancelled: Bool { isSettled() }
    /// Tells the stall watchdog that the work is moving.
    func progressed() { noteProgress() }
}

/// Runs blocking `work` on a queue of its own, at utility priority, and resumes the caller exactly once: with the
/// result; with `CancellationError` as soon as the task is cancelled; or with `BlockingError.stalled` when
/// `progressed()` was not called for `stall` seconds. In the last two cases the work may still be running: it sees
/// `isCancelled`, and what it returns is dropped. A queue per call, so that a hung one holds up no other.
func runBlocking<Value: Sendable>(
    stall: TimeInterval?, abandoned: AbandonedWork = .shared,
    _ work: @escaping @Sendable (BlockingProbe) throws -> Value
) async throws -> Value {
    let answer = Answer<Value>()
    let progress = OSAllocatedUnfairLock(initialState: DispatchTime.now())
    let probe = BlockingProbe(isSettled: { answer.isSettled },
                              noteProgress: { progress.withLock { $0 = .now() } })
    return try await withTaskCancellationHandler {
        if let stall { watch(answer, progress: progress, stall: stall, abandoned: abandoned) }
        DispatchQueue(label: "app.presenter.library.blocking", qos: .utility).async {
            guard !answer.isSettled else { return abandoned.drop() } // given up on before it began
            if !answer.settle(Result { try work(probe) }) { abandoned.drop() }
        }
        return try await answer.value()
    } onCancel: {
        _ = answer.settle(.failure(CancellationError()), ifWon: abandoned.abandon)
    }
}

/// Waits for `work` at most `seconds`. After that, or when the task is cancelled, the caller goes on, `work` is
/// cancelled and its late answer is dropped. Not a task group: that would wait for a child that hangs.
func withDeadline<Value: Sendable>(
    seconds: TimeInterval, abandoned: AbandonedWork = .shared,
    _ work: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    try Task.checkCancellation()
    let answer = Answer<Value>()
    let task = Task {
        do {
            let value = try await work()
            if !answer.settle(.success(value)) { abandoned.drop() }
        } catch {
            if !answer.settle(.failure(error)) { abandoned.drop() }
        }
    }
    watchdogQueue.asyncAfter(deadline: .now() + seconds) {
        guard answer.settle(.failure(BlockingError.timedOut), ifWon: abandoned.abandon) else { return }
        task.cancel()
        LibraryLog.logger.error("call abandoned: no answer within \(seconds) s")
    }
    return try await withTaskCancellationHandler {
        try await answer.value()
    } onCancel: {
        _ = answer.settle(.failure(CancellationError()), ifWon: abandoned.abandon)
        task.cancel()
    }
}

private let watchdogQueue = DispatchQueue(label: "app.presenter.library.watchdog", qos: .utility)

/// Looks again when the stall time since the last progress is up, until the answer is there.
private func watch<Value: Sendable>(_ answer: Answer<Value>, progress: OSAllocatedUnfairLock<DispatchTime>,
                                    stall: TimeInterval, abandoned: AbandonedWork) {
    watchdogQueue.asyncAfter(deadline: progress.withLock { $0 } + stall) {
        guard !answer.isSettled else { return }
        if progress.withLock({ $0 }) + stall > .now() {
            watch(answer, progress: progress, stall: stall, abandoned: abandoned)
        } else if answer.settle(.failure(BlockingError.stalled), ifWon: abandoned.abandon) {
            LibraryLog.logger.error("work abandoned: no progress for \(stall) s")
        }
    }
}

/// One answer for one waiter. The first to settle it wins, before or after the waiter has arrived.
private final class Answer<Value: Sendable>: Sendable {
    private enum State {
        case open
        case waiting(CheckedContinuation<Value, any Error>)
        case early(Result<Value, any Error>) // settled, the waiter not there yet
        case delivered
    }

    private let state = OSAllocatedUnfairLock(initialState: State.open)

    var isSettled: Bool {
        state.withLock {
            switch $0 {
            case .open, .waiting: false
            case .early, .delivered: true
            }
        }
    }

    /// False if it was settled already; `result` is then dropped. `ifWon` is called before anyone can see the answer, so
    /// what it counts is there when the waiter goes on. It must not ask this answer anything.
    func settle(_ result: Result<Value, any Error>, ifWon: @Sendable () -> Void = {}) -> Bool {
        let (won, waiter) = state.withLock { state -> (Bool, CheckedContinuation<Value, any Error>?) in
            switch state {
            case .open:
                ifWon()
                state = .early(result)
                return (true, nil)
            case .waiting(let waiter):
                ifWon()
                state = .delivered
                return (true, waiter)
            case .early, .delivered:
                return (false, nil)
            }
        }
        waiter?.resume(with: result)
        return won
    }

    /// Call once.
    func value() async throws -> Value {
        try await withCheckedThrowingContinuation { waiter in
            let early = state.withLock { state -> Result<Value, any Error>? in
                if case .early(let result) = state {
                    state = .delivered
                    return result
                }
                state = .waiting(waiter)
                return nil
            }
            if let early { waiter.resume(with: early) }
        }
    }
}
