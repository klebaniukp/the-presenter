import Foundation
import PresenterLibrary

/// Everything of the machine that `presenter-fonts` uses, so that a test can stand in for it.
public struct SetupContext: Sendable {
    /// The folder of the program: its default font list lies there. Nil if it is not known.
    var executableDirectory: URL?
    var makeCatalogue: @Sendable () -> FontCatalogue
    var limits: LibraryLimits // of reading a deck
    var print: @Sendable (String) -> Void

    package init(executableDirectory: URL?, makeCatalogue: @escaping @Sendable () -> FontCatalogue,
                 limits: LibraryLimits = LibraryLimits(), print: @escaping @Sendable (String) -> Void) {
        self.executableDirectory = executableDirectory
        self.makeCatalogue = makeCatalogue
        self.limits = limits
        self.print = print
    }

    /// The Mac that the program runs on.
    public static func real() -> Self {
        Self(executableDirectory: Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent(),
             makeCatalogue: { FontCatalogue(folders: [FontCatalogue.powerPointFolder]) },
             print: { Swift.print($0) })
    }
}
