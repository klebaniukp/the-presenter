import Foundation
import Testing
@testable import PresenterLibrary

/// A font file that no Mac has: a font of macOS, read and never changed, written to the test's folder with a name
/// table of its own.
enum TestFontFile {
    struct Failed: Error {}

    private static let source = URL(fileURLWithPath: "/System/Library/Fonts/Geneva.ttf")

    /// Family `family`, display name "`family` `style`".
    static func write(family: String, style: String, in folder: URL) throws {
        var font = [UInt8](try Data(contentsOf: source))
        var records: [UInt8] = []
        var text: [UInt8] = []
        let strings = [(1, family), (2, style), (4, "\(family) \(style)"), (6, "TestFace-\(style)")]
        for (id, string) in strings {
            let bytes = string.utf16.flatMap { big(Int($0), 2) }
            // For Windows, Unicode, US English.
            records += [3, 1, 0x409, id, bytes.count, text.count].flatMap { big($0, 2) }
            text += bytes
        }
        let table = [0, strings.count, 6 + records.count].flatMap { big($0, 2) } + records + text
        while !font.count.isMultiple(of: 4) { font.append(0) }

        let tables = Int(font[4]) << 8 | Int(font[5])
        guard let entry = (0..<tables).map({ 12 + 16 * $0 })
            .first(where: { font[$0..<$0 + 4].elementsEqual("name".utf8) }) else { throw Failed() }
        font.replaceSubrange(entry + 8..<entry + 16, with: big(font.count, 4) + big(table.count, 4))
        try Data(font + table).write(to: folder.appendingPathComponent("\(UUID().uuidString).ttf"))
    }

    private static func big(_ value: Int, _ bytes: Int) -> [UInt8] {
        (0..<bytes).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }
}

@Test func installedFontsAreFoundByFamilyAndDisplayNameInAnyCase() {
    let fonts = FontCatalogue(folders: [])
    // Courier and Times are not in the list macOS gives.
    for name in ["Helvetica", "arial", "ARIAL", "Helvetica Neue Light", "helvetica neue LIGHT", "Courier", "times"] {
        #expect(fonts.has(name), "\(name)")
    }
    #expect(!fonts.has("Presenter Test Face"))
    #expect(!fonts.has(""))
}

@Test func fontsOfTheGivenFoldersAreFoundWithoutBeingInstalled() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    try TestFontFile.write(family: "Presenter Test Face", style: "Light", in: folder)
    try Data("not a font".utf8).write(to: folder.appendingPathComponent("notes.txt"))
    let missing = folder.appendingPathComponent("no PowerPoint here", isDirectory: true)

    let fonts = FontCatalogue(folders: [missing, folder])
    for name in ["Presenter Test Face", "presenter test face light", "PRESENTER TEST FACE", "Helvetica"] {
        #expect(fonts.has(name), "\(name)")
    }
    #expect(!fonts.has("Presenter Test Face Bold"))
    // Only read, not registered: without the folder it is not there.
    #expect(!FontCatalogue(folders: [missing]).has("Presenter Test Face"))
    #expect(FontCatalogue(folders: [missing]).has("Helvetica"))
}

@Test func theFontsAreReadOnce() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    try TestFontFile.write(family: "Presenter Test Face", style: "Light", in: folder)
    let fonts = FontCatalogue(folders: [folder])
    #expect(fonts.has("Presenter Test Face"))
    try FileManager.default.removeItem(at: folder)
    #expect(fonts.has("Presenter Test Face"))
}
