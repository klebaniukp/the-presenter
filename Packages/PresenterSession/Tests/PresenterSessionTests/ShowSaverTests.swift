import Foundation
import PresenterCore
import Testing
@testable import PresenterSession

// The time limits turn a saver that never writes or never retries into a failed test instead of a hang.
private func saver(_ writer: Writer, _ sleeper: Sleeper = Sleeper(), told: Record<Bool> = Record()) -> ShowSaver {
    ShowSaver(retrySeconds: 5, write: { try writer.write($0) }, failing: { told.add($0) },
              sleep: { await sleeper.sleep($0) })
}

@Test(.timeLimit(.minutes(1))) func onlyTheNewestWaitingStateIsWritten() async {
    let writer = Writer()
    let saver = saver(writer)
    var started = writer.started.makeAsyncIterator()
    writer.holdNext()
    saver.save(numbered(1))
    #expect(await started.next() == 1)
    saver.save(numbered(2))
    saver.save(numbered(3))
    writer.release()
    #expect(await saver.flush())
    #expect(writer.written.values == [1, 3])
}

@Test(.timeLimit(.minutes(1))) func aThousandRapidSavesEndWithTheLastOneInTwoWrites() async throws {
    let folder = try TemporaryFolder()
    let file = ShowFile(url: folder.showFile)
    let writer = Writer()
    let saver = ShowSaver(retrySeconds: 5, write: { try writer.write($0); try file.write($0) }, failing: { _ in })
    var started = writer.started.makeAsyncIterator()
    writer.holdNext()
    saver.save(numbered(1))
    #expect(await started.next() == 1)
    for n in 2...1000 { saver.save(numbered(n)) }
    writer.release()
    #expect(await saver.flush())
    #expect(writer.written.values == [1, 1000])
    #expect(try loaded(folder.showFile) == 1000)
    #expect(try folder.names() == ["show.json"])
}

@Test(.timeLimit(.minutes(1))) func writesNeverOverlap() async {
    let running = Record<Int>()
    let overlaps = Record<Int>()
    let saver = ShowSaver(retrySeconds: 5, write: { state in
        running.add(1)
        if running.values.reduce(0, +) != 1 { overlaps.add(number(of: state)) }
        usleep(200)
        running.add(-1)
    }, failing: { _ in })
    await withTaskGroup(of: Void.self) { group in
        for task in 0..<8 {
            group.addTask {
                for n in 0..<50 {
                    saver.save(numbered(task * 100 + n))
                    if n % 10 == 0 { _ = await saver.flush() }
                }
            }
        }
    }
    #expect(await saver.flush())
    #expect(running.values.count > 2)
    #expect(overlaps.values == [])
}

@MainActor @Test(.timeLimit(.minutes(1))) func saveReturnsWhileAWriteHangs() async {
    let writer = Writer()
    let saver = saver(writer)
    var started = writer.started.makeAsyncIterator()
    writer.holdNext()
    saver.save(numbered(1))
    #expect(await started.next() == 1)
    let took = ContinuousClock().measure { saver.save(numbered(2)) }
    #expect(took < .seconds(1))
    writer.release()
    #expect(await saver.flush())
}

@Test(.timeLimit(.minutes(1))) func aFailureIsToldOnceRetriedAndRecovered() async {
    let writer = Writer(), sleeper = Sleeper(), told = Record<Bool>()
    let saver = saver(writer, sleeper, told: told)
    var started = writer.started.makeAsyncIterator()
    var asked = sleeper.asked.makeAsyncIterator()
    writer.fails = true
    saver.save(numbered(1))
    #expect(await started.next() == 1)
    #expect(await asked.next() == 5)
    #expect(told.values == [true])

    // A newer state is tried at once, without a second timer or a second word.
    saver.save(numbered(2))
    #expect(await started.next() == 2)
    #expect(await saver.flush() == false)
    #expect(await started.next() == 2)
    #expect(told.values == [true])
    #expect(sleeper.requests.values == [5])

    // The timer tries again, and arms the next one.
    sleeper.wake()
    #expect(await started.next() == 2)
    #expect(await asked.next() == 5)

    writer.fails = false
    sleeper.wake()
    #expect(await started.next() == 2)
    #expect(await saver.flush())
    #expect(writer.written.values == [2])
    #expect(told.values == [true, false])
    #expect(sleeper.requests.values == [5, 5])
}

@Test(.timeLimit(.minutes(1))) func aStateThatFailedNeverOvertakesANewerOne() async {
    let writer = Writer()
    let saver = saver(writer)
    var started = writer.started.makeAsyncIterator()
    writer.fails = true
    writer.holdNext()
    saver.save(numbered(1))
    #expect(await started.next() == 1)
    saver.save(numbered(2)) // while 1 is being written, which then fails
    writer.holdNext() // holds the write after it, so that the first has failed before the writer works again
    writer.release()
    let following = await started.next()
    writer.fails = false
    writer.release()
    #expect(await saver.flush())
    #expect(following == 2)
    #expect(writer.written.values == [2])
}

@Test(.timeLimit(.minutes(1))) func flushWithNothingWritesNothing() async {
    let writer = Writer()
    #expect(await saver(writer).flush())
    #expect(writer.written.values == [])
}

@Test(.timeLimit(.minutes(1))) func flushWritesWhatIsWaiting() async {
    let writer = Writer()
    let saver = saver(writer)
    saver.save(numbered(7))
    #expect(await saver.flush())
    #expect(writer.written.values == [7])
}

@Test(.timeLimit(.minutes(1))) func flushWhileFailingSaysSoAndTriesAgain() async {
    let writer = Writer()
    let saver = saver(writer)
    writer.fails = true
    saver.save(numbered(1))
    #expect(await saver.flush() == false)
    writer.fails = false
    #expect(await saver.flush()) // without the timer
    #expect(writer.written.values == [1])
}

@Test(.timeLimit(.minutes(1))) func aReadOnlyFolderIsRetriedUntilItCanBeWritten() async throws {
    let folder = try TemporaryFolder()
    let path = folder.url.path(percentEncoded: false)
    let file = ShowFile(url: folder.showFile)
    try file.write(numbered(1))
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path) }

    let sleeper = Sleeper()
    let (changes, announce) = AsyncStream.makeStream(of: Bool.self)
    let saver = ShowSaver(retrySeconds: 5, write: { try file.write($0) }, failing: { announce.yield($0) },
                          sleep: { await sleeper.sleep($0) })
    var told = changes.makeAsyncIterator()
    var asked = sleeper.asked.makeAsyncIterator()
    saver.save(numbered(2))
    #expect(await told.next() == true)
    #expect(await asked.next() == 5)
    #expect(try loaded(folder.showFile) == 1)

    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
    sleeper.wake()
    #expect(await told.next() == false)
    #expect(try loaded(folder.showFile) == 2)
}
