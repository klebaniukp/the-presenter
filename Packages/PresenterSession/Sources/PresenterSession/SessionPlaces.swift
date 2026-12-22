import Foundation
import PresenterLibrary

/// Where a run keeps the library and the last show.
public struct SessionPlaces: Sendable {
    public var libraryRoot: URL
    public var showFile: URL
    public init(libraryRoot: URL, showFile: URL) {
        self.libraryRoot = libraryRoot
        self.showFile = showFile
    }

    /// This user's places, from `Library.defaultRoot()`. Nothing is made or read.
    public static func standard() throws -> SessionPlaces { around(libraryRoot: try Library.defaultRoot()) }

    /// The show file lies beside the library's folder, not in it: a library that will not open must not take
    /// the show with it.
    static func around(libraryRoot: URL) -> SessionPlaces {
        SessionPlaces(libraryRoot: libraryRoot,
                      showFile: libraryRoot.deletingLastPathComponent()
                          .appendingPathComponent("show.json", isDirectory: false))
    }
}
