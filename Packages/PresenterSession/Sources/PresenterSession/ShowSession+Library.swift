import Foundation
import PresenterCore
import PresenterLibrary

public enum RemovalError: Error, Equatable, Sendable { case onStage, inShow([ItemID]), library(LibraryError) }

// Opening the library, following it, deleting from it, and the end of the run.
extension ShowSession {
    // MARK: Opening

    /// "Try again", after the library did not open. Does nothing while it is open or being opened. Returns with the
    /// answer, or after as long as at launch.
    public func openLibrary() async {
        guard status.isRunning, library == nil, !isOpening else { return }
        await openLibraryInTime()
    }

    /// Returns with the library's answer or when the time is up. An answer after that is taken as well. While another
    /// copy has the library it is asked again: one that was just killed may still be exiting.
    func openLibraryInTime() async {
        isOpening = true
        hasSeenOtherCopy = false
        status.library = .opening
        await withCheckedContinuation { waiter in
            openWaiter = waiter
            let began = ContinuousClock.now
            let timer = Task { [weak self, sleep, openSeconds] in
                guard (try? await sleep(openSeconds)) != nil, let self, openWaiter != nil else { return }
                timeIsUp(since: began)
            }
            Task { [weak self, openRoot, openRetrySeconds, sleep, root = places.libraryRoot] in
                while true {
                    do throws(LibraryError) {
                        let library = try await openRoot(root)
                        let changes = await library.changes() // first, so that nothing falls between the two
                        let entries = await library.entries
                        if let self, !isClosed {
                            attach(library, entries, changes, since: began)
                        } else {
                            await library.close() // too late: the next run needs the lock
                        }
                        break
                    } catch {
                        guard error == .inUse, self?.willAskAgain() == true else {
                            self?.libraryFailed(error, since: began)
                            break
                        }
                    }
                    try? await sleep(openRetrySeconds)
                    guard self?.openWaiter != nil else { break } // `timeIsUp` has given the answer
                }
                timer.cancel()
                self?.isOpening = false
                self?.stopWaiting()
            }
        }
    }

    private func willAskAgain() -> Bool {
        guard openWaiter != nil else { return false }
        if !hasSeenOtherCopy { note("library open: inUse, trying again") }
        hasSeenOtherCopy = true
        return true
    }

    private func timeIsUp(since began: ContinuousClock.Instant) {
        if hasSeenOtherCopy {
            libraryFailed(.inUse, since: began)
        } else {
            note("library open: no answer after \(openSeconds) s, going on without it")
        }
        stopWaiting()
    }

    private func stopWaiting() {
        openWaiter?.resume()
        openWaiter = nil
    }

    /// With the show running it catches up here; at launch, `launch` does that.
    private func attach(_ library: Library, _ entries: [LibraryEntry], _ changes: AsyncStream<LibraryChange>,
                        since began: ContinuousClock.Instant) {
        self.library = library
        self.entries = Dictionary(entries.map { ($0.libraryPath, $0) }) { first, _ in first }
        status.library = .open
        note("library open: \(entries.count) entries, late=\(openWaiter == nil), \(Self.milliseconds(since: began)) ms")
        Task { [weak self] in
            for await change in changes { self?.follow(change) } // ends when the library closes
        }
        guard status.isRunning else { return }
        noteMissing(in: state.show)
        edit { _ in }
        startSaving()
        resumeChecksIfDue()
    }

    private func libraryFailed(_ error: LibraryError, since began: ContinuousClock.Instant) {
        status.library = .failed(error)
        note("library open: failed \(error), late=\(openWaiter == nil), \(Self.milliseconds(since: began)) ms")
        if error == .inUse {
            // The show file belongs to the other copy too.
            if stage.saver != nil { fileHold = .lost }
            stage.saver = nil
            status.isSaving = false
        } else if status.isRunning {
            startSaving()
        }
    }

    // MARK: Following

    /// One edit for a change that shows in an item, none for the others, such as the progress of a check.
    private func follow(_ change: LibraryChange) {
        let id: LibraryID
        switch change {
        case .changed(let entry):
            id = entry.id
            entries?[entry.libraryPath] = entry
            missing.remove(entry.libraryPath)
        case .removed(let removed):
            id = removed
            guard let path = entries?.first(where: { $0.value.id == removed })?.key else { return }
            entries?[path] = nil
            missing.insert(path)
        }
        guard status.isRunning, let controller else { return } // `launch` refreshes everything
        if self.change(controller, { _ in }) { note("edit was from the library: entry=\(id.rawValue)") }
    }

    /// The only way to delete an entry: refuses while the show or the stage uses it. If the show takes it up during the
    /// removal, the item gets the badge of a missing file.
    public func remove(_ id: LibraryID) async throws(RemovalError) {
        do throws(RemovalError) {
            guard status.isRunning, let library else {
                if case .failed(let error) = status.library { throw .library(error) }
                throw .library(.notWritable)
            }
            guard let path = await library.entries.first(where: { $0.id == id })?.libraryPath else { throw .library(.unknownEntry) }
            if state.playback?.item.libraryPath == path { throw .onStage }
            let users = (state.show.queue + [state.show.loop, state.show.situational].compactMap(\.self))
                .filter { $0.libraryPath == path }.map(\.id)
            guard users.isEmpty else { throw .inShow(users) }
            do throws(LibraryError) { try await library.remove(id) } catch { throw .library(error) }
        } catch {
            let reason = switch error {
            case .onStage: "on stage"
            case .inShow(let items): "in the show \(items.count) times"
            case .library(let error): "\(error)"
            }
            note("removal refused: \(reason), entry=\(id.rawValue)")
            throw error
        }
    }

    // MARK: The end

    /// At quit: the last save, then the library, together for a limited time. What is not done by then is left behind,
    /// and the end of the process ends it. Every call returns when that is over. The stage is left as it is, but what
    /// happens on it from here on is not saved.
    public func close() async {
        if closing == nil {
            isClosed = true
            hasLaunched = true
            status.isRunning = false
            stopWaiting()
            // Before anything is awaited: an event in between would be saved after the end.
            let (saver, isSaved) = (stage.saver, stage.unsaved == nil)
            stage.saver = nil
            closing = Task { await shutDown(saver, isSaved: isSaved) }
        }
        await closing?.value
    }

    /// Neither `flush` nor the library returns while a file call hangs, so neither is awaited without the time limit.
    private func shutDown(_ saver: ShowSaver?, isSaved: Bool) async {
        let library = library
        let outcome = await withCheckedContinuation { waiter in
            closeWaiter = waiter
            let timer = Task { [weak self, sleep, closeSeconds] in
                guard (try? await sleep(closeSeconds)) != nil else { return }
                self?.endClosing("time is up")
                // In case the save is what hangs. A second call only waits for the first.
                await library?.close()
            }
            Task { [weak self] in
                let isSaved = await saver?.flush() ?? isSaved
                await library?.close() // after the save: from here on the file may be another copy's
                timer.cancel()
                self?.endClosing("saved=\(isSaved)")
            }
        }
        note("closed: \(outcome)")
    }

    private func endClosing(_ outcome: String) {
        closeWaiter?.resume(returning: outcome)
        closeWaiter = nil
    }
}
