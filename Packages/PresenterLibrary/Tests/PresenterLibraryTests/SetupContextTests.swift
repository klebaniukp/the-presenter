import Foundation
import Testing
@testable import PresenterLibrary
@testable import ShowSetup

// `real()` is only looked at: nothing here calls what would ask a terminal, read a font folder of the Mac, write to
// the run's output, install or download.

private struct NoDownloader: Downloading {
    func download(_ url: URL, to file: URL) async throws(DownloadFailure) -> Downloaded { throw .offline }
}

@Test func theRealContextIsTheMacs() throws {
    let context = SetupContext.real()
    let install = try #require(context.install)
    #expect(install.userFontsDirectory == FontCatalogue.userFolder)
    #expect(install.computerFontsDirectory.path == "/Library/Fonts")
    #expect(install.temporaryDirectory == FileManager.default.temporaryDirectory)
    let downloader = try #require(install.downloader as? WebDownloader)
    #expect(downloader.configure == nil)
    let user = install.userID()
    #expect(user.real == getuid())
    #expect(user.effective == geteuid())
    #expect(install.minimumArchiveBytes == AptosPackage.minimumBytes)
    #expect(String(describing: context.limits) == String(describing: LibraryLimits()))
}

private func contextWithoutInstall() -> SetupContext {
    SetupContext(executableDirectory: nil,
                 makeCatalogue: { FontCatalogue(folders: [], readsInstalled: false) }, print: { _ in })
}

@Test func nothingIsTrappedWhereNothingCanBeInstalled() {
    #expect(contextWithoutInstall().trapInterrupts([SIGWINCH]) {}.isEmpty)
}

/// SIGWINCH does nothing to a program that does not ask for it, so it can be sent to the whole test run.
@Test(.timeLimit(.minutes(1))) func aTrappedSignalRemovesWhatInstallHolds() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let held = folder.appendingPathComponent("held", isDirectory: true)
    var context = contextWithoutInstall()
    let install = InstallContext(
        userFontsDirectory: folder, computerFontsDirectory: folder, temporaryDirectory: folder,
        downloader: NoDownloader(), confirm: { nil }, userID: { (501, 501) })
    context.install = install
    #expect(install.interruption.makeFolder(held))

    let (stream, done) = AsyncStream.makeStream(of: Void.self)
    let sources = context.trapInterrupts([SIGWINCH]) { done.yield() }
    defer {
        sources.forEach { $0.cancel() }
        signal(SIGWINCH, SIG_DFL)
    }
    #expect(sources.count == 1)
    // A source starts to watch a little after it is made, so the signal is sent until it is seen.
    let sender = Task {
        while !Task.isCancelled {
            kill(getpid(), SIGWINCH)
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
    defer { sender.cancel() }
    for await _ in stream { break }

    #expect(!FileManager.default.fileExists(atPath: held.path))
    #expect(install.interruption.isInterrupted)
}
