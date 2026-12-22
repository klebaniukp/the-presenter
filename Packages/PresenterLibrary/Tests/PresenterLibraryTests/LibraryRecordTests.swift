import Foundation
import PresenterCore
import Testing
@testable import PresenterLibrary

private let golden = #"{"assets":{"generation":1,"safe":"folder","safeSlideCount":2,"thumbnailCount":2},"attempts":0,"byteCount":1234,"content":"deck-1A2B3C4D.pdf","id":"1A2B3C4D-0000-4000-8000-000000000001","importedAt":800000000,"kind":"pdf","pdfNotes":"right","processing":"done","report":{"isComplete":true,"issues":[{"id":"page.slow","severity":"amber","slides":[2],"text":"Some slides take over 2 seconds to draw."}]},"slideCount":2,"source":{"checksum":"sha256:abc","originalPath":"/Volumes/STICK/Talk.pdf"},"title":"Talk","version":1}"#

private func decodeError(_ json: String) -> LibraryRecordError? {
    do throws(LibraryRecordError) {
        _ = try LibraryRecord.decode(Data(json.utf8))
        return nil
    } catch {
        return error
    }
}

private func readError(_ folder: URL) -> LibraryRecordError? {
    do throws(LibraryRecordError) {
        _ = try LibraryRecord.read(in: folder)
        return nil
    } catch {
        return error
    }
}

/// The golden record with one piece of it replaced.
private func golden(_ part: String, as replacement: String) throws -> String {
    try #require(golden.contains(part))
    return golden.replacingOccurrences(of: part, with: replacement)
}

@Test func versionOneRecordIsReadAndWrittenAsItWas() throws {
    let read = try LibraryRecord.decode(Data(golden.utf8))
    #expect(read == record())
    #expect(String(decoding: try record().encoded(), as: UTF8.self) == golden)
}

@Test func unknownFieldsAreAccepted() throws {
    let extra = try golden(#""title":"Talk""#, as: #""title":"Talk","later":{"new":[1,2]}"#)
    #expect(try LibraryRecord.decode(Data(extra.utf8)) == record())
}

@Test func newerAndDamagedAreToldApart() throws {
    // Newer, whether or not the rest still reads as version 1.
    #expect(decodeError(try golden(#""version":1"#, as: #""version":2"#)) == .newerVersion(2))
    #expect(decodeError(#"{"version":7,"somethingElse":true}"#) == .newerVersion(7))

    #expect(decodeError("") == .damaged)
    #expect(decodeError("not JSON") == .damaged)
    #expect(decodeError(String(golden.dropLast(20))) == .damaged)
    #expect(decodeError("{}") == .damaged)
    #expect(decodeError(#"{"version":0}"#) == .damaged)
    #expect(decodeError(#"{"version":"1"}"#) == .damaged)
    #expect(decodeError(#"{"version":1}"#) == .damaged)
    #expect(decodeError(try golden(#""kind":"pdf""#, as: #""kind":"hologram""#)) == .damaged)
}

@Test(arguments: [
    (#""byteCount":1234"#, #""byteCount":-1"#),
    (#""attempts":0"#, #""attempts":-1"#),
    (#""attempts":0"#, #""attempts":9223372036854775807"#),
    (#""generation":1"#, #""generation":9223372036854775807"#),
    (#""slideCount":2"#, #""slideCount":-2"#),
    (#""thumbnailCount":2"#, #""thumbnailCount":-2"#),
])
func impossibleCountsAreDamage(part: String, replacement: String) throws {
    #expect(decodeError(try golden(part, as: replacement)) == .damaged)
}

@Test(arguments: [
    "", "/etc/hosts", "..", "../deck.pdf", "../../x", "deck/../../x", "deck/..", ".", "./deck.pdf", "deck//x", "deck/",
    "../\u{301}x", // one Character "/́" to String.split, a separator and a name to the file system
    "deck\u{0}.pdf",
])
func contentThatLeavesItsFolderIsRefused(content: String) throws {
    let data = try record(content: content).encoded()
    #expect(throws: LibraryRecordError.outsideFolder) { try LibraryRecord.decode(data) }
}

@Test func contentInsideTheFolderIsAccepted() throws {
    for content in ["deck-1A2B3C4D", "deck-1A2B3C4D.key", "deck..pdf", "deck-1A2B3C4D/0001.jpg"] {
        #expect(try LibraryRecord.decode(record(content: content).encoded()).content == content)
    }
}

@Test func writingReplacesTheRecordAndLeavesNothingElse() throws {
    let base = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: base) }
    let folder = base.appendingPathComponent(fixtureID.rawValue.uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)

    var written = record()
    try written.write(in: folder)
    written.title = "Renamed"
    try written.write(in: folder)

    #expect(try LibraryRecord.read(in: folder) == written)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["item.json"])
    let attributes = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("item.json").path)
    #expect(attributes[.posixPermissions] as? Int == 0o600)
}

@Test func aFailedWriteLeavesNoTemporaryFile() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    // A folder that is not empty cannot be renamed over.
    let inTheWay = folder.appendingPathComponent("item.json/x")
    try FileManager.default.createDirectory(at: inTheWay, withIntermediateDirectories: true)

    #expect(throws: (any Error).self) { try record().write(in: folder) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["item.json"])
}

@Test func aRecordInAFolderOfAnotherNameIsRefused() throws {
    let base = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: base) }
    let folder = base.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try record().write(in: folder)

    #expect(readError(folder) == .outsideFolder)
    #expect(readError(base) == .damaged) // no item.json
}
