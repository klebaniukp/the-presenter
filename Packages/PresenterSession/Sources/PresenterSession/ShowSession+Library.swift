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
        noteMissing()
        edit { _ in }
        startSaving()
        resumeChecksIfDue()
    }

    private func libraryFailed(_ error: LibraryError, since began: ContinuousClock.Instant) {
        status.library = .failed(error)
        note("library open: failed \(error), late=\(openWaiter == nil), \(Self.milliseconds(since: began)) ms")
        if error == .inUse {
            // The show file belongs to the other copy too.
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

    /// At quit, once: the last save, for a limited time, then the library. The stage is left as it is.
    public func close() async {
        guard !isClosed else { return }
        isClosed = true
        hasLaunched = true
        status.isRunning = false
        stopWaiting()
        let isSaved = await finishSaving()
        stage.saver = nil // from here on the file may be another copy's
        await library?.close()
        note("closed: saved=\(isSaved)")
    }

    /// `flush` does not return while a write hangs, so it is left behind when the time is up.
    private func finishSaving() async -> Bool {
        guard let saver = stage.saver else { return stage.unsaved == nil }
        return await withCheckedContinuation { waiter in
            closeWaiter = waiter
            let timer = Task { [weak self, sleep, closeSeconds] in
                guard (try? await sleep(closeSeconds)) != nil else { return }
                self?.endSaving(false)
            }
            Task { [weak self] in
                let isSaved = await saver.flush()
                timer.cancel()
                self?.endSaving(isSaved)
            }
        }
    }

    private func endSaving(_ isSaved: Bool) {
        closeWaiter?.resume(returning: isSaved)
        closeWaiter = nil
    }
}
