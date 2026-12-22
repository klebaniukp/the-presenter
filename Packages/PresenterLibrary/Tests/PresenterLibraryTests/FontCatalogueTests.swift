import Foundation
import Testing
@testable import PresenterLibrary

/// A font file that no Mac has: a font of macOS, read and never changed, written to the test's folder with a name
/// table of its own.
enum TestFontFile {
    struct Failed: Error {}

    private static let source = URL(fileURLWithPath: "/System/Library/Fonts/Geneva.ttf")

    /// One record of a `name` table.
    struct Name {
        var platform = 3, script = 1, language = 0x409 // for Windows, Unicode, US English
        let id: Int
        let bytes: [UInt8]
        var offset: Int? // nil: where the bytes are written

        static func windows(_ id: Int, _ string: String, language: Int = 0x409) -> Self {
            Self(language: language, id: id, bytes: string.utf16.flatMap { big(Int($0), 2) })
        }
    }

    /// Family `family`, display name "`family` `style`", and next to these English names those in `others`.
    static func write(family: String, style: String, others: [Name] = [], in folder: URL) throws {
        try data(family: family, style: style, others: others)
            .write(to: folder.appendingPathComponent("\(UUID().uuidString).ttf"))
    }

    /// The content of such a file. `postScript` is its PostScript name; by default one of its own for each face.
    static func data(family: String, style: String, postScript: String? = nil, others: [Name] = []) throws -> Data {
        var font = [UInt8](try Data(contentsOf: source))
        var records: [UInt8] = []
        var text: [UInt8] = []
        let face = postScript ?? "TestFace-\(family)-\(style)".replacingOccurrences(of: " ", with: "")
        let strings = [(1, family), (2, style), (4, "\(family) \(style)"), (6, face)]
        // In the order that the format asks for.
        let names = (strings.map { Name.windows($0.0, $0.1) } + others).sorted {
            ($0.platform, $0.script, $0.language, $0.id) < ($1.platform, $1.script, $1.language, $1.id)
        }
        for name in names {
            records += [name.platform, name.script, name.language, name.id, name.bytes.count, name.offset ?? text.count]
                .flatMap { big($0, 2) }
            text += name.bytes
        }
        let table = [0, names.count, 6 + records.count].flatMap { big($0, 2) } + records + text
        while !font.count.isMultiple(of: 4) { font.append(0) }

        let tables = Int(font[4]) << 8 | Int(font[5])
        guard let entry = (0..<tables).map({ 12 + 16 * $0 })
            .first(where: { font[$0..<$0 + 4].elementsEqual("name".utf8) }) else { throw Failed() }
        font.replaceSubrange(entry + 8..<entry + 16, with: big(font.count, 4) + big(table.count, 4))
        return Data(font + table)
    }

    /// A TrueType collection of such fonts. Its header can say that it has `count` faces.
    static func collection(_ fonts: [Data], count: Int? = nil) -> Data {
        var header = Array("ttcf".utf8) + big(0x10000, 4) + big(count ?? fonts.count, 4)
        var start = header.count + 4 * fonts.count
        var content: [UInt8] = []
        for font in fonts {
            header += big(start, 4)
            var font = [UInt8](font)
            // The offsets of the tables count from the start of the file.
            for entry in (0..<(Int(font[4]) << 8 | Int(font[5]))).map({ 12 + 16 * $0 + 8 }) {
                let offset = font[entry..<entry + 4].reduce(0) { $0 << 8 | Int($1) }
                font.replaceSubrange(entry..<entry + 4, with: big(offset + start, 4))
            }
            while !font.count.isMultiple(of: 4) { font.append(0) }
            content += font
            start += font.count
        }
        return Data(header + content)
    }

    fileprivate static func big(_ value: Int, _ bytes: Int) -> [UInt8] {
        (0..<bytes).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }
}

/// The test's font is Geneva with a name table of its own: a deck names a Japanese font in Japanese, which CoreText
/// does not give on a Mac that runs in English.
@Test func aFontIsKnownByItsNamesInEveryLanguage() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let japanese = 0x411
    let macJapanese = TestFontFile.Name(
        platform: 1, script: 1, language: 11, id: 4,
        bytes: [0x82, 0xA0, 0x82, 0xA2]) // "あい" in Shift JIS
    try TestFontFile.write(
        family: "Presenter Test Face", style: "Light",
        others: [
            .windows(1, "ＭＳ Ｐ試験", language: japanese), .windows(4, "試験 明朝 細", language: japanese),
            .windows(16, "试验字体", language: 0x804), .windows(2, "細字", language: japanese), macJapanese,
            // Says that it lies far behind the end of the table.
            TestFontFile.Name(language: 0x412, id: 1, bytes: [0, 0x41], offset: 60_000),
        ],
        in: folder)

    let fonts = FontCatalogue(folders: [folder])
    for name in ["Presenter Test Face", "ＭＳ Ｐ試験", "ｍｓ ｐ試験", "試験 明朝 細", "试验字体", "あい"] {
        #expect(fonts.has(name), "\(name)")
    }
    // A style is no name of a font.
    #expect(!fonts.has("細字"))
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

/// Two folders stand in for the user's fonts and PowerPoint's. Nothing that is installed on the Mac is read.
@Test func aFontSaysWhereItComesFrom() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let user = folder.appendingPathComponent("user", isDirectory: true)
    let powerPoint = folder.appendingPathComponent("powerpoint", isDirectory: true)
    for made in [user, powerPoint] {
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: false)
    }
    try TestFontFile.write(family: "Presenter User Face", style: "Light", in: user)
    try TestFontFile.write(family: "Presenter Office Face", style: "Light", in: powerPoint)
    for made in [user, powerPoint] {
        try TestFontFile.write(family: "Presenter Shared Face", style: "Light", in: made)
    }

    let fonts = FontCatalogue(folders: [user, powerPoint], userFonts: user, readsInstalled: false)
    #expect(fonts.sources(of: "Presenter User Face") == [.user])
    #expect(fonts.sources(of: "presenter office face LIGHT") == [.powerPoint])
    #expect(fonts.sources(of: "Presenter Shared Face") == [.user, .powerPoint])
    #expect(fonts.sources(of: "Presenter Test Face").isEmpty)
    #expect(fonts.has("Presenter User Face"))
    // macOS has it, and it was not asked.
    #expect(fonts.sources(of: "Helvetica").isEmpty)
    #expect(!fonts.has("Helvetica"))
}

/// The link is one level above the font folder: a folder that is a link itself is not listed.
@Test(arguments: [true, false])
func theSourceFollowsSymbolicLinks(isTheUsersFolderTheLink: Bool) throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let real = folder.appendingPathComponent("real/Fonts", isDirectory: true)
    let link = folder.appendingPathComponent("link", isDirectory: true)
    try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder.appendingPathComponent("real"))
    try TestFontFile.write(family: "Presenter User Face", style: "Light", in: real)
    let linked = link.appendingPathComponent("Fonts", isDirectory: true)

    let fonts = FontCatalogue(folders: [isTheUsersFolderTheLink ? real : linked],
                              userFonts: isTheUsersFolderTheLink ? linked : real, readsInstalled: false)
    #expect(fonts.sources(of: "Presenter User Face") == [.user])
}

@Test func theSourceIsToldByThePathOfTheFile() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let user = folder.appendingPathComponent("user", isDirectory: true)
    let fonts = FontCatalogue(folders: [folder.appendingPathComponent("office", isDirectory: true)],
                              userFonts: user, readsInstalled: false)
    let expected: [(String, FontSource)] = [
        ("\(user.path)/a.ttf", .user), ("\(user.path)/deeper/a.ttf", .user), ("/Library/Fonts/a.ttf", .computer),
        ("/System/Library/Fonts/a.ttf", .system), ("\(folder.path)/office/a.ttf", .powerPoint),
        ("\(folder.path)/office-more/a.ttf", .other), ("\(folder.path)/a.ttf", .other),
    ]
    for (path, source) in expected {
        #expect(fonts.source(of: URL(fileURLWithPath: path)) == source, "\(path)")
    }
    #expect(fonts.source(of: nil) == .other)
}

/// A file name that begins with a combining mark is one `Character` with the "/" before it.
@Test func aFontFileWhoseNameBeginsWithAMarkHasTheSourceOfItsFolder() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let user = folder.appendingPathComponent("user", isDirectory: true)
    let fonts = FontCatalogue(folders: [], userFonts: user, readsInstalled: false)
    #expect(fonts.source(of: URL(fileURLWithPath: "\(user.path)/\u{301}a.ttf")) == .user)
    #expect(fonts.source(of: URL(fileURLWithPath: "\(user.path)\u{301}/a.ttf")) == .other)
}
