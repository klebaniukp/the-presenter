import Foundation
import Testing
@testable import PresenterSession

// `standard()` is not called: the tests keep away from this user's own folder.
@Test func theShowFileIsBesideTheLibraryAndNothingIsMade() throws {
    let folder = try TemporaryFolder()
    let root = folder.url.appendingPathComponent("Presenter/Library", isDirectory: true)
    let places = SessionPlaces.around(libraryRoot: root)
    #expect(places.libraryRoot == root)
    #expect(places.showFile.path(percentEncoded: false)
        == folder.url.appendingPathComponent("Presenter/show.json").path(percentEncoded: false))
    #expect(try folder.names() == [])
}
