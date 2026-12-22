import CoreText
import Foundation
import PresenterLibrary

/// Microsoft's Aptos package: where it is, how large it may be, and what may be taken from it.
///
/// No checksum is published for it. The origin rests on https to Microsoft's host; the checks here catch a wrong or
/// changed package, and prove no authenticity, as a name table can be forged.
enum AptosPackage {
    static let address = "https://download.microsoft.com/download/8/6/0/860a94fa-7feb-44ef-ac79-c072d9113d69/"
        + "Microsoft%20Aptos%20Fonts.zip"
    static let page = "https://www.microsoft.com/en-us/download/details.aspx?id=106087"
    static let minimumBytes = 500_000 // of the download
    static let maximumBytes = 30_000_000 // of the archive
    private static let entries = 200
    private static let unpackedBytes: Int64 = 100_000_000
    static let fontBytes = 20_000_000 // of one font
    static let textBytes = 100_000 // of one licence that is shown
    private static let nameBytes = 200 // of a font's file name
    static let fontExtensions: Set<String> = ["ttf", "otf", "ttc"]

    /// With all of these installed there is nothing to do.
    static let requiredNames = ["Aptos", "Aptos Display", "Aptos Narrow"].flatMap { family in
        ["", " Bold", " Italic", " Bold Italic"].map { family + $0 }
    }

    struct Font: Sendable {
        let name: String // of the file in the archive, without its folder; visible characters only
        let file: URL // unpacked, under a name of our own
        let postScriptNames: [String]
        let licences: [String] // name id 13 of its faces
    }

    /// A file of the package that reads like a licence. Without `text` it has to be read from the archive.
    struct Document: Sendable {
        let name: String
        let text: String?
    }

    struct Contents: Sendable {
        var fonts: [Font] = []
        var ignored: [String] = [] // never installed
        var documents: [Document] = []
    }

    /// Unpacks the fonts of `archive` into `folder` and checks every face of each. Anything wrong refuses the whole
    /// package.
    static func unpack(_ archive: URL, into folder: URL,
                       interruption: Interruption) throws(InstallError) -> Contents {
        var limits = LibraryLimits()
        limits.zipEntries = entries
        limits.unpackedBytes = unpackedBytes
        let reader = try zip { try ZipReader(archive, limits: limits) }

        var contents = Contents()
        var fonts: [(entry: ZipReader.Entry, name: String)] = []
        var taken: Set<String> = []
        for entry in reader.entries {
            // By bytes: to `String.split` a "/" followed by a combining mark is one `Character` and no "/".
            let slash = UInt8(ascii: "/")
            let parts = entry.name.utf8.split(separator: slash).map { String(decoding: $0, as: UTF8.self) }
            // Folders, hidden files and the resource forks of macOS, which end in ".ttf" too.
            guard entry.name.utf8.last != slash, let name = parts.last,
                  !parts.contains(where: { $0.utf8.first == UInt8(ascii: ".") || $0.lowercased() == "__macosx" })
            else { continue }
            let type = (name as NSString).pathExtension.lowercased()
            if fontExtensions.contains(type) {
                // A name that begins with a combining mark is one `Character` with the "/" before it: refused, as
                // other code could take the two for something else.
                guard LibraryTitle.visible(name) == name, name.utf8.count <= nameBytes, "/\(name)".first == "/"
                else {
                    throw .package("the name of a font file is unusable")
                }
                guard taken.insert(FontCatalogue.key(name)).inserted else {
                    throw .package("it holds two fonts named \(name)")
                }
                fonts.append((entry, name))
                continue
            }
            contents.ignored.append(LibraryTitle.cleaned(name))
            let lower = name.lowercased()
            if ["license", "licence", "eula", "terms"].contains(where: lower.contains) {
                var text: String?
                if ["txt", "md"].contains(type), entry.size <= UInt64(textBytes) {
                    text = decoded(try zip { try reader.read(entry, limit: Int64(textBytes)) })
                }
                contents.documents.append(Document(name: LibraryTitle.cleaned(name), text: text))
            }
        }
        guard !fonts.isEmpty else { throw .package("it holds no font") }

        for (index, (entry, name)) in fonts.enumerated() {
            let type = (name as NSString).pathExtension.lowercased()
            guard let unpacked = interruption.holding({
                Result {
                    try reader.extract(entry, to: "font-\(index).\(type)", in: folder, limit: Int64(fontBytes))
                }
            }) else { throw .interrupted }
            let file = try zip { try unpacked.get() }
            contents.fonts.append(try checked(file, name: name))
        }
        return contents
    }

    /// What the reader throws are bare names of cases, without a name from the archive or a path.
    private static func zip<Value>(_ work: () throws -> Value) throws(InstallError) -> Value {
        do {
            return try work()
        } catch {
            throw .package("the archive cannot be unpacked (\(error))")
        }
    }

    private static func checked(_ file: URL, name: String) throws(InstallError) -> Font {
        let found = CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor] ?? []
        // A collection says how many faces it has: CoreText must read all of them, or one would go in unchecked.
        guard !found.isEmpty, found.count >= faceCount(of: file) else {
            throw .package("\(name) is not a font that macOS reads whole")
        }
        var postScriptNames: [String] = []
        var licences: [String] = []
        for descriptor in found {
            let font = CTFontCreateWithFontDescriptor(descriptor, 0, nil)
            let family = CTFontCopyName(font, kCTFontFamilyNameKey) as String? ?? ""
            guard family == "Aptos" || family.hasPrefix("Aptos ") else {
                throw .package("\(name) is not of the Aptos family")
            }
            let maker = CTFontCopyName(font, kCTFontManufacturerNameKey) as String? ?? ""
            guard maker.hasPrefix("Microsoft") else {
                throw .package("\(name) does not say that Microsoft made it")
            }
            postScriptNames.append(CTFontCopyPostScriptName(font) as String)
            if let licence = CTFontCopyName(font, kCTFontLicenseNameKey) as String? { licences.append(licence) }
        }
        return Font(name: name, file: file, postScriptNames: postScriptNames, licences: licences)
    }

    /// Of a TrueType collection, from its header; 1 for a single font.
    private static func faceCount(of file: URL) -> Int {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return .max }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 12), header.count == 12,
              header.starts(with: Data("ttcf".utf8)) else { return 1 }
        return header.suffix(4).reduce(0) { $0 << 8 | Int($1) }
    }

    /// Text as Windows may write it. Nil: it cannot be told.
    private static func decoded(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252)
        if text?.unicodeScalars.first == "\u{FEFF}" { text?.unicodeScalars.removeFirst() }
        return text
    }
}
