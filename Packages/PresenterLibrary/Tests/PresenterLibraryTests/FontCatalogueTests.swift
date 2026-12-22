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

/// A `Library` of the test's own with Office's cloud-font cache in it. The real one is never read by a test.
private func officeCache(in library: URL) -> URL {
    library.appendingPathComponent("Group Containers/UBF8T346G9.Office/FontCache", isDirectory: true)
}

private func newFolder(_ path: String, in folder: URL) throws -> URL {
    let made = folder.appendingPathComponent(path, isDirectory: true)
    try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
    return made
}

private func addCloudFont(_ family: String, version: String = "4", in library: URL) throws {
    let folder = try newFolder("\(version)/CloudFonts/\(family)", in: officeCache(in: library))
    try TestFontFile.write(family: family, style: "Light", in: folder)
}

@Test func cloudFontsOfOfficeAreFoundInEveryNumberedVersion() throws {
    let library = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: library) }
    try addCloudFont("Presenter Test Face", in: library)
    try addCloudFont("Presenter Test Newer", version: "5", in: library)
    try addCloudFont("Presenter Test Aside", version: "old", in: library)
    _ = try newFolder("4/CloudFonts/Presenter Test Empty", in: officeCache(in: library))

    let fonts = FontCatalogue(folders: [], library: library)
    for name in ["Presenter Test Face", "presenter test face light", "Presenter Test Newer", "Helvetica"] {
        #expect(fonts.has(name), "\(name)")
    }
    // A folder's name is no proof of a font.
    #expect(!fonts.has("Presenter Test Empty"))
    #expect(!fonts.has("Presenter Test Aside"))
}

@Test func theCloudFontFoldersOfALibraryAreThoseOfEachFamily() throws {
    let library = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: library) }
    #expect(FontCatalogue.cloudFontFolders(in: library) == [])

    try addCloudFont("One", in: library)
    try addCloudFont("Two", version: "5", in: library)
    try addCloudFont("Aside", version: "old", in: library)
    let cache = officeCache(in: library)
    _ = try newFolder("6/OtherFonts/Three", in: cache)
    try Data().write(to: cache.appendingPathComponent("4/CloudFonts/notes.txt"))

    let found = FontCatalogue.cloudFontFolders(in: library)
    #expect(found.map(\.lastPathComponent).sorted() == ["One", "Two"])
}

// Those below ask for the list of files only: a catalogue reads every font of macOS, which starves the timed tests
// that run beside it.

@Test func aLibraryWithoutOfficeBringsNothing() throws {
    let library = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: library) }
    let absent = library.appendingPathComponent("absent", isDirectory: true)
    for root in [library, absent] {
        #expect(FontCatalogue.cloudFontFiles(in: root) == [])
    }
}

/// Each place in turn is a link to a real one that holds a font.
@Test(arguments: [
    "Group Containers", "Group Containers/UBF8T346G9.Office", "Group Containers/UBF8T346G9.Office/FontCache",
    "Group Containers/UBF8T346G9.Office/FontCache/4",
    "Group Containers/UBF8T346G9.Office/FontCache/4/CloudFonts",
    "Group Containers/UBF8T346G9.Office/FontCache/4/CloudFonts/Presenter Test Face",
])
func noLinkOnTheWayToACloudFontIsFollowed(_ path: String) throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = try newFolder("Library", in: folder)
    try addCloudFont("Presenter Test Face", in: library)
    #expect(FontCatalogue.cloudFontFiles(in: library).count == 1)

    let place = library.appendingPathComponent(path, isDirectory: false)
    let elsewhere = folder.appendingPathComponent("elsewhere", isDirectory: false)
    try FileManager.default.moveItem(at: place, to: elsewhere)
    try FileManager.default.createSymbolicLink(at: place, withDestinationURL: elsewhere)
    #expect(FontCatalogue.cloudFontFiles(in: library) == [])
}

@Test func aLinkedCloudFontFileIsNotRead() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = try newFolder("Library", in: folder)
    let outside = try newFolder("outside", in: folder)
    try TestFontFile.write(family: "Presenter Test Face", style: "Light", in: outside)
    let family = try newFolder("4/CloudFonts/Presenter Test Face", in: officeCache(in: library))
    for font in try FileManager.default.contentsOfDirectory(at: outside, includingPropertiesForKeys: nil) {
        try FileManager.default.createSymbolicLink(
            at: family.appendingPathComponent(font.lastPathComponent), withDestinationURL: font)
    }
    #expect(FontCatalogue.cloudFontFiles(in: library) == [])
}

@Test func theLimitsBoundTheCloudFontsRead() throws {
    let library = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: library) }
    try addCloudFont("Presenter Test Face", in: library)
    try addCloudFont("Presenter Test Other", in: library)
    #expect(FontCatalogue.cloudFontFiles(in: library).count == 2)

    var one = LibraryLimits()
    one.folderFiles = 1
    #expect(FontCatalogue.cloudFontFiles(in: library, limits: one).count == 1)
    var small = LibraryLimits()
    small.imageBytes = 100
    #expect(FontCatalogue.cloudFontFiles(in: library, limits: small) == [])
}
