import Foundation
import os
import Testing
@testable import PresenterLibrary
@testable import ShowSetup

/// A run of `check` against two temporary folders, which stand in for the user's fonts and PowerPoint's: "User Face"
/// in the first, "Office Face" in the second, "Shared Face" in both. Nothing that is installed on the Mac is read.
private final class CheckPlace {
    let folder: URL
    private let printed = OSAllocatedUnfairLock<[String]>(initialState: [])

    var lines: [String] { printed.withLock { $0 } }

    init() throws {
        folder = try temporaryFolder()
        for (name, faces) in [("user", ["User Face", "Shared Face"]), ("office", ["Office Face", "Shared Face"])] {
            let fonts = folder.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: fonts, withIntermediateDirectories: false)
            for face in faces { try TestFontFile.write(family: face, style: "Light", in: fonts) }
        }
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    func file(_ name: String, _ data: Data) throws -> String {
        let file = folder.appendingPathComponent(name)
        try data.write(to: file)
        return file.path
    }

    @discardableResult
    func list(_ text: String, as name: String = "list.txt") throws -> String { try file(name, Data(text.utf8)) }

    func run(_ arguments: [String], besideProgram: Bool = false, limits: LibraryLimits = LibraryLimits()) async -> Int32 {
        printed.withLock { $0 = [] }
        let user = folder.appendingPathComponent("user", isDirectory: true)
        let office = folder.appendingPathComponent("office", isDirectory: true)
        let context = SetupContext(
            executableDirectory: besideProgram ? folder : folder.appendingPathComponent("nothing", isDirectory: true),
            makeCatalogue: { FontCatalogue(folders: [user, office], userFonts: user, readsInstalled: false) },
            limits: limits) { [printed] line in printed.withLock { $0.append(line) } }
        return await runPresenterFonts(arguments, context)
    }
}

private let powerPointOnly = "  (PowerPoint only: Keynote and Presenter's own players do not see it)"

@Test func checkSucceedsWhenEveryFontIsThere() async throws {
    let place = try CheckPlace()
    let list = try place.list("User Face\nOffice Face\nShared Face\n")
    #expect(await place.run(["check", "--list", list]) == 0)
    #expect(place.lines == [
        "present  Office Face  [powerpoint]\(powerPointOnly)", "present  Shared Face  [user, powerpoint]",
        "present  User Face  [user]", "0 of 3 missing",
    ])
}

@Test func checkFailsForAMissingFont() async throws {
    let place = try CheckPlace()
    let list = try place.list("User Face\nAbsent Face\n")
    #expect(await place.run(["check", "--list", list]) == 1)
    #expect(place.lines == ["MISSING  Absent Face", "present  User Face  [user]", "1 of 2 missing"])
}

@Test func checkAddsTheNamedFontsToTheListOnce() async throws {
    let place = try CheckPlace()
    let other = try place.list("Absent Face\n", as: "other.txt")
    let list = try place.list("User Face\n")
    let arguments = ["check", "--list", other, "--list", list, "--font", "USER FACE", "--font", "Extra Face",
                     "--font", "MS Shell Dlg"]
    #expect(await place.run(arguments) == 1)
    #expect(place.lines == ["MISSING  Extra Face", "present  User Face  [user]", "1 of 2 missing"])
    // Without the list, also when one is named.
    #expect(await place.run(["check", "--list", list, "--no-list", "--font", "Office Face"]) == 0)
    #expect(place.lines.last == "0 of 1 missing")
}

@Test func checkReadsTheListBesideTheProgram() async throws {
    let place = try CheckPlace()
    #expect(await place.run(["check"], besideProgram: true) == 2)
    #expect(place.lines.first?.hasPrefix("error: no font list") == true)
    try place.list("User Face\n", as: "show-fonts.txt")
    #expect(await place.run(["check"], besideProgram: true) == 0)
    #expect(place.lines == ["present  User Face  [user]", "0 of 1 missing"])
}

@Test func aFontListTakesCommentsBlankLinesAndWindowsLineEnds() {
    let text = "\u{FEFF}# Absent Face\r\n\r\n  User Face  \r\n\t# more\r\nOffice Face # in PowerPoint\n   \nUser Face\r"
    #expect(FontList.parse(Data(text.utf8)) == ["User Face", "Office Face", "User Face"])
    #expect(FontList.parse(Data()) == [])
}

@Test func aFontListThatIsNoUTF8OrTooLargeIsRefused() throws {
    let utf16 = try #require("User Face".data(using: .utf16))
    let utf16WithoutMark = try #require("User Face".data(using: .utf16LittleEndian))
    let tooMany = Data(String(repeating: "A\n", count: FontList.names + 1).utf8)
    let tooLong = Data(String(repeating: "A", count: FontList.nameBytes + 1).utf8)
    let tooBig = Data(String(repeating: "#", count: FontList.fileBytes + 1).utf8)
    for data in [utf16, utf16WithoutMark, Data([0x41, 0xFF]), tooMany, tooLong, tooBig] {
        #expect(FontList.parse(data) == nil)
    }
    #expect(FontList.parse(Data(String(repeating: "A\n", count: FontList.names).utf8))?.count == FontList.names)
    #expect(FontList.parse(Data(String(repeating: "A", count: FontList.nameBytes).utf8))?.count == 1)
}

@Test(arguments: [
    [], ["uninstall"], ["check", "--unknown"], ["check", "stray"], ["check", "--font"], ["check", "--font", " "],
    ["check", "--list", "--no-list"], ["check", "--deck"],
])
func checkRefusesWrongArguments(_ arguments: [String]) async throws {
    let place = try CheckPlace()
    #expect(await place.run(arguments) == 2)
    #expect(place.lines.contains(CheckOptions.usage))
}

/// A path that was typed in the wrong place is told by its last name only.
@Test func checkDoesNotPrintTheFolderOfAStrayArgument() async throws {
    let place = try CheckPlace()
    #expect(await place.run(["check", place.folder.appendingPathComponent("talk.pptx").path]) == 2)
    #expect(place.lines.first == "error: unknown argument talk.pptx")
}

@Test func checkRefusesAListItCannotRead() async throws {
    let place = try CheckPlace()
    let missing = place.folder.appendingPathComponent("gone.txt").path
    for path in [missing, place.folder.path, "/dev/null"] {
        #expect(await place.run(["check", "--list", path]) == 2)
        #expect(place.lines.count == 1)
        #expect(place.lines.first?.hasPrefix("error: cannot read list ") == true)
        #expect(place.lines.first?.contains(place.folder.path) == false)
    }
}

/// A deck whose theme names "User Face" and "Office Face" and whose slide names `fonts`.
private func deck(_ fonts: [String], embedded: [String] = []) -> Data {
    let runs = fonts.map { TestPPTX.text("<a:latin typeface=\"\($0)\"/>") }.joined()
    let list = embedded.map { "<p:embeddedFont><p:font typeface=\"\($0)\"/></p:embeddedFont>" }.joined()
    var deck = TestPPTX([TestPPTX.Slide("slide1.xml", shapes: runs)],
                        presentation: "<p:embeddedFontLst>\(list)</p:embeddedFontLst>")
    deck["ppt/theme/theme1.xml"] = deck.theme(major: "User Face", minor: "Office Face")
    return deck.archive()
}

@Test func checkAsksForTheFontsOfADeck() async throws {
    let place = try CheckPlace()
    let talk = try place.file("talk.pptx", deck(["Absent Face", "Brought Face", "MS Shell Dlg 2", "Shared Face"],
                                                embedded: ["Brought Face", "Shared Face"]))
    #expect(await place.run(["check", "--no-list", "--deck", talk]) == 1)
    #expect(place.lines == [
        "MISSING  Absent Face", "embedded Brought Face  [in talk.pptx]",
        "present  Office Face  [powerpoint]\(powerPointOnly)", "present  Shared Face  [user, powerpoint]",
        "present  User Face  [user]", "1 of 5 missing",
    ])
}

@Test func anEmbeddedFontServesOnlyItsOwnDeck() async throws {
    let place = try CheckPlace()
    let holds = try place.file("holds.pptx", deck(["Brought Face"], embedded: ["Brought Face"]))
    let needs = try place.file("needs.pptx", deck(["Brought Face"]))
    #expect(await place.run(["check", "--no-list", "--deck", holds]) == 0)
    for arguments in [["--deck", holds, "--deck", needs], ["--deck", holds, "--font", "Brought Face"]] {
        #expect(await place.run(["check", "--no-list"] + arguments) == 1)
        #expect(place.lines.first == "MISSING  Brought Face")
    }
}

@Test func checkPrintsANameFromADeckClean() async throws {
    let place = try CheckPlace()
    let talk = try place.file("\u{1B}[2Jtalk.pptx", deck(["Evil\u{202E}\u{85}Face"],
                                                        embedded: ["Held\u{202E}Face"]))
    #expect(await place.run(["check", "--no-list", "--deck", talk]) == 1)
    #expect(place.lines.contains("MISSING  EvilFace"))
    #expect(place.lines.contains("embedded HeldFace  [in [2Jtalk.pptx]"))
    let removed: Set<Unicode.Scalar> = ["\u{1B}", "\u{85}", "\u{202E}"]
    #expect(!place.lines.joined().unicodeScalars.contains { removed.contains($0) })
}

@Test func checkSaysWhichDeckItCannotReadAndStillReports() async throws {
    let place = try CheckPlace()
    let junk = try place.file("junk.pptx", Data("not a deck".utf8))
    var parts = TestPPTX()
    parts["ppt/presentation.xml"] = "<!DOCTYPE p [<!ENTITY a \"b\">]><p/>"
    let hostile = try place.file("hostile.pptx", parts.archive())
    let gone = place.folder.appendingPathComponent("gone.pptx").path
    let good = try place.file("good.pptx", deck([]))
    for bad in [junk, hostile, gone] {
        #expect(await place.run(["check", "--no-list", "--deck", bad, "--deck", good]) == 2)
        let name = URL(fileURLWithPath: bad).lastPathComponent
        #expect(place.lines.first?.hasPrefix("error: cannot read deck \(name): ") == true)
        #expect(place.lines.last == "0 of 2 missing")
        #expect(!place.lines.joined().contains(place.folder.path))
    }
}

@Test func checkGivesUpOnADeckAfterTheTimeLimit() async throws {
    let place = try CheckPlace()
    let talk = try place.file("talk.pptx", deck([]))
    var limits = LibraryLimits()
    limits.pptxSeconds = 0
    #expect(await place.run(["check", "--no-list", "--deck", talk], limits: limits) == 2)
    #expect(place.lines.first == "error: cannot read deck talk.pptx: took too long")
}

/// The list in the sources, which the kit takes along.
@Test func theDefaultListNamesTheSixteenShowFonts() throws {
    let list = URL(fileURLWithPath: #filePath).appendingPathComponent("../../../../../scripts/show-fonts.txt")
        .standardizedFileURL
    let names = try #require(FontList.read(list))
    #expect(names == [
        "Aptos", "Aptos Display", "Aptos Narrow", "Calibri", "Calibri Light", "Cambria", "Arial", "Times New Roman",
        "Courier New", "Verdana", "Georgia", "Trebuchet MS", "Tahoma", "Consolas", "Century Gothic", "Wingdings",
    ])
}

/// Told by the bytes: to `String.contains` a "/" followed by a combining mark is no "/".
@Test func aReasonThatCouldHoldAPathIsNotRepeated() {
    for reason in ["a/b", "a/\u{301}b", "a\u{600}/b", "/\u{301}Users"] {
        #expect(shownReason(reason) == "unreadable", "\(reason)")
    }
    #expect(shownReason("damaged") == "damaged")
}

@Test func checkDoesNotPrintTheFolderOfAStrayArgumentWithAMark() async throws {
    let place = try CheckPlace()
    #expect(await place.run(["check", "/secret/\u{301}talk.pptx"]) == 2)
    #expect(!place.lines.joined().contains("secret"), "\(place.lines)")
}

/// A file named for `--list`, `--deck` or `--archive` is told by its last part, also if that begins with a mark.
@Test func aFileThatCannotBeReadIsToldWithoutItsFolderAlsoWithAMark() async throws {
    let place = try CheckPlace()
    let gone = place.folder.appendingPathComponent("\u{301}gone").path
    for arguments in [["check", "--list", gone], ["check", "--no-list", "--deck", gone]] {
        #expect(await place.run(arguments) == 2)
        #expect(!place.lines.joined().contains(place.folder.lastPathComponent), "\(place.lines)")
    }
}
