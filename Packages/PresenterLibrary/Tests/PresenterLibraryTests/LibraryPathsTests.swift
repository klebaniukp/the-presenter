import Foundation
import Testing
@testable import PresenterLibrary

@Test func layoutNames() {
    let paths = LibraryPaths(root: URL(fileURLWithPath: "/library", isDirectory: true))
    #expect(paths.manifestFile.path == "/library/library.json")
    #expect(paths.lockFile.path == "/library/library.lock")
    #expect(paths.stagingFolder.path == "/library/staging")
    #expect(paths.itemFolder(fixtureID).path == "/library/items/1A2B3C4D-0000-4000-8000-000000000001")
    #expect(LibraryPaths.deckName(fixtureID, fileExtension: "PPTX") == "deck-1A2B3C4D.pptx")
    #expect(LibraryPaths.deckName(fixtureID, fileExtension: nil) == "deck-1A2B3C4D")
    for unusable in ["", "a/b", "..", "p df", "pdf\u{0}", "é"] {
        #expect(LibraryPaths.deckName(fixtureID, fileExtension: unusable) == "deck-1A2B3C4D")
    }
    #expect(LibraryPaths.assetsName(generation: 3) == "assets-3")
    #expect(LibraryPaths.slideName(1) == "0001.jpg")
    #expect(LibraryPaths.slideName(2000, fileExtension: "png") == "2000.png")
}

@Test func titleIsTheNameWithoutExtension() {
    func title(_ path: String, isImageFolder: Bool = false) -> String {
        LibraryTitle.of(URL(fileURLWithPath: path), isImageFolder: isImageFolder)
    }
    #expect(title("/Volumes/STICK/talks/Opening talk.pptx") == "Opening talk")
    #expect(title("/Volumes/STICK/talks.v2/Talk 2.0.key") == "Talk 2.0")
    #expect(title("/Volumes/STICK/Photos 2.0", isImageFolder: true) == "Photos 2.0")
    #expect(title("/Volumes/STICK/.pdf") == ".pdf")
}

@Test(arguments: [
    ("Talk\u{0}\n\t\r\u{7F}\u{85} one", "Talk one"),
    ("invoice\u{202E}fdp.exe", "invoicefdp.exe"),
    ("\u{202A}a\u{202B}b\u{202C}c\u{202D}d\u{2066}e\u{2067}f\u{2068}g\u{2069}\u{2028}\u{2029}", "abcdefg"),
    ("  spaced  ", "spaced"),
    ("", "Untitled"),
    (" \n\u{202E} ", "Untitled"),
    ("Q1/Q2: ..\\plan", "Q1/Q2: ..\\plan"), // separators stay: a title never becomes a path
    ("שלום\u{200F} 👩‍🚀", "שלום\u{200F} 👩‍🚀"), // marks and joiners stay
])
func titleCleaning(raw: String, expected: String) {
    #expect(LibraryTitle.cleaned(raw).unicodeScalars.elementsEqual(expected.unicodeScalars))
}

@Test func titleIsInNFC() {
    // macOS file names often come decomposed. `==` on String cannot tell the two apart, the scalars can.
    let cleaned = LibraryTitle.cleaned("Cafe\u{301}")
    #expect(Array(cleaned.unicodeScalars) == Array("Caf\u{E9}".unicodeScalars))
    // A removed character must not keep a letter and its accent apart.
    #expect(Array(LibraryTitle.cleaned("e\u{1}\u{301}").unicodeScalars) == ["\u{E9}"])
}

@Test func longTitleIsCut() {
    #expect(LibraryTitle.cleaned(String(repeating: "a", count: 10_000)) == String(repeating: "a", count: 200))
    #expect(LibraryTitle.cleaned(String(repeating: "👩‍🚀", count: 201)).count == 200)
    #expect(LibraryTitle.cleaned(String(repeating: "a", count: 199) + " b") == String(repeating: "a", count: 199))
}
