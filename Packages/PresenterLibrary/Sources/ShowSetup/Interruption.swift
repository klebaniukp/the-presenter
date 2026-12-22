import Foundation
import os

/// Lets an interruption and the writing of one file exclude each other, and removes the temporary folders when it
/// comes: whatever is done inside `holding` is finished before the program ends, and nothing starts after.
final class Interruption: Sendable {
    private struct State {
        var isInterrupted = false
        var folders: [URL] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var isInterrupted: Bool { state.withLock { $0.isInterrupted } }

    /// Nil, without doing `work`, after an interruption. `work` must not call this object.
    func holding<Value>(_ work: () -> Value) -> Value? {
        state.withLockUnchecked { $0.isInterrupted ? nil : work() }
    }

    /// Makes `folder`, for its owner alone, to be removed at the end or at an interruption.
    func makeFolder(_ folder: URL) -> Bool {
        state.withLock { state in
            guard !state.isInterrupted, mkdir(folder.path, 0o700) == 0 else { return false }
            state.folders.append(folder)
            return true
        }
    }

    func removeFolder(_ folder: URL) {
        state.withLock { state in
            Self.remove(folder)
            state.folders.removeAll { $0 == folder }
        }
    }

    func interrupt() {
        state.withLock { state in
            state.isInterrupted = true
            state.folders.forEach(Self.remove)
            state.folders = []
        }
    }

    /// On one of `signals`, interrupts and then calls `then`. The result has to be kept as long as that is wanted.
    func trap(_ signals: [Int32], then: @escaping @Sendable () -> Void) -> [any DispatchSourceSignal] {
        signals.map { number in
            signal(number, SIG_IGN) // the source sees it all the same
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global(qos: .userInitiated))
            source.setEventHandler { [self] in
                interrupt()
                then()
            }
            source.resume()
            return source
        }
    }

    private static func remove(_ folder: URL) {
        // A download may make its file while the folder is emptied: then once more.
        for _ in 0..<2 where (try? FileManager.default.removeItem(at: folder)) != nil { return }
    }
}
