import Darwin
import Foundation
import PresenterCore
import Testing
@testable import PresenterLibrary

@Test(arguments: [
    ("pptx", ItemKind.powerpoint), ("ppsx", .powerpoint), ("pptm", .powerpoint), ("ppsm", .powerpoint),
    ("ppt", .powerpoint), ("pps", .powerpoint), ("PPTX", .powerpoint), ("key", .keynote), ("pdf", .pdf), ("Pdf", .pdf),
    ("jpg", .images), ("JPEG", .images), ("png", .images), ("heic", .images), ("tiff", .images), ("gif", .images),
    ("mov", .video), ("mp4", .video), ("M4V", .video), ("avi", .video),
])
func kindComesFromTheExtension(ext: String, kind: ItemKind) async throws {
    try await ImportPlace.with { place in
        let source = try await place.inspect(try place.file("Talk.\(ext)"))
        #expect(source.kind == kind)
        #expect(source.byteCount == 7)
        #expect(source.files.count == 1)
        #expect(source.isStoredAsFolder == (kind == .images))
        #expect(source.fileExtension == (kind == .images ? nil : ext.lowercased()))
    }
}

@Test(arguments: ["html", "txt", "docx", "zip", "mp3", "svg", "m3u8", "", "pdf ", "jpg\u{301}"])
func otherTypesAreRefused(ext: String) async throws {
    try await ImportPlace.with { place in
        let url = try place.file(ext.isEmpty ? "Talk" : "Talk.\(ext)")
        await #expect(throws: ImportError.unsupportedType(advice: nil)) { try await place.inspect(url) }
    }
}

@Test(arguments: ["wmv", "asf", "mkv", "webm", "FLV"])
func videosThatDoNotPlayAreRefusedWithAdvice(ext: String) async throws {
    try await ImportPlace.with { place in
        let url = try place.file("Clip.\(ext)")
        await #expect(throws: ImportError.unsupportedType(advice: "Convert the video to H.264 (MP4).")) {
            try await place.inspect(url)
        }
    }
}

@Test func imagesOfAFolderAreInNumberOrder() async throws {
    try await ImportPlace.with { place in
        for name in ["10.jpg", "2.PNG", "1.jpg", "notes.txt", "._1.jpg", ".hidden.jpg", "sub/3.jpg", "folder.jpg/4.jpg"] {
            try place.file("Photos 2.0/\(name)")
        }
        let folder = place.stick.appendingPathComponent("Photos 2.0")
        // Links, aliases and special files are skipped too.
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("3.jpg"),
                                                   withDestinationURL: folder.appendingPathComponent("1.jpg"))
        try alias(at: folder.appendingPathComponent("4.jpg"), to: folder.appendingPathComponent("1.jpg"))
        #expect(mkfifo(folder.appendingPathComponent("5.jpg").path, 0o600) == 0)

        let source = try await place.inspect(folder)
        #expect(source.kind == .images)
        #expect(source.fileExtension == nil)
        #expect(source.files.map(\.path) == ["1.jpg", "2.PNG", "10.jpg"])
        #expect(source.files.map(\.storedPath) == ["0001.jpg", "0002.png", "0003.jpg"])
        #expect(source.byteCount == 21)
    }
}

@Test func aFolderWithoutImagesHasNothingToImport() async throws {
    try await ImportPlace.with { place in
        try place.file("Notes/a.txt")
        try place.file("Notes/sub/1.jpg")
        try FileManager.default.createDirectory(at: place.stick.appendingPathComponent("Empty.key"),
                                                withIntermediateDirectories: true)
        for name in ["Notes", "Empty.key"] {
            await #expect(throws: ImportError.nothingToImport) {
                try await place.inspect(place.stick.appendingPathComponent(name))
            }
        }
    }
}

@Test func aFolderWhereAFileIsExpectedIsRefused() async throws {
    try await ImportPlace.with { place in
        for name in ["Talk.pdf", "Talk.pptx", "Clip.mov", "Tool.app", "Text.rtfd"] {
            try place.file("\(name)/1.jpg")
            await #expect(throws: ImportError.unsupportedType(advice: "It is a folder, not a file."), "\(name)") {
                try await place.inspect(place.stick.appendingPathComponent(name, isDirectory: true))
            }
        }
    }
}

@Test func keynotePackageKeepsItsInnerNames() async throws {
    try await ImportPlace.with { place in
        for name in ["Index/Slide.iwa", "Data/photo.jpg", "Data/deep/x", "Index.zip"] { try place.file("Talk.key/\(name)") }
        let source = try await place.inspect(place.stick.appendingPathComponent("Talk.key"))
        #expect(source.kind == .keynote)
        #expect(source.isStoredAsFolder)
        #expect(source.fileExtension == "key")
        #expect(source.folders == ["Data", "Data/deep", "Index"])
        #expect(source.files.map(\.path) == ["Data/deep/x", "Data/photo.jpg", "Index.zip", "Index/Slide.iwa"])
        #expect(source.files.map(\.storedPath) == source.files.map(\.path))
    }
}

private func alias(at url: URL, to target: URL) throws {
    let data = try target.bookmarkData(options: .suitableForBookmarkFile)
    try URL.writeBookmarkData(data, to: url)
}

@Test func linksAliasesAndSpecialFilesAreRefused() async throws {
    try await ImportPlace.with { place in
        let real = try place.file("Real.pdf")
        let folder = try place.file("Photos/1.jpg").deletingLastPathComponent()
        let (link, folderLink, dangling) = (place.stick.appendingPathComponent("Link.pdf"),
                                            place.stick.appendingPathComponent("Linked photos"),
                                            place.stick.appendingPathComponent("Dangling.pdf"))
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        try FileManager.default.createSymbolicLink(at: folderLink, withDestinationURL: folder)
        try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: place.stick.appendingPathComponent("no"))
        let (fileAlias, folderAlias) = (place.stick.appendingPathComponent("Alias.pdf"),
                                        place.stick.appendingPathComponent("Alias"))
        try alias(at: fileAlias, to: real)
        try alias(at: folderAlias, to: folder)
        for url in [link, folderLink, folderLink.appendingPathComponent("", isDirectory: true), dangling, fileAlias, folderAlias] {
            await #expect(throws: ImportError.isLink, "\(url.lastPathComponent)") { try await place.inspect(url) }
        }

        let pipe = place.stick.appendingPathComponent("Pipe.pdf")
        #expect(mkfifo(pipe.path, 0o600) == 0)
        for url in [pipe, URL(fileURLWithPath: "/dev/null"), URL(fileURLWithPath: "/"),
                    try #require(URL(string: "https://example.com/Talk.pdf"))] {
            await #expect(throws: ImportError.unsupportedType(advice: nil)) { try await place.inspect(url) }
        }
    }
}

@Test func aLinkInsideAPackageRefusesItAll() async throws {
    try await ImportPlace.with { place in
        let secret = try place.file("secret.txt")
        for (index, target) in [secret, secret.deletingLastPathComponent()].enumerated() {
            let inner = try place.file("Talk\(index).key/Data/a").deletingLastPathComponent()
            try FileManager.default.createSymbolicLink(at: inner.appendingPathComponent("b"), withDestinationURL: target)
            await #expect(throws: ImportError.isLink) { try await place.inspect(inner.deletingLastPathComponent()) }
        }
        let aliased = try place.file("Alias.key/a").deletingLastPathComponent()
        try alias(at: aliased.appendingPathComponent("b"), to: secret)
        await #expect(throws: ImportError.isLink) { try await place.inspect(aliased) }

        let piped = try place.file("Pipe.key/a").deletingLastPathComponent()
        #expect(mkfifo(piped.appendingPathComponent("b").path, 0o600) == 0)
        await #expect(throws: ImportError.unsupportedType(advice: nil)) { try await place.inspect(piped) }
    }
}

@Test func aParentFolderReachedThroughALinkWorks() async throws {
    try await ImportPlace.with { place in
        try place.file("talks/Talk.pdf")
        let link = place.folder.appendingPathComponent("way in")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: place.stick)
        let source = try await place.inspect(link.appendingPathComponent("talks/Talk.pdf"))
        #expect(!source.path.contains("way in"))
        _ = try await place.copy(source)
        #expect(try place.leftovers() == ["deck-1A2B3C4D.pdf"])
    }
}

@Test func aSourceInsideTheLibraryIsRefused() async throws {
    try await ImportPlace.with { place in
        let inner = place.work.appendingPathComponent("a.pdf")
        try Data("x".utf8).write(to: inner)
        let link = place.folder.appendingPathComponent("other way")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: place.library)
        for url in [inner, link.appendingPathComponent("staging/work/a.pdf"), place.library, place.work] {
            await #expect(throws: ImportError.insideLibrary) { try await place.inspect(url) }
        }
        // A name that only starts like the library's.
        let near = place.folder.appendingPathComponent("library 2.pdf")
        try Data("x".utf8).write(to: near)
        #expect(try await place.inspect(near).kind == .pdf)
    }
}

@Test func aMissingOrLockedSource() async throws {
    try await ImportPlace.with { place in
        for path in ["no.pdf", "no/no.pdf"] {
            await #expect(throws: ImportError.sourceMissing) {
                try await place.inspect(place.stick.appendingPathComponent(path))
            }
        }
        let locked = try place.file("Locked/1.jpg").deletingLastPathComponent()
        #expect(chmod(locked.path, 0) == 0)
        await #expect(throws: ImportError.sourceUnreadable) { try await place.inspect(locked) }
        #expect(chmod(locked.path, 0o700) == 0)
    }
}

@Test func aParentFolderThatLinksToItselfCannotBeRead() async throws {
    try await ImportPlace.with { place in
        let (first, second) = (place.stick.appendingPathComponent("first"), place.stick.appendingPathComponent("second"))
        try FileManager.default.createSymbolicLink(at: first, withDestinationURL: second)
        try FileManager.default.createSymbolicLink(at: second, withDestinationURL: first)
        await #expect(throws: ImportError.sourceUnreadable) {
            try await place.inspect(first.appendingPathComponent("Talk.pdf"))
        }
    }
}

@Test func anImportStepAnswersWithImportErrorsOnly() async {
    let rows: [(any Error & Sendable, ImportError)] = [
        (CocoaError(.fileReadUnknown), .sourceUnreadable), (CancellationError(), .cancelled),
    ]
    for (thrown, expected) in rows {
        await #expect(throws: expected) {
            try await runImportStep(stall: 60, abandoned: AbandonedWork()) { _ -> Int in throw thrown }
        }
    }
}

@Test func sizesOverTheLimitAreRefused() async throws {
    try await ImportPlace.with { place in
        place.limits.pdfBytes = 10
        place.limits.videoBytes = 11
        place.limits.presentationBytes = 12
        place.limits.imageBytes = 13
        place.limits.imageFolderBytes = 20
        for (name, limit) in [("a.pdf", 10), ("a.mov", 11), ("a.pptx", 12), ("a.key", 12), ("a.jpg", 13)] {
            #expect(try await place.inspect(try place.file(name, bytes(limit))).byteCount == Int64(limit))
            let over = try place.file("over-\(name)", bytes(limit + 1))
            await #expect(throws: ImportError.tooLarge(limit: Int64(limit))) { try await place.inspect(over) }
        }
        let photos = try place.file("Photos/1.jpg", bytes(10)).deletingLastPathComponent()
        try place.file("Photos/2.jpg", bytes(10))
        #expect(try await place.inspect(photos).byteCount == 20)
        try place.file("Photos/3.jpg", bytes(1))
        await #expect(throws: ImportError.tooLarge(limit: 20)) { try await place.inspect(photos) }
        try place.file("Photos/3.jpg", bytes(14))
        await #expect(throws: ImportError.tooLarge(limit: 13)) { try await place.inspect(photos) }

        let package = try place.file("Talk.key/a", bytes(6)).deletingLastPathComponent()
        try place.file("Talk.key/b/c", bytes(7))
        await #expect(throws: ImportError.tooLarge(limit: 12)) { try await place.inspect(package) }
    }
}

@Test func countsAndDepthOverTheLimitAreRefused() async throws {
    try await ImportPlace.with { place in
        place.limits.folderFiles = 3
        place.limits.packageDepth = 2
        let photos = try place.file("Photos/1.jpg").deletingLastPathComponent()
        for name in ["2.jpg", "a.txt", "._1.jpg", "._2.jpg"] { try place.file("Photos/\(name)") }
        #expect(try await place.inspect(photos).files.count == 2) // hidden files do not count
        try place.file("Photos/b.txt")
        await #expect(throws: ImportError.tooManyFiles) { try await place.inspect(photos) }

        let package = try place.file("Talk.key/a/b").deletingLastPathComponent().deletingLastPathComponent()
        try place.file("Talk.key/c")
        #expect(try await place.inspect(package).files.count == 2) // and one folder
        try place.file("Talk.key/d")
        await #expect(throws: ImportError.tooManyFiles) { try await place.inspect(package) }

        let deep = try place.file("Deep.key/a/b/c").deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        place.limits.folderFiles = 100
        await #expect(throws: ImportError.tooManyFiles) { try await place.inspect(deep) }
        place.limits.packageDepth = 3
        #expect(try await place.inspect(deep).files.map(\.path) == ["a/b/c"])
    }
}

/// The name of a file may begin with a combining mark: it is still the last part of its path, and a hidden file with
/// such a name is still hidden.
@Test func namesThatBeginWithAMarkAreTakenByBytes() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let pictures = folder.appendingPathComponent("pictures", isDirectory: true)
    try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: false)
    try Data("x".utf8).write(to: folder.appendingPathComponent("\u{301}a.pdf"))
    for name in ["\u{301}b.png", ".\u{301}c.png"] {
        try Data("x".utf8).write(to: pictures.appendingPathComponent(name))
    }
    let inspector = SourceInspector(libraryRoot: folder.appendingPathComponent("pictures-library"))
    try FileManager.default.createDirectory(at: inspector.libraryRoot, withIntermediateDirectories: false)
    let deck = try await inspector.inspect(folder.appendingPathComponent("\u{301}a.pdf"))
    #expect(deck.path.utf8.split(separator: UInt8(ascii: "/")).last?.elementsEqual("\u{301}a.pdf".utf8) == true)
    let images = try await inspector.inspect(pictures)
    #expect(images.files.count == 1)
}
