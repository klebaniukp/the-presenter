import Foundation
import PresenterLibrary

/// Everything of the machine that `presenter-fonts` uses, so that a test can stand in for it.
public struct SetupContext: Sendable {
    /// The folder of the program: its default font list lies there. Nil if it is not known.
    var executableDirectory: URL?
    var makeCatalogue: @Sendable () -> FontCatalogue
    var limits: LibraryLimits // of reading a deck
    var print: @Sendable (String) -> Void
    var install: InstallContext? // nil: nothing can be installed

    package init(executableDirectory: URL?, makeCatalogue: @escaping @Sendable () -> FontCatalogue,
                 limits: LibraryLimits = LibraryLimits(), print: @escaping @Sendable (String) -> Void) {
        self.executableDirectory = executableDirectory
        self.makeCatalogue = makeCatalogue
        self.limits = limits
        self.print = print
    }

    /// The Mac that the program runs on.
    public static func real() -> Self {
        var context = Self(
            executableDirectory: Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent(),
            makeCatalogue: { FontCatalogue(folders: [FontCatalogue.powerPointFolder]) },
            // Not buffered: a prompt is seen, and nothing is lost when an interruption ends the program.
            print: { try? FileHandle.standardOutput.write(contentsOf: Data("\($0)\n".utf8)) })
        context.install = InstallContext(
            userFontsDirectory: FontCatalogue.userFolder,
            computerFontsDirectory: URL(fileURLWithPath: "/Library/Fonts", isDirectory: true),
            temporaryDirectory: FileManager.default.temporaryDirectory,
            downloader: WebDownloader(),
            confirm: { isatty(STDIN_FILENO) == 1 ? readLine() : nil },
            userID: { (getuid(), geteuid()) })
        return context
    }

    /// On one of `signals`, removes what `install` holds for the moment, then calls `then`.
    public func trapInterrupts(_ signals: [Int32],
                               then: @escaping @Sendable () -> Void) -> [any DispatchSourceSignal] {
        install?.interruption.trap(signals, then: then) ?? []
    }
}

/// What `install` needs on top.
struct InstallContext: Sendable {
    var userFontsDirectory: URL
    var computerFontsDirectory: URL // only read
    var temporaryDirectory: URL
    var downloader: any Downloading
    var confirm: @Sendable () -> String? // one line from the terminal; nil when there is none
    var userID: @Sendable () -> (real: uid_t, effective: uid_t)
    var minimumArchiveBytes = AptosPackage.minimumBytes
    var interruption = Interruption()
}
