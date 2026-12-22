import Darwin
import Foundation
import os
import PresenterCore

/// The writing side of the show file; `ShowStateStore.load` reads it. Calls block.
struct ShowFile: Sendable {
    let url: URL
    /// The system call that tests replace. Answers as it does, with `errno`.
    var rename: @Sendable (_ from: String, _ to: String) -> Int32 = { Darwin.rename($0, $1) }

    private static let temporaryMark = ".new-"

    /// What a crash inside `write` left. Only for whoever has the library, and before the first `write`: another copy's
    /// file may be a write that is going on. Only names that `write` makes.
    func removeLeftovers() {
        let folder = url.deletingLastPathComponent().path(percentEncoded: false)
        let start = url.lastPathComponent + Self.temporaryMark
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where name.hasPrefix(start) {
            let end = String(name.dropFirst(start.count))
            guard UUID(uuidString: end)?.uuidString == end else { continue }
            if unlink("\(folder)/\(name)") != 0 { SessionLog.logger.error("leftover of a save not removed: error \(errno)") }
        }
    }

    /// Copies the file to a name of its own beside it. A copy, not a move: a crash must not leave no show file.
    func keepAside(now: Date = Date()) -> URL? {
        let aside = url.appendingPathExtension("replaced-\(Int(now.timeIntervalSince1970))-\(UUID().uuidString)")
        return (try? FileManager.default.copyItem(at: url, to: aside)) == nil ? nil : aside
    }

    /// Replaces the file atomically: written beside it (mode 0600), synced, then renamed over it.
    /// A missing folder is made (mode 0700).
    func write(_ state: ShowState, at date: Date = Date()) throws {
        let data = try ShowSnapshot.encode(state, savedAt: date)
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let target = url.path(percentEncoded: false)
        let temporary = "\(target)\(Self.temporaryMark)\(UUID().uuidString)"
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Self.lastError() }
        do {
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            // `fsync` alone lets the drive put the rename ahead of the data (man 2 fsync). A barrier does not;
            // not every volume takes one.
            if fcntl(descriptor, F_BARRIERFSYNC) != 0 { try handle.synchronize() }
            try handle.close()
            guard rename(temporary, target) == 0 else { throw Self.lastError() }
        } catch {
            unlink(temporary)
            throw error
        }
        // So that the rename survives a power cut. The new file is already in place if this fails.
        let directory = open(folder.path(percentEncoded: false), O_RDONLY | O_CLOEXEC)
        if directory >= 0 {
            if fsync(directory) != 0 { SessionLog.logger.error("show folder not synced: error \(errno)") }
            close(directory)
        }
    }

    private static func lastError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}

/// Writes the newest state handed to it, one write at a time, away from the caller's thread.
/// A state that could not be written is kept and tried again, after `retrySeconds` and with each newer one.
final class ShowSaver: Sendable {
    private struct Slot {
        var newest: ShowState? // still to be written; newer than whatever is being written
        var isScheduled = false // a write of `newest` is on the queue
        var isRetryArmed = false // a timer is running
        var isFailing = false
    }

    private let slot = OSAllocatedUnfairLock(initialState: Slot())
    private let queue = DispatchQueue(label: "app.presenter.session.saver", qos: .utility)
    private let retrySeconds: Double
    private let write: @Sendable (ShowState) throws -> Void
    private let failing: @Sendable (Bool) -> Void
    private let sleep: @Sendable (Double) async throws -> Void

    /// `failing` is called when saving starts to fail and when it works again, on any thread.
    init(retrySeconds: Double, write: @escaping @Sendable (ShowState) throws -> Void,
         failing: @escaping @Sendable (Bool) -> Void,
         sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.retrySeconds = retrySeconds
        self.write = write
        self.failing = failing
        self.sleep = sleep
    }

    /// Returns at once. A state that has not been written yet is replaced.
    func save(_ state: ShowState) {
        let isIdle = slot.withLock { slot in
            slot.newest = state
            defer { slot.isScheduled = true }
            return !slot.isScheduled
        }
        if isIdle { schedule() }
    }

    /// Writes what is waiting, a failed state too, without waiting for the timer. True: nothing is left to write.
    /// Does not return while a write hangs.
    func flush() async -> Bool {
        await withCheckedContinuation { waiter in
            queue.async {
                self.writeNewest()
                waiter.resume(returning: self.slot.withLock { $0.newest == nil })
            }
        }
    }

    private func schedule() { queue.async { self.writeNewest() } }

    /// Only on `queue`.
    private func writeNewest() {
        let taken = slot.withLock { slot in
            slot.isScheduled = false
            defer { slot.newest = nil }
            return slot.newest
        }
        guard let state = taken else { return }
        do {
            try write(state)
        } catch {
            keep(state, after: error)
            return
        }
        let hasRecovered = slot.withLock { slot in
            defer { slot.isFailing = false }
            return slot.isFailing
        }
        guard hasRecovered else { return }
        SessionLog.logger.notice("show saved again")
        failing(false)
    }

    private func keep(_ state: ShowState, after error: any Error) {
        let (isFirst, needsTimer) = slot.withLock { slot in
            if slot.newest == nil { slot.newest = state } // one that arrived during the write wins
            defer {
                slot.isFailing = true
                slot.isRetryArmed = true
            }
            return (!slot.isFailing, !slot.isRetryArmed)
        }
        if isFirst {
            let code = (error as NSError).code
            SessionLog.logger.error("show not saved: error \(code)")
            failing(true)
        }
        guard needsTimer else { return }
        Task { [weak self, sleep, retrySeconds] in
            try? await sleep(retrySeconds)
            self?.retry()
        }
    }

    private func retry() {
        let isDue = slot.withLock { slot in
            slot.isRetryArmed = false
            guard slot.newest != nil, !slot.isScheduled else { return false }
            slot.isScheduled = true
            return true
        }
        if isDue { schedule() }
    }
}
